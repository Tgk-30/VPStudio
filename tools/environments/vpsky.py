"""Sky helpers for VPStudio environments: an inward-facing UV sphere that shows
an equirectangular image on its own UVs, plus numpy tools for painting skies.

The sphere keeps Blender's create_uvsphere UVs, where u = (longitude + 180) / 360
with longitude = atan2(y, x), and v = (latitude + 90) / 180. Images painted
here use the same mapping (row 0 is the bottom, v = 0), so a pixel always
shows the direction it was computed for. Nothing in the sky goes through a
lightmap bake or OIDN, so stars stay as sharp as they were painted.
"""
import math

import bmesh
import bpy
import numpy as np

# ---------------------------------------------------------------- directions


def direction(azimuth_deg, elevation_deg):
    """Unit vector for an azimuth (0 = straight ahead +Y, 90 = right +X) and elevation."""
    az, el = math.radians(azimuth_deg), math.radians(elevation_deg)
    return np.array([math.sin(az) * math.cos(el), math.cos(az) * math.cos(el), math.sin(el)], dtype=np.float64)


def lonlat_grid(width, height):
    """Longitude (1, W) and latitude (H, 1) of pixel centres, radians, row 0 = bottom."""
    lon = ((np.arange(width, dtype=np.float32) + 0.5) / width) * (2 * np.pi) - np.pi
    lat = ((np.arange(height, dtype=np.float32) + 0.5) / height) * np.pi - np.pi / 2
    return lon[None, :], lat[:, None]


def dirs_for(lon, lat):
    """Unit vectors (..., 3) for broadcastable lon/lat arrays."""
    cl = np.cos(lat)
    return np.stack(np.broadcast_arrays(cl * np.cos(lon), cl * np.sin(lon), np.sin(lat)), axis=-1).astype(np.float32)


def to_pixel(dirs, width, height):
    """Fractional pixel coordinates (column, row) of unit vectors (N, 3)."""
    lon = np.arctan2(dirs[:, 1], dirs[:, 0])
    lat = np.arcsin(np.clip(dirs[:, 2], -1, 1))
    col = (lon + np.pi) / (2 * np.pi) * width - 0.5
    row = (lat + np.pi / 2) / np.pi * height - 0.5
    return col, row, lat


# ---------------------------------------------------------------- noise


class Noise3:
    """Smooth 3D value noise on a wrapped random lattice, vectorised over points."""

    def __init__(self, seed, size=96):
        self.n = size
        self.table = np.random.default_rng(seed).random((size, size, size), dtype=np.float32)

    def __call__(self, p):
        p = np.asarray(p, dtype=np.float32)
        base = np.floor(p)
        f = p - base
        f = f * f * (3 - 2 * f)
        i = base.astype(np.int64) % self.n
        j = (i + 1) % self.n
        t = self.table
        x0, y0, z0 = i[..., 0], i[..., 1], i[..., 2]
        x1, y1, z1 = j[..., 0], j[..., 1], j[..., 2]
        fx, fy, fz = f[..., 0], f[..., 1], f[..., 2]
        c00 = t[x0, y0, z0] * (1 - fx) + t[x1, y0, z0] * fx
        c10 = t[x0, y1, z0] * (1 - fx) + t[x1, y1, z0] * fx
        c01 = t[x0, y0, z1] * (1 - fx) + t[x1, y0, z1] * fx
        c11 = t[x0, y1, z1] * (1 - fx) + t[x1, y1, z1] * fx
        c0 = c00 * (1 - fy) + c10 * fy
        c1 = c01 * (1 - fy) + c11 * fy
        return c0 * (1 - fz) + c1 * fz

    def fbm(self, p, octaves=6, lacunarity=2.03, gain=0.5):
        p = np.asarray(p, dtype=np.float32)
        total = np.zeros(p.shape[:-1], dtype=np.float32)
        amp, norm = 1.0, 0.0
        for o in range(octaves):
            total += amp * self(p * (lacunarity ** o) + o * 17.31)
            norm += amp
            amp *= gain
        return total / norm


def smoothstep(e0, e1, x):
    t = np.clip((x - e0) / (e1 - e0), 0, 1)
    return t * t * (3 - 2 * t)


def upsample(img, width, height):
    """Bilinear resize of an (h, w[, c]) image to (height, width[, c]); longitude wraps."""
    h, w = img.shape[:2]
    x = (np.arange(width, dtype=np.float32) + 0.5) * w / width - 0.5
    y = np.clip((np.arange(height, dtype=np.float32) + 0.5) * h / height - 0.5, 0, h - 1)
    x0 = np.floor(x).astype(np.int64); fx = (x - x0).astype(np.float32)
    y0 = np.floor(y).astype(np.int64); fy = (y - y0).astype(np.float32)
    x1 = (x0 + 1) % w; x0 = x0 % w
    y1 = np.minimum(y0 + 1, h - 1)
    if img.ndim == 3:
        fx = fx[None, :, None]; fy = fy[:, None, None]
    else:
        fx = fx[None, :]; fy = fy[:, None]
    top = img[y0][:, x0] * (1 - fx) + img[y0][:, x1] * fx
    bot = img[y1][:, x0] * (1 - fx) + img[y1][:, x1] * fx
    return (top * (1 - fy) + bot * fy).astype(np.float32)


# ---------------------------------------------------------------- stars


def kelvin_rgb(k):
    """Approximate blackbody tint (linear, max channel 1) for an array of temperatures."""
    t = np.asarray(k, dtype=np.float64) / 100.0
    r = np.where(t <= 66, 255.0, 329.698727446 * np.power(np.maximum(t - 60, 1e-3), -0.1332047592))
    g = np.where(t <= 66, 99.4708025861 * np.log(t) - 161.1195681661,
                 288.1221695283 * np.power(np.maximum(t - 60, 1e-3), -0.0755148492))
    b = np.where(t >= 66, 255.0, np.where(t <= 19, 0.0, 138.5177312231 * np.log(np.maximum(t - 10, 1e-3)) - 305.0447927307))
    rgb = np.clip(np.stack([r, g, b], axis=-1) / 255.0, 0, 1) ** 2.2
    return rgb / rgb.max(axis=-1, keepdims=True)


def splat_stars(img, dirs, energy, colors, sigma=0.55):
    """Add stars as small normalised Gaussians, wider in longitude near the poles
    so every star covers the same solid angle. `energy` is each star's total."""
    height, width = img.shape[:2]
    col, row, lat = to_pixel(dirs, width, height)
    stretch = 1.0 / np.maximum(np.cos(lat), 0.02)
    groups = [(stretch < 1.6, 2), ((stretch >= 1.6) & (stretch < 4), 5), ((stretch >= 4) & (stretch < 12), 14), (stretch >= 12, 40)]
    for mask, reach in groups:
        if not mask.any():
            continue
        c, r, s = col[mask], row[mask], stretch[mask]
        e, rgb = energy[mask], colors[mask]
        ci, ri = np.round(c).astype(np.int64), np.round(r).astype(np.int64)
        weights, cells = [], []
        for dy in range(-2, 3):
            for dx in range(-reach, reach + 1):
                px, py = ci + dx, ri + dy
                w = np.exp(-(((px - c) / s) ** 2 + (py - r) ** 2) / (2 * sigma * sigma))
                weights.append(w); cells.append((py, px))
        total = np.sum(weights, axis=0) + 1e-12
        for w, (py, px) in zip(weights, cells):
            ok = (py >= 0) & (py < height) & (w > 1e-4)
            if not ok.any():
                continue
            amount = (w[ok] / total[ok] * e[ok])[:, None] * rgb[ok]
            np.add.at(img, (py[ok], px[ok] % width), amount.astype(np.float32))


def random_magnitudes(rng, count, bright=-1.5, faint=8.5, slope=0.42):
    """Magnitudes with counts growing as 10^(slope * m), like a real sky."""
    a, b = 10 ** (slope * bright), 10 ** (slope * faint)
    return np.log10(a + rng.random(count) * (b - a)) / slope


def star_temperatures(rng, count):
    pick = rng.random(count)
    return np.where(pick < 0.22, rng.uniform(3000, 4400, count),
                    np.where(pick < 0.8, rng.uniform(4400, 6800, count), rng.uniform(6800, 16000, count)))


# ---------------------------------------------------------------- image output


def save_display_image(rgb, path, quality=90, dither_seed=0):
    """Write an (H, W, 3) array of display-encoded values (row 0 = bottom) to a JPEG or PNG."""
    height, width = rgb.shape[:2]
    rng = np.random.default_rng(dither_seed)
    rgba = np.ones((height, width, 4), dtype=np.float32)
    rgba[..., :3] = np.clip(rgb + (rng.random(rgb.shape, dtype=np.float32) - 0.5) / 255.0, 0, 1)
    image = bpy.data.images.new("SkyOut", width, height, alpha=False)
    image.colorspace_settings.name = "Non-Color"
    image.pixels.foreach_set(rgba.ravel())
    image.filepath_raw = path
    image.file_format = "JPEG" if path.lower().endswith((".jpg", ".jpeg")) else "PNG"
    try:
        image.save(quality=quality)
    except TypeError:
        image.save()
    bpy.data.images.remove(image)


def srgb_encode(linear):
    linear = np.clip(linear, 0, 1)
    return np.where(linear <= 0.0031308, linear * 12.92, 1.055 * np.power(linear, 1 / 2.4) - 0.055).astype(np.float32)


def soft_clip(linear):
    """Gentle highlight roll-off: linear below ~0.3, approaching 1 for bright stars."""
    return (1.0 - np.exp(-np.asarray(linear, dtype=np.float32))).astype(np.float32)


# ---------------------------------------------------------------- the sphere


def sky_sphere(name, radius, image_path, segments=(128, 64)):
    """An inward-facing UV sphere at the origin showing `image_path` unlit.

    Faces are reversed so RealityKit's back-face culling keeps the inside;
    the UVs travel with their loops, so the mapping is unchanged."""
    mesh = bpy.data.meshes.new(name)
    bm = bmesh.new()
    bm.loops.layers.uv.new("UVMap")
    bmesh.ops.create_uvsphere(bm, u_segments=segments[0], v_segments=segments[1], radius=radius, calc_uvs=True)
    bmesh.ops.reverse_faces(bm, faces=bm.faces)
    bm.to_mesh(mesh)
    bm.free()
    obj = bpy.data.objects.new(name, mesh)
    bpy.context.scene.collection.objects.link(obj)
    mat = bpy.data.materials.new(f"{name}Baked")
    mat.use_nodes = True
    nodes, links = mat.node_tree.nodes, mat.node_tree.links
    bsdf = nodes["Principled BSDF"]
    bsdf.inputs["Base Color"].default_value = (0, 0, 0, 1)
    bsdf.inputs["Roughness"].default_value = 1.0
    bsdf.inputs["Specular IOR Level"].default_value = 0.0
    tex = nodes.new("ShaderNodeTexImage")
    tex.image = bpy.data.images.load(image_path)
    tex.interpolation = "Linear"
    uvmap = nodes.new("ShaderNodeUVMap"); uvmap.uv_map = "UVMap"
    links.new(uvmap.outputs[0], tex.inputs[0])
    links.new(tex.outputs["Color"], bsdf.inputs["Emission Color"])
    bsdf.inputs["Emission Strength"].default_value = 1.0
    mesh.materials.append(mat)
    for poly in mesh.polygons:
        poly.use_smooth = True
    return obj


def check_inward(obj):
    """Fraction of faces whose normal points toward the sphere's centre."""
    inward = sum(1 for p in obj.data.polygons if p.normal.dot(p.center) < 0)
    return inward / max(1, len(obj.data.polygons))

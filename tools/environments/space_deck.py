"""Space: a small observation deck on a station in orbit.

A graphite deck under a few slim structural ribs, a sofa and a warm lamp, the
screen suspended ahead, and nothing but space around: a sharp starfield,
the Milky Way, and a planet off to the right, lit by an off-axis sun
so its atmosphere glows along the limb and its night side shows city lights.

The sky is painted with numpy straight onto an inward-facing UV sphere's own
UVs (see vpsky.py), never baked or denoised, so the stars stay crisp. The deck
is light-baked as usual.

blender -b -P space_deck.py -- <out_dir> [bake_samples] [bake_size] [sky_width]
VPENV_LOOK=1 renders three quick look checks instead of baking.
"""
import math
import os
import random
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import bmesh  # noqa: E402
import bpy  # noqa: E402
import numpy as np  # noqa: E402
import vpenv as v  # noqa: E402
import vpsky as s  # noqa: E402

args = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
OUT = os.path.abspath(args[0] if args else "out")
SAMPLES = int(args[1]) if len(args) > 1 else 40
SIZE = min(4096, int(args[2])) if len(args) > 2 else 4096
SKY_W = min(4096, int(args[3])) if len(args) > 3 else 4096
LOOK = bool(os.environ.get("VPENV_LOOK"))
os.makedirs(OUT, exist_ok=True)
EXPOSURE = 0.0
rng = random.Random(41)

# Where things are in the sky (azimuth from straight ahead toward the right, elevation).
PLANET_DIR = s.direction(54, 9)
PLANET_RADIUS_DEG = 20.0
SUN_DIR = s.direction(11, 53)          # expose the upper, near limb to the seat
GALACTIC_CENTRE = s.direction(-59, 19)
GALACTIC_OTHER = s.direction(150, 38)  # a second point on the band, behind and to the right


# ---------------------------------------------------------------- the sky


def paint_sky(width, path):
    t0 = time.time()
    height = width // 2
    sky = np.zeros((height, width, 3), dtype=np.float32)
    gc = GALACTIC_CENTRE / np.linalg.norm(GALACTIC_CENTRE)
    gn = np.cross(GALACTIC_CENTRE, GALACTIC_OTHER); gn /= np.linalg.norm(gn)
    gside = np.cross(gn, gc)
    clouds, dust, rift = s.Noise3(11), s.Noise3(12), s.Noise3(13)

    def galactic(d):
        sinb = np.sum(d*gn.astype(np.float32), axis=-1)
        b = np.degrees(np.arcsin(np.clip(sinb, -1, 1)))
        l = np.degrees(np.arctan2(np.sum(d*gside.astype(np.float32), axis=-1), np.sum(d*gc.astype(np.float32), axis=-1)))
        return l, b

    def dust_factor(d, l, b):
        lanes = s.smoothstep(0.5, 0.64, dust.fbm(d * 14.0 + 3.0, 6)) * np.exp(-(b / 3.5) ** 2)
        great_rift = np.exp(-((b - 0.8) / 1.3) ** 2) * np.exp(-((l + 20) / 50) ** 2) * s.smoothstep(0.4, 0.58, rift.fbm(d * 9.0, 5))
        return np.clip(1 - 0.8 * lanes - 0.75 * great_rift, 0.05, 1)

    # Milky Way glow: computed at quarter resolution (it is soft), then upsampled.
    lw, lh = width // 4, height // 4
    lon, lat = s.lonlat_grid(lw, lh)
    d = s.dirs_for(lon, lat)
    l, b = galactic(d)
    thickness = 3.6 + 6.0 * np.exp(-(l / 25.0) ** 2)
    glow = np.exp(-(b / thickness) ** 2) * (0.1 + 0.9 * np.exp(-(l / 50.0) ** 2))
    glow += 0.35 * np.exp(-(b / (thickness * 2.2)) ** 2) * np.exp(-(l / 30.0) ** 2)  # faint halo around the core
    glow *= np.clip(0.2 + 1.8 * (clouds.fbm(d * 9.0, 7) - 0.3), 0.08, 2.0)
    glow *= dust_factor(d, l, b)
    warmth = (np.exp(-(l / 40.0) ** 2) * np.exp(-(b / 12.0) ** 2))[..., None]
    tint = (1 - warmth) * np.array([0.72, 0.8, 1.0], dtype=np.float32) + warmth * np.array([1.0, 0.84, 0.64], dtype=np.float32)
    band = (glow[..., None] * tint * 0.089).astype(np.float32)
    sky += s.upsample(band, width, height)
    del d, l, b, glow, band
    print(f"sky: milky way {time.time() - t0:.1f}s", flush=True)

    # Stars: a sky-wide population plus many faint ones crowded along the band.
    gen = np.random.default_rng(7)
    n_all = 60000
    z = gen.uniform(-1, 1, n_all); phi = gen.uniform(0, 2 * np.pi, n_all)
    all_dirs = np.stack([np.sqrt(1 - z * z) * np.cos(phi), np.sqrt(1 - z * z) * np.sin(phi), z], axis=-1)
    all_mag = s.random_magnitudes(gen, n_all, -1.5, 8.5)
    n_band = 220000
    bl = np.radians(gen.normal(0, 60, n_band))
    bb = np.radians(gen.normal(0, 1, n_band) * (2.6 + 5.0 * np.exp(-(np.degrees(bl) / 25.0) ** 2)))
    band_dirs = (np.cos(bb)[:, None] * (np.cos(bl)[:, None] * gc + np.sin(bl)[:, None] * gside) + np.sin(bb)[:, None] * gn)
    band_mag = s.random_magnitudes(gen, n_band, 5.5, 10.5)
    dirs = np.concatenate([all_dirs, band_dirs]).astype(np.float32)
    dirs /= np.linalg.norm(dirs, axis=1, keepdims=True)
    mag = np.concatenate([all_mag, band_mag])
    sl, sb = galactic(dirs)
    energy = 12.0 * 10 ** (-0.4 * mag) * dust_factor(dirs, sl, sb)
    colors = s.kelvin_rgb(s.star_temperatures(gen, len(mag)))
    colors = 0.45 + 0.55 * colors  # real stars read mostly white; keep only a hint of colour
    s.splat_stars(sky, dirs, energy.astype(np.float32), colors.astype(np.float32), sigma=0.55)
    print(f"sky: {len(mag)} stars {time.time() - t0:.1f}s", flush=True)

    # The planet: painted analytically in a window around it.
    alpha = math.radians(PLANET_RADIUS_DEG)
    R = math.sin(alpha)
    plon = math.atan2(PLANET_DIR[1], PLANET_DIR[0]); plat = math.asin(PLANET_DIR[2])
    margin = alpha + math.radians(6)
    lat_lo, lat_hi = plat - margin, plat + margin
    lon_half = margin / math.cos(max(abs(lat_lo), abs(lat_hi)))
    r0 = max(0, int((lat_lo + math.pi / 2) / math.pi * height)); r1 = min(height, int((lat_hi + math.pi / 2) / math.pi * height) + 1)
    c0 = int((plon - lon_half + math.pi) / (2 * math.pi) * width); c1 = int((plon + lon_half + math.pi) / (2 * math.pi) * width) + 1
    cols = np.arange(c0, c1) % width
    lon = ((cols.astype(np.float32) + 0.5) / width * 2 * np.pi - np.pi)[None, :]
    lat = ((np.arange(r0, r1, dtype=np.float32) + 0.5) / height * np.pi - np.pi / 2)[:, None]
    d = s.dirs_for(lon, lat)
    C = PLANET_DIR.astype(np.float32); S = (SUN_DIR / np.linalg.norm(SUN_DIR)).astype(np.float32)
    cosg = np.sum(d*C, axis=-1)
    sing = np.sqrt(np.clip(1 - cosg * cosg, 0, 1))
    eps = 1.2 * math.pi / height  # about one pixel, for an anti-aliased limb
    cover = s.smoothstep(R + eps, R - eps, sing) * (cosg > 0)
    t = cosg - np.sqrt(np.clip(R * R - sing * sing, 0, None))
    n = (t[..., None] * d - C) / R
    n /= np.linalg.norm(n, axis=-1, keepdims=True) + 1e-9
    # Spin the planet's surface frame so its pole tilts away from the view.
    axis = np.array([0.25, -0.35, 0.9], dtype=np.float32); axis /= np.linalg.norm(axis)
    terra, cloud_n, city_n, tone_n = s.Noise3(21), s.Noise3(22), s.Noise3(23), s.Noise3(24)
    cont = terra.fbm(n * 1.6 + 5.0, 7)
    land = s.smoothstep(0.515, 0.545, cont)
    lush = s.smoothstep(0.35, 0.65, tone_n.fbm(n * 3.0, 5))[..., None]
    land_col = (1 - lush) * np.array([0.30, 0.23, 0.14], np.float32) + lush * np.array([0.07, 0.11, 0.05], np.float32)
    ocean = np.array([0.012, 0.03, 0.075], np.float32) * (0.8 + 0.4 * tone_n(n * 6.0))[..., None]
    albedo = ocean * (1 - land[..., None]) + land_col * land[..., None]
    polar = s.smoothstep(0.8, 0.9, np.abs(np.sum(n*axis, axis=-1)))[..., None]
    albedo = albedo * (1 - polar) + 0.7 * polar
    warp = cloud_n.fbm(n * 1.4 + 9.0, 4)[..., None]
    cloud = s.smoothstep(0.5, 0.72, cloud_n.fbm(n * 3.4 + 2.2 * warp, 8))[..., None]
    albedo = albedo * (1 - cloud) + 0.82 * cloud
    mu = np.sum(n*S, axis=-1)
    irr = np.clip(mu, 0, 1)[..., None]
    redden = np.stack([np.ones_like(mu), 0.55 + 0.45 * s.smoothstep(0, 0.25, mu), 0.35 + 0.65 * s.smoothstep(0, 0.3, mu)], axis=-1)
    surface = albedo * irr * 1.7 * redden
    # City lights: fine points, clustered in regions of the land, only on the night side.
    regions = s.smoothstep(0.45, 0.68, city_n.fbm(n * 5.0 + 4.0, 4))
    coast = np.clip(1 - np.abs(cont - 0.53) / 0.03, 0, 1)
    points = s.smoothstep(0.8, 0.96, city_n(n * 520.0)) + 0.35 * s.smoothstep(0.82, 0.95, city_n(n * 240.0 + 3.0))
    cities = land * (0.35 * regions + 0.65 * coast * regions + 0.15) * points
    night = 1 - s.smoothstep(-0.12, 0.04, mu)
    surface += (cities * night)[..., None] * (1 - 0.8 * cloud) * np.array([1.0, 0.62, 0.3], np.float32) * 0.22
    # A trace of light on the night side so its continents and clouds just read.
    surface += albedo * (0.037 * night)[..., None] * np.array([0.6, 0.75, 1.0], np.float32)
    # Atmosphere: glow above the limb and a rim inside it, lit where the sun reaches
    # the air, brightest toward the hidden sun (strong forward scattering).
    above = np.clip((sing - R) / R, 0, None)
    view_cos = np.clip(-(n * d).sum(-1), 0, 1)
    q = cosg[..., None] * d - C
    q /= np.linalg.norm(q, axis=-1, keepdims=True) + 1e-9
    q = np.where(cover[..., None] > 0.5, n, q)
    lit_air = s.smoothstep(-0.32, 0.18, np.sum(q*S, axis=-1))
    inside = cover > 0.5
    blue_amt = np.where(inside, np.exp(-view_cos / 0.09), np.exp(-above / 0.02))
    warm_amt = np.where(inside, np.exp(-view_cos / 0.03), np.exp(-above / 0.0045))
    cos_t = np.sum(d*S, axis=-1)
    g = 0.78
    hg = (1 - g * g) / (4 * math.pi * np.power(1 + g * g - 2 * g * cos_t, 1.5))
    rayleigh = 0.16 * (1 + cos_t * cos_t)
    glow = lit_air[..., None] * (blue_amt[..., None] * np.array([0.3, 0.55, 1.0], np.float32) * (rayleigh + 0.35 * hg)[..., None]
                                 + warm_amt[..., None] * np.array([1.0, 0.62, 0.32], np.float32) * (1.2 * hg)[..., None])
    glow *= (cosg > 0)[..., None]
    region = sky[r0:r1][:, cols]
    sky[r0:r1, cols] = region * (1 - cover[..., None]) + surface * cover[..., None] + glow
    print(f"sky: planet {time.time() - t0:.1f}s", flush=True)

    assert np.isfinite(sky).all()
    s.save_display_image(s.srgb_encode(.186*s.soft_clip(sky*4.4)), path, quality=97)
    print(f"sky: saved {path} {time.time() - t0:.1f}s", flush=True)


SKY_PATH = os.path.join(OUT, "SpaceSky.jpg")
# Far enough that head movement shows no parallax, near enough for preview cameras (100 m clip).
SKY_RADIUS = 90.0
if not (LOOK and os.path.exists(SKY_PATH) and os.environ.get("VPENV_KEEP_SKY")):
    paint_sky(SKY_W, SKY_PATH)
if os.environ.get("VPENV_SKY_ONLY"):
    sys.exit(0)

# ---------------------------------------------------------------- deck
scene = v.reset()
scene.cycles.max_bounces = 4
v.world_color((0.004, 0.005, 0.009), 1.0)

X0, X1, Y0, Y1 = -3.6, 3.6, -2.9, 5.2
RIB_H = 3.4


def mat_plates(name, color, seam_color, plate=1.2, roughness=0.5):
    """Square deck plates with thin dark seams and a little tone change per plate."""
    mat, nodes, links, bsdf = v._mat(name)
    bsdf.inputs["Roughness"].default_value = roughness
    bsdf.inputs["Metallic"].default_value = 0.21
    pos = v._world_pos(nodes)
    brick = nodes.new("ShaderNodeTexBrick"); brick.offset = 0.0; brick.squash = 1.0
    brick.inputs["Scale"].default_value = 1.0 / plate
    brick.inputs["Brick Width"].default_value = 1.0; brick.inputs["Row Height"].default_value = 1.0
    brick.inputs["Mortar Size"].default_value = 0.006 / plate; brick.inputs["Mortar Smooth"].default_value = 0.2
    brick.inputs["Color1"].default_value = (*color, 1)
    brick.inputs["Color2"].default_value = (*[c * 0.88 for c in color], 1)
    brick.inputs["Mortar"].default_value = (*seam_color, 1)
    links.new(pos, brick.inputs["Vector"])
    grit = nodes.new("ShaderNodeTexNoise"); grit.inputs["Scale"].default_value = 60; grit.inputs["Detail"].default_value = 8
    links.new(pos, grit.inputs["Vector"])
    mix = nodes.new("ShaderNodeMixRGB"); mix.blend_type = "OVERLAY"; mix.inputs[0].default_value = 0.63
    links.new(brick.outputs["Color"], mix.inputs[1]); links.new(grit.outputs["Color"], mix.inputs[2])
    links.new(mix.outputs[0], bsdf.inputs["Base Color"])
    return mat


deck = mat_plates("DeckPlates", (0.13, 0.136, 0.147), (0.02, 0.02, 0.022))
hull = v.mat_plain("Hull", (0.24, 0.245, 0.26), roughness=0.45, noise=0.06, noise_scale=4.0, metallic=0.5)
hull_dark = v.mat_plain("HullDark", (0.06, 0.065, 0.075), roughness=0.5, metallic=0.4)
# Satin, not polished: the glancing planet light catches the outer bevels.
rib_mat = v.mat_plain("Rib", (.204, .211, .222), roughness=.63, metallic=.31, noise=.38, noise_scale=35)
rail_mat = v.mat_plain("Rail", (.43, .44, .46), roughness=.52, metallic=.45)
bezel = v.mat_plain("Bezel", (0.012, 0.012, 0.012), roughness=0.3)
sofa_fabric = v.mat_fabric("SofaFabric", (0.42, 0.4, 0.37), weave=200)
cushion = v.mat_fabric("Cushion", (0.12, 0.2, 0.32), weave=180)
rug = v.mat_fabric("Rug", (0.07, 0.085, 0.12), weave=120)
walnut = v.mat_wood("Walnut", base=(0.22, 0.12, 0.06), dark=(0.09, 0.045, 0.02), plank_axis="X", plank_width=0.5)
ceramic = v.mat_plain("Ceramic", (0.78, 0.76, 0.72), roughness=0.45)
shade = v.mat_plain("Shade", (0.9, 0.86, 0.78), 0.9)
leaf = v.mat_plain("Leaf", (0.04, 0.12, 0.04), roughness=0.6, noise=0.3, noise_scale=14)
stem = v.mat_plain("Stem", (0.05, 0.07, 0.03), roughness=0.8)
strip_warm = v.mat_emit("StripWarm", (1, .48, .177), .234)
strip_cool = v.mat_emit("StripCool", (0.55, 0.75, 1.0), .256)
door_glow = v.mat_emit("DoorGlow", (0.6, 0.8, 1.0), .217)

shell, props = [], []

# Deck slab and its fascia.
shell.append(v.box("Floor", (X1 - X0, Y1 - Y0, 0.2), ((X0 + X1) / 2, (Y0 + Y1) / 2, -0.1), deck))
props.append(v.box("FasciaFront", (X1 - X0, 0.06, 0.35), (0, Y1 + 0.03, -0.15), hull_dark))
for side, x in (("L", X0 - 0.03), ("R", X1 + 0.03)):
    props.append(v.box(f"Fascia{side}", (0.06, Y1 - Y0, 0.35), (x, (Y0 + Y1) / 2, -0.15), hull_dark))
    # Inset light strips along the deck edges, like aircraft aisle lights.
    props.append(v.box(f"EdgeStrip{side}", (0.03, Y1 - Y0 - 0.6, 0.004), (x + (0.28 if side == "L" else -0.28), (Y0 + Y1) / 2 + 0.1, 0.002), strip_warm))
# Recessed access panels, latch plates and stepped sill down each aisle.
for sign in (-1, 1):
    x = 2.86*sign
    props.append(v.box("Channel", (.133, 7.75, .023), (3.18*sign, 1.15, .008), hull_dark, .005))
    for k in range(9):
        y = -2.25+.855*k
        panel = v.box("Access", (.414, .819, .019), (x, y, .008), hull, .006)
        panel.modifiers[0].segments = 1
        props.append(panel)
        for sgn in (-1, 1):
            props.append(v.box("Latch", (.114, .029, .006), (x, y+sgn*.326, .021), hull_dark))
        for j in range(5):
            props.append(v.box("Vent", (.243, .015, .005), (x, y+.042*(j-2), .021), hull_dark))
    for k in range(6):
        y = Y0+.6+k*(Y1-Y0-1)/5
        props.append(v.cylinder("Socket", .088, .063, (sign*3.45, y, .032), hull, 16))
        props.append(v.cylinder("Collar", .053, .087, (sign*3.45, y, .102), hull_dark, 16))

# Rear bulkhead: one smooth wall following the rib arch, with a lit doorway
# into the station.
def arch_wall(name, y, thickness, material, steps=64):
    """A wall filling the rib's half-ellipse, `thickness` deep, its face at `y`."""
    mesh = bpy.data.meshes.new(name)
    bm = bmesh.new()
    front, back = [], []
    for k in range(steps + 1):
        a = math.pi * k / steps
        x, z = X1 * math.cos(a), RIB_H * math.sin(a)
        front.append(bm.verts.new((x, y, z)))
        back.append(bm.verts.new((x, y - thickness, z)))
    bm.faces.new(front[::-1])
    bm.faces.new(back)
    for k in range(steps):
        bm.faces.new((front[k], front[k + 1], back[k + 1], back[k]))
    bm.faces.new((front[-1], front[0], back[0], back[-1]))
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
    bm.to_mesh(mesh); bm.free()
    obj = bpy.data.objects.new(name, mesh)
    bpy.context.scene.collection.objects.link(obj)
    obj.data.materials.append(material)
    return obj


shell.append(arch_wall("Bulkhead", Y0, 0.2, hull))
shell.append(v.box("Door", (1.1, 0.03, 2.15), (0, Y0 + 0.015, 1.075), hull_dark, bevel=0.005))
shell.append(v.box("DoorSeam", (0.006, 0.032, 2.1), (0, Y0 + 0.016, 1.075), v.mat_plain("Seam", (0.01, 0.01, 0.012))))
for name, size, loc in [("DoorFrameL", (0.03, 0.03, 2.15), (-0.57, Y0 + 0.015, 1.075)),
                        ("DoorFrameR", (0.03, 0.03, 2.15), (0.57, Y0 + 0.015, 1.075)),
                        ("DoorFrameT", (1.17, 0.03, 0.03), (0, Y0 + 0.015, 2.165))]:
    shell.append(v.box(name, size, loc, door_glow))
# Wall panels and a cool light line along the bulkhead.
for k, x in enumerate((-2.3, -1.3, 1.3, 2.3)):
    shell.append(v.box(f"WallPanel{k}", (0.8, 0.03, 1.3), (x, Y0 + 0.015, 1.25), hull_dark, bevel=0.01))
shell.append(v.box("BulkheadLine", (4.8, 0.02, 0.02), (0, Y0 + 0.02, 2.35), strip_cool))

# Structural ribs arching over the deck (clear of the picture: the front rib
# passes 5 degrees or more outside the screen's corners from the seat).
for j, y in enumerate((-1.3, 1.6, 4.6)):
    steps = 40
    for k in range(steps):
        a0 = math.pi * k / steps; a1 = math.pi * (k + 1) / steps
        p0 = (X1 * math.cos(a0), RIB_H * math.sin(a0)); p1 = (X1 * math.cos(a1), RIB_H * math.sin(a1))
        mx, mz = (p0[0] + p1[0]) / 2, (p0[1] + p1[1]) / 2
        length = math.hypot(p1[0] - p0[0], p1[1] - p0[1]) + 0.02
        angle = math.atan2(p1[1] - p0[1], p1[0] - p0[0])
        rib = v.box(f"Rib{j}_{k}", (length, .181, .127), (mx, y, mz), rib_mat,
                    bevel=.009, rotation=(0, -angle, 0))
        rib.modifiers[0].segments = 1
        props.append(rib)
        props.append(v.box("Spline", (length, .025, .052), (mx, y-.093, mz),
                           hull_dark, rotation=(0, -angle, 0)))
        if k%5 == 2:
            props.append(v.box("Union", (.137, .232, .161), (mx, y, mz), hull, .009, (0, -angle, 0)))
            props.append(v.cylinder("Pin", .032, .027, (mx, y-.12, mz), hull_dark, 8, (math.pi/2, 0, 0)))
props.append(v.box("Spine", (0.14, 4.6 - Y0 + 0.1, 0.1), (0, (4.6 + Y0) / 2, RIB_H + 0.03), rib_mat))

# Railings along the sides and across the front (the front one is behind the screen).
for side, x in (("L", X0 + 0.15), ("R", X1 - 0.15)):
    for k in range(6):
        y = Y0 + 0.6 + k * (Y1 - Y0 - 1.0) / 5
        props.append(v.cylinder(f"Post{side}{k}", 0.022, 1.0, (x, y, 0.5), rail_mat, vertices=12))
    props.append(v.cylinder(f"Rail{side}", 0.025, Y1 - Y0 - 0.9, (x, (Y0 + Y1) / 2 + 0.05, 1.0), rail_mat, vertices=12,
                            rotation=(math.radians(90), 0, 0)))
    props.append(v.cylinder(f"MidRail{side}", 0.012, Y1 - Y0 - 0.9, (x, (Y0 + Y1) / 2 + 0.05, 0.5), rail_mat, vertices=8,
                            rotation=(math.radians(90), 0, 0)))
for k in range(5):
    props.append(v.cylinder(f"PostF{k}", 0.022, 1.0, (X0 + 0.15 + k * (X1 - X0 - 0.3) / 4, Y1 - 0.15, 0.5), rail_mat, vertices=12))
props.append(v.cylinder("RailF", 0.025, X1 - X0 - 0.3, (0, Y1 - 0.15, 1.0), rail_mat, vertices=12, rotation=(0, math.radians(90), 0)))

# ---------------------------------------------------------------- picture
SCREEN_W, SCREEN_H, SCREEN_Z, SCREEN_Y = 3.4, 3.4 * 9 / 16, 1.5, 4.0
props.append(v.box("Bezel", (SCREEN_W + 0.05, 0.05, SCREEN_H + 0.05), (0, SCREEN_Y + 0.03, SCREEN_Z), bezel, bevel=0.01))
screen_black = v.mat_plain("ScreenBlack", (0.0, 0.0, 0.0), roughness=0.2)
screen = v.plane("Screen", SCREEN_W, SCREEN_H, (0, SCREEN_Y - 0.002, SCREEN_Z), (0, 0, 0), screen_black)

# ---------------------------------------------------------------- seating
props += v.sofa("Sofa", (0, -0.45, 0), 2.5, sofa_fabric, hull_dark, depth=0.98, seat_h=0.42)
props.append(v.box("Pillow0", (0.44, 0.14, 0.4), (-0.9, -0.68, 0.7), cushion, bevel=0.06,
                   rotation=(math.radians(-12), 0, math.radians(8))))
props.append(v.box("Pillow1", (0.44, 0.14, 0.4), (0.9, -0.68, 0.7), cushion, bevel=0.06,
                   rotation=(math.radians(-12), 0, math.radians(-9))))
props.append(v.cylinder("Rug", 1.6, 0.012, (0, 0.6, 0.006), rug, vertices=64))
props.append(v.box("CoffeeTop", (1.0, 0.5, 0.035), (0, 0.9, 0.36), walnut, bevel=0.006))
for sx in (-1, 1):
    props.append(v.box(f"CoffeeLeg{sx}", (0.04, 0.42, 0.34), (sx * 0.44, 0.9, 0.17), hull_dark))
props.append(v.cylinder("Mug", 0.04, 0.09, (0.25, 0.85, 0.423), ceramic))
props.append(v.box("SideTable", (0.42, 0.42, 0.48), (1.6, -0.45, 0.24), hull_dark, bevel=0.01))
props += v.table_lamp("SideLamp", (1.6, -0.45, 0.48), ceramic, shade, v.kelvin(2700), energy=10)
props += v.plant("Plant", (X0 + 0.6, Y0 + 0.6, 0), ceramic, leaf, rng, height=1.3, mat_stem=stem)

# ---------------------------------------------------------------- lights
v.area_light("PortBounce", 3.4, (-1.716, 2.21, 2.74), (0, 0, 0), 22, (.4, .62, 1), size_y=2.4)
v.area_light("ArchWash", 2.9, (0, 2.76, 1.74), (math.pi/2, 0, 0), 41, (.59, .714, 1), size_y=2.1)
# Planet-shine from the right, starlight-cool and soft.
pl = PLANET_DIR
v.area_light("PlanetShine", 6.0, (pl[0] * 9, pl[1] * 9, 1.2 + pl[2] * 9), (0, 0, 0), 842, (0.5, 0.65, 1.0))
bpy.data.objects["PlanetShine"].rotation_euler = (-bpy.data.objects["PlanetShine"].location).to_track_quat("-Z", "Y").to_euler()
v.area_light("PictureGlow", 2.8, (0, SCREEN_Y - 0.5, SCREEN_Z), (math.radians(-90), 0, 0), 12, (0.75, 0.82, 1.0), size_y=1.5)
v.area_light("DoorSpill", 1.0, (0, Y0 + 0.3, 2.3), (math.radians(30), 0, 0), 8, (0.6, 0.8, 1.0), size_y=0.4)
for side, x in (("L", X0 + 0.3), ("R", X1 - 0.3)):
    for k in range(4):
        v.point_light(f"Aisle{side}{k}", (x, Y0 + 0.8 + k * 2.0, 0.08), 2.5, v.kelvin(3000), radius=0.05)

# ---------------------------------------------------------------- look check (no bake)
if LOOK:
    s.sky_sphere("Sky", SKY_RADIUS, SKY_PATH)
    scene.view_settings.view_transform = "AgX"
    scene.view_settings.look = "AgX - Medium High Contrast"
    scene.view_settings.exposure = float(os.environ.get("VPENV_EXPOSURE", str(EXPOSURE)))
    v.preview(os.path.join(OUT, "look_front.png"), samples=128, size=(1280, 720))
    v.preview(os.path.join(OUT, "look_left.png"), target=(-3.0, 1.6, 1.25), samples=128, size=(1280, 720))
    v.preview(os.path.join(OUT, "look_right.png"), target=(3.0, 1.9, 1.3), samples=128, size=(1280, 720))
    sys.exit(0)

# ---------------------------------------------------------------- bake
groups = {
    "Floor": (shell[:1], SIZE),
    "Structure": (shell[1:], SIZE // 2),
    "Furnishings": (props, SIZE),
}
joined = {name: (v.join(objs, name), size) for name, (objs, size) in groups.items()}
for name, (obj, size) in joined.items():
    v.lightmap_uvs(obj)
baked = {}
for name, (obj, size) in joined.items():
    raw = v.bake(obj, size, SAMPLES, OUT)
    image = os.path.join(OUT, f"{name}.jpg")
    v.denoise_to_png(raw, image, size, exposure=EXPOSURE)
    os.remove(raw)
    baked[name] = image
for name, (obj, size) in joined.items():
    v.use_baked(obj, baked[name], f"{name}Baked")

for obj in [o for o in bpy.data.objects if o.type == "LIGHT"]:
    bpy.data.objects.remove(obj)
bpy.context.scene.world.node_tree.nodes["Background"].inputs[1].default_value = 0.0

# The sky goes in after the bake: it never passes through a lightmap or OIDN.
sky = s.sky_sphere("Sky", SKY_RADIUS, SKY_PATH)
print(f"sky sphere faces inward: {s.check_inward(sky):.3f}")
v.export_usdz(os.path.join(OUT, "SpaceDeck.usdz"))
scene.cycles.max_bounces = 0
v.preview(os.path.join(OUT, "SpaceDeckPreview.png"), target=(0, 4, 1.32), lens=14, samples=8)
scene.render.image_settings.file_format = "JPEG"
scene.render.image_settings.quality = 93
bpy.data.images["Render Result"].save_render(os.path.join(OUT, "SpaceDeckPreview.jpg"), scene=scene)
bpy.ops.wm.save_as_mainfile(filepath=os.path.join(OUT, "SpaceDeck.blend"))
print("DONE", OUT)

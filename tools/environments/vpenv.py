"""Shared helpers for VPStudio Blender environments.

Rooms are built in Blender units (metres), Z up, with the viewer's seat at the
origin facing +Y. USD export converts to Y up, so +Y becomes RealityKit's -Z
(straight ahead). The video surface is one mesh named exactly "Screen"; no
other object name may contain screen, display, tv, monitor, cinema or video.

Lighting is baked into textures with Cycles and the exported materials are
emissive, so RealityKit shows the baked look regardless of its own lighting.
"""
import math
import os
import random

import bpy
import bmesh
from mathutils import Vector

# ---------------------------------------------------------------- scene


def reset(samples=256):
    bpy.ops.wm.read_factory_settings(use_empty=True)
    scene = bpy.context.scene
    scene.render.engine = "CYCLES"
    prefs = bpy.context.preferences.addons["cycles"].preferences
    prefs.compute_device_type = "METAL"
    prefs.get_devices()
    for device in prefs.devices:
        device.use = device.type == "METAL"
    scene.cycles.device = "GPU"
    scene.cycles.samples = samples
    scene.cycles.use_denoising = True
    scene.view_settings.view_transform = "Standard"
    scene.view_settings.look = "None"
    scene.unit_settings.system = "METRIC"
    return scene


def world_color(color, strength=1.0):
    world = bpy.data.worlds.new("World")
    bpy.context.scene.world = world
    world.use_nodes = True
    bg = world.node_tree.nodes["Background"]
    bg.inputs[0].default_value = (*color, 1)
    bg.inputs[1].default_value = strength


# ---------------------------------------------------------------- materials


def _mat(name):
    mat = bpy.data.materials.new(name)
    mat.use_nodes = True
    nodes, links = mat.node_tree.nodes, mat.node_tree.links
    bsdf = nodes["Principled BSDF"]
    return mat, nodes, links, bsdf


def _world_pos(nodes):
    geo = nodes.new("ShaderNodeNewGeometry")
    return geo.outputs["Position"]


def mat_plain(name, color, roughness=0.6, noise=0.0, noise_scale=8.0, metallic=0.0):
    """A flat colour, optionally broken up with subtle large-scale noise."""
    mat, nodes, links, bsdf = _mat(name)
    bsdf.inputs["Roughness"].default_value = roughness
    bsdf.inputs["Metallic"].default_value = metallic
    if noise <= 0:
        bsdf.inputs["Base Color"].default_value = (*color, 1)
        return mat
    tex = nodes.new("ShaderNodeTexNoise")
    tex.inputs["Scale"].default_value = noise_scale
    tex.inputs["Detail"].default_value = 6
    links.new(_world_pos(nodes), tex.inputs["Vector"])
    ramp = nodes.new("ShaderNodeValToRGB")
    dark = [max(0, c * (1 - noise)) for c in color]
    light = [min(1, c * (1 + noise)) for c in color]
    ramp.color_ramp.elements[0].color = (*dark, 1)
    ramp.color_ramp.elements[1].color = (*light, 1)
    links.new(tex.outputs["Fac"], ramp.inputs["Fac"])
    links.new(ramp.outputs["Color"], bsdf.inputs["Base Color"])
    return mat


def mat_wood(name, base=(0.32, 0.18, 0.09), dark=(0.16, 0.08, 0.035), plank_axis="X",
             plank_width=0.18, roughness=0.45, grain_scale=3.0, grain_direction=None):
    """Planks with grain along `plank_axis` and per-plank tone variation.

    plank_axis "H" makes horizontal wall boards: seams step up the wall (Z),
    so the same material works on walls facing X and walls facing Y."""
    mat, nodes, links, bsdf = _mat(name)
    bsdf.inputs["Roughness"].default_value = roughness
    pos = _world_pos(nodes)
    sep = nodes.new("ShaderNodeSeparateXYZ")
    links.new(pos, sep.inputs[0])
    across = {"X": "Y", "Y": "X", "H": "Z"}[plank_axis]
    # Per-plank random tone: floor(across / width) -> white noise.
    div = nodes.new("ShaderNodeMath"); div.operation = "DIVIDE"; div.inputs[1].default_value = plank_width
    links.new(sep.outputs[across], div.inputs[0])
    flo = nodes.new("ShaderNodeMath"); flo.operation = "FLOOR"
    links.new(div.outputs[0], flo.inputs[0])
    white = nodes.new("ShaderNodeTexWhiteNoise"); white.noise_dimensions = "1D"
    links.new(flo.outputs[0], white.inputs["W"])
    # Grain: stretched noise along the plank.
    mapping = nodes.new("ShaderNodeMapping")
    mapping.inputs["Scale"].default_value = {"X": (0.25, 6.0, 6.0), "Y": (6.0, 0.25, 6.0), "H": (0.25, 0.25, 6.0)}[plank_axis]
    links.new(pos, mapping.inputs["Vector"])
    grain = nodes.new("ShaderNodeTexWave"); grain.wave_type = "BANDS"
    # Bands are lines of constant coordinate, so stripes along the plank need
    # the across axis (Z on vertical panels, where across-Y never changes).
    grain.bands_direction = grain_direction or {"X": "Y", "Y": "X", "H": "Z"}[plank_axis]
    grain.inputs["Scale"].default_value = grain_scale
    grain.inputs["Distortion"].default_value = 2.5
    grain.inputs["Detail"].default_value = 3
    links.new(mapping.outputs[0], grain.inputs["Vector"])
    mix_fac = nodes.new("ShaderNodeMath"); mix_fac.operation = "MULTIPLY_ADD"
    mix_fac.inputs[1].default_value = 0.55
    links.new(grain.outputs["Fac"], mix_fac.inputs[0])
    links.new(white.outputs["Value"], mix_fac.inputs[2])
    clamp = nodes.new("ShaderNodeClamp")
    links.new(mix_fac.outputs[0], clamp.inputs[0])
    ramp = nodes.new("ShaderNodeValToRGB")
    ramp.color_ramp.elements[0].color = (*dark, 1)
    ramp.color_ramp.elements[1].color = (*base, 1)
    links.new(clamp.outputs[0], ramp.inputs["Fac"])
    # Thin dark seams between planks.
    frac = nodes.new("ShaderNodeMath"); frac.operation = "FRACT"
    links.new(div.outputs[0], frac.inputs[0])
    seam = nodes.new("ShaderNodeMath"); seam.operation = "GREATER_THAN"; seam.inputs[1].default_value = 0.035
    links.new(frac.outputs[0], seam.inputs[0])
    mul = nodes.new("ShaderNodeMixRGB"); mul.blend_type = "MULTIPLY"; mul.inputs[0].default_value = 1
    links.new(ramp.outputs["Color"], mul.inputs[1])
    seam_col = nodes.new("ShaderNodeMapRange"); seam_col.inputs[3].default_value = 0.35; seam_col.inputs[4].default_value = 1.0
    links.new(seam.outputs[0], seam_col.inputs[0])
    links.new(seam_col.outputs[0], mul.inputs[2])
    links.new(mul.outputs[0], bsdf.inputs["Base Color"])
    return mat


def mat_stone(name, color=(0.42, 0.39, 0.35), mortar=(0.2, 0.19, 0.17), scale=(2.2, 2.2, 3.6), roughness=0.92):
    """Stacked fieldstone: Voronoi cells for stones, dark mortar at the cell edges,
    a random tone per stone and fine noise on its face. Cells are stretched by
    `scale` (lower = bigger stones; Z higher than X/Y lays them in courses)."""
    mat, nodes, links, bsdf = _mat(name)
    bsdf.inputs["Roughness"].default_value = roughness
    mapping = nodes.new("ShaderNodeMapping")
    mapping.inputs["Scale"].default_value = scale
    links.new(_world_pos(nodes), mapping.inputs["Vector"])
    cells = nodes.new("ShaderNodeTexVoronoi")
    cells.inputs["Randomness"].default_value = 0.85
    links.new(mapping.outputs[0], cells.inputs["Vector"])
    edges = nodes.new("ShaderNodeTexVoronoi"); edges.feature = "DISTANCE_TO_EDGE"
    edges.inputs["Randomness"].default_value = 0.85
    links.new(mapping.outputs[0], edges.inputs["Vector"])
    tone = nodes.new("ShaderNodeValToRGB")
    tone.color_ramp.elements[0].color = (*[c * 0.62 for c in color], 1)
    tone.color_ramp.elements[1].color = (*[min(1, c * 1.3) for c in color], 1)
    warm = tone.color_ramp.elements.new(0.5); warm.color = (min(1, color[0] * 1.12), color[1], color[2] * 0.88, 1)
    links.new(cells.outputs["Color"], tone.inputs["Fac"])
    face = nodes.new("ShaderNodeTexNoise"); face.inputs["Scale"].default_value = 18; face.inputs["Detail"].default_value = 8
    links.new(_world_pos(nodes), face.inputs["Vector"])
    face_mix = nodes.new("ShaderNodeMixRGB"); face_mix.blend_type = "OVERLAY"; face_mix.inputs[0].default_value = 0.35
    links.new(tone.outputs["Color"], face_mix.inputs[1]); links.new(face.outputs["Color"], face_mix.inputs[2])
    joint = nodes.new("ShaderNodeMapRange")
    joint.inputs[1].default_value = 0.02; joint.inputs[2].default_value = 0.06
    links.new(edges.outputs["Distance"], joint.inputs[0])
    out = nodes.new("ShaderNodeMixRGB")
    links.new(joint.outputs[0], out.inputs[0])
    out.inputs[1].default_value = (*mortar, 1)
    links.new(face_mix.outputs[0], out.inputs[2])
    links.new(out.outputs[0], bsdf.inputs["Base Color"])
    return mat


def mat_fabric(name, color, weave=220.0, roughness=0.95):
    mat, nodes, links, bsdf = _mat(name)
    bsdf.inputs["Roughness"].default_value = roughness
    bsdf.inputs["Sheen Weight"].default_value = 0.4
    pos = _world_pos(nodes)
    noise = nodes.new("ShaderNodeTexNoise"); noise.inputs["Scale"].default_value = weave; noise.inputs["Detail"].default_value = 2
    links.new(pos, noise.inputs["Vector"])
    big = nodes.new("ShaderNodeTexNoise"); big.inputs["Scale"].default_value = 3.0
    links.new(pos, big.inputs["Vector"])
    add = nodes.new("ShaderNodeMath"); add.operation = "ADD"
    links.new(noise.outputs["Fac"], add.inputs[0]); links.new(big.outputs["Fac"], add.inputs[1])
    ramp = nodes.new("ShaderNodeValToRGB")
    ramp.color_ramp.elements[0].position = 0.6; ramp.color_ramp.elements[1].position = 1.4
    ramp.color_ramp.elements[0].color = (*[c * 0.78 for c in color], 1)
    ramp.color_ramp.elements[1].color = (*[min(1, c * 1.12) for c in color], 1)
    mr = nodes.new("ShaderNodeMapRange"); mr.inputs[1].default_value = 0.6; mr.inputs[2].default_value = 1.4
    links.new(add.outputs[0], mr.inputs[0])
    links.new(mr.outputs[0], ramp.inputs["Fac"])
    links.new(ramp.outputs["Color"], bsdf.inputs["Base Color"])
    return mat


def mat_emit(name, color, strength):
    mat, nodes, links, bsdf = _mat(name)
    bsdf.inputs["Base Color"].default_value = (0, 0, 0, 1)
    bsdf.inputs["Emission Color"].default_value = (*color, 1)
    bsdf.inputs["Emission Strength"].default_value = strength
    return mat


def mat_glass(name, tint=(0.9, 0.95, 1.0)):
    mat, nodes, links, bsdf = _mat(name)
    bsdf.inputs["Base Color"].default_value = (*tint, 1)
    bsdf.inputs["Transmission Weight"].default_value = 1.0
    bsdf.inputs["Roughness"].default_value = 0.02
    return mat


# ---------------------------------------------------------------- geometry


def _link(obj):
    bpy.context.scene.collection.objects.link(obj)
    return obj


def box(name, size, location, material, bevel=0.0, rotation=(0, 0, 0)):
    """Axis-aligned box of `size` (x, y, z) centred at `location`."""
    mesh = bpy.data.meshes.new(name)
    bm = bmesh.new()
    bmesh.ops.create_cube(bm, size=1.0)
    for v in bm.verts:
        v.co.x *= size[0]; v.co.y *= size[1]; v.co.z *= size[2]
    bm.to_mesh(mesh); bm.free()
    obj = _link(bpy.data.objects.new(name, mesh))
    obj.location = location
    obj.rotation_euler = rotation
    obj.data.materials.append(material)
    if bevel > 0:
        mod = obj.modifiers.new("Bevel", "BEVEL")
        mod.width = bevel; mod.segments = 3; mod.limit_method = "ANGLE"
    return obj


def plane(name, width, height, location, rotation, material):
    """A width x height rectangle in its local XZ plane, facing local -Y."""
    mesh = bpy.data.meshes.new(name)
    w, h = width / 2, height / 2
    verts = [(-w, 0, -h), (w, 0, -h), (w, 0, h), (-w, 0, h)]
    mesh.from_pydata(verts, [], [(0, 1, 2, 3)])
    mesh.uv_layers.new(name="UVMap")
    for loop, uv in zip(mesh.uv_layers[0].data, [(0, 0), (1, 0), (1, 1), (0, 1)]):
        loop.uv = uv
    obj = _link(bpy.data.objects.new(name, mesh))
    obj.location = location
    obj.rotation_euler = rotation
    obj.data.materials.append(material)
    return obj


def cylinder(name, radius, depth, location, material, vertices=32, rotation=(0, 0, 0)):
    mesh = bpy.data.meshes.new(name)
    bm = bmesh.new()
    bmesh.ops.create_cone(bm, cap_ends=True, segments=vertices, radius1=radius, radius2=radius, depth=depth)
    bm.to_mesh(mesh); bm.free()
    obj = _link(bpy.data.objects.new(name, mesh))
    obj.location = location; obj.rotation_euler = rotation
    obj.data.materials.append(material)
    return obj


def cone(name, r1, r2, depth, location, material, vertices=32):
    mesh = bpy.data.meshes.new(name)
    bm = bmesh.new()
    bmesh.ops.create_cone(bm, cap_ends=True, segments=vertices, radius1=r1, radius2=r2, depth=depth)
    bm.to_mesh(mesh); bm.free()
    obj = _link(bpy.data.objects.new(name, mesh))
    obj.location = location
    obj.data.materials.append(material)
    return obj


def sphere(name, radius, location, material, scale=(1, 1, 1)):
    mesh = bpy.data.meshes.new(name)
    bm = bmesh.new()
    bmesh.ops.create_uvsphere(bm, u_segments=24, v_segments=16, radius=radius)
    bm.to_mesh(mesh); bm.free()
    obj = _link(bpy.data.objects.new(name, mesh))
    obj.location = location; obj.scale = scale
    obj.data.materials.append(material)
    for poly in obj.data.polygons:
        poly.use_smooth = True
    return obj


def area_light(name, size, location, rotation, energy, color, shape="RECTANGLE", size_y=None):
    data = bpy.data.lights.new(name, "AREA")
    data.energy = energy; data.color = color; data.shape = shape
    data.size = size
    if size_y is not None:
        data.size_y = size_y
    obj = _link(bpy.data.objects.new(name, data))
    obj.location = location; obj.rotation_euler = rotation
    return obj


def point_light(name, location, energy, color, radius=0.05):
    data = bpy.data.lights.new(name, "POINT")
    data.energy = energy; data.color = color; data.shadow_soft_size = radius
    obj = _link(bpy.data.objects.new(name, data))
    obj.location = location
    return obj


def sun(name, rotation, energy, color, angle=0.02):
    data = bpy.data.lights.new(name, "SUN")
    data.energy = energy; data.color = color; data.angle = angle
    obj = _link(bpy.data.objects.new(name, data))
    obj.rotation_euler = rotation
    return obj


def kelvin(k):
    """Approximate blackbody colour for warm/cool light."""
    t = k / 100.0
    r = 255 if t <= 66 else 329.698727446 * ((t - 60) ** -0.1332047592)
    g = 99.4708025861 * math.log(t) - 161.1195681661 if t <= 66 else 288.1221695283 * ((t - 60) ** -0.0755148492)
    b = 255 if t >= 66 else (0 if t <= 19 else 138.5177312231 * math.log(t - 10) - 305.0447927307)
    return tuple(max(0, min(255, c)) / 255.0 for c in (r, g, b))


# ---------------------------------------------------------------- furniture


def sofa(prefix, center, width, mat_fabric_, mat_leg, facing=0.0, depth=0.95, seat_h=0.44):
    """A three-cushion sofa centred at `center`, back toward -Y (viewer faces +Y)."""
    parts = []
    x, y, z = center
    parts.append(box(f"{prefix}Base", (width, depth, 0.22), (x, y, z + 0.18), mat_fabric_, bevel=0.03))
    cushions = 3
    cw = (width - 0.3) / cushions
    for i in range(cushions):
        cx = x - (width - 0.3) / 2 + cw * (i + 0.5)
        parts.append(box(f"{prefix}Seat{i}", (cw - 0.02, depth - 0.25, 0.16), (cx, y + 0.08, z + seat_h - 0.04), mat_fabric_, bevel=0.05))
        parts.append(box(f"{prefix}Back{i}", (cw - 0.02, 0.2, 0.42), (cx, y - depth / 2 + 0.17, z + seat_h + 0.2), mat_fabric_, bevel=0.06,
                         rotation=(math.radians(-8), 0, 0)))
    for side in (-1, 1):
        parts.append(box(f"{prefix}Arm{side}", (0.16, depth, 0.36), (x + side * (width / 2 - 0.08), y, z + 0.42), mat_fabric_, bevel=0.05))
    for sx in (-1, 1):
        for sy in (-1, 1):
            parts.append(box(f"{prefix}Leg{sx}{sy}", (0.04, 0.04, 0.08), (x + sx * (width / 2 - 0.1), y + sy * (depth / 2 - 0.1), z + 0.04), mat_leg))
    return parts


def bookshelf(prefix, location, width, height, mat_frame, rng, shelves=4, depth=0.32):
    parts = []
    x, y, z = location
    parts.append(box(f"{prefix}Back", (width, 0.02, height), (x, y + depth / 2 - 0.01, z + height / 2), mat_frame))
    for side in (-1, 1):
        parts.append(box(f"{prefix}Side{side}", (0.03, depth, height), (x + side * (width / 2 - 0.015), y, z + height / 2), mat_frame))
    palette = [(0.45, 0.12, 0.08), (0.12, 0.2, 0.35), (0.6, 0.5, 0.3), (0.15, 0.3, 0.18), (0.75, 0.7, 0.6), (0.3, 0.15, 0.3), (0.08, 0.08, 0.08)]
    book_mats = [mat_plain(f"{prefix}Book{i}", c, 0.7, noise=0.1) for i, c in enumerate(palette)]
    for s in range(shelves + 1):
        sz = z + s * (height / shelves)
        parts.append(box(f"{prefix}Shelf{s}", (width - 0.04, depth, 0.025), (x, y, sz + 0.0125), mat_frame))
        if s == shelves:
            continue
        bx = x - width / 2 + 0.06
        while bx < x + width / 2 - 0.08:
            if rng.random() < 0.12:
                bx += rng.uniform(0.06, 0.18)
                continue
            bw = rng.uniform(0.025, 0.05); bh = rng.uniform(0.17, 0.27); bd = rng.uniform(0.15, 0.22)
            tilt = math.radians(rng.uniform(-4, 4)) if rng.random() < 0.15 else 0
            parts.append(box(f"{prefix}B{s}_{len(parts)}", (bw, bd, bh), (bx + bw / 2, y - depth / 2 + bd / 2 + 0.03, sz + 0.025 + bh / 2),
                             rng.choice(book_mats), rotation=(0, tilt, 0)))
            bx += bw + 0.003
    return parts


def plant(prefix, location, mat_pot, mat_leaf, rng, height=1.3, mat_stem=None):
    """A leafy floor plant: stems fanning out from the pot, thin leaves at the tips."""
    x, y, z = location
    parts = [cone(f"{prefix}Pot", 0.17, 0.21, 0.32, (x, y, z + 0.16), mat_pot)]
    stem_mat = mat_stem or mat_leaf
    for i in range(11):
        a = rng.uniform(0, math.tau); lean = rng.uniform(0.15, 0.45); h = rng.uniform(0.6, height)
        tip = (x + math.cos(a) * lean * h, y + math.sin(a) * lean * h, z + 0.3 + h)
        mid = ((x + tip[0]) / 2, (y + tip[1]) / 2, (z + 0.3 + tip[2]) / 2)
        stem = cylinder(f"{prefix}Stem{i}", 0.008, h, mid, stem_mat, vertices=6)
        stem.rotation_euler = (0, lean, a)
        parts.append(stem)
        for j in range(3):
            t = 0.55 + j * 0.2
            px = x + (tip[0] - x) * t; py = y + (tip[1] - y) * t; pz = z + 0.3 + (tip[2] - z - 0.3) * t
            leaf = sphere(f"{prefix}Leaf{i}_{j}", 0.1, (px, py, pz), mat_leaf, scale=(1.6, 0.12, 0.55))
            leaf.rotation_euler = (rng.uniform(-0.5, 0.5), rng.uniform(-0.8, 0.8), a + rng.uniform(-0.6, 0.6))
            parts.append(leaf)
    return parts


def table_lamp(prefix, location, mat_base, mat_shade, warm, energy=12):
    x, y, z = location
    parts = [cylinder(f"{prefix}Base", 0.07, 0.34, (x, y, z + 0.17), mat_base),
             cone(f"{prefix}Shade", 0.2, 0.13, 0.26, (x, y, z + 0.47), mat_shade)]
    point_light(f"{prefix}Bulb", (x, y, z + 0.44), energy, warm, radius=0.06)
    return parts


# ---------------------------------------------------------------- bake and export


def apply_modifiers(objs):
    for obj in objs:
        bpy.context.view_layer.objects.active = obj
        for mod in list(obj.modifiers):
            bpy.ops.object.modifier_apply(modifier=mod.name)


def join(objs, name):
    bpy.ops.object.select_all(action="DESELECT")
    meshes = [o for o in objs if o.type == "MESH"]
    apply_modifiers(meshes)
    for o in meshes:
        o.select_set(True)
    bpy.context.view_layer.objects.active = meshes[0]
    bpy.ops.object.join()
    joined = bpy.context.view_layer.objects.active
    joined.name = name
    bpy.ops.object.transform_apply(location=False, rotation=True, scale=True)
    return joined


def lightmap_uvs(obj, margin=0.004):
    bpy.ops.object.select_all(action="DESELECT")
    obj.select_set(True)
    bpy.context.view_layer.objects.active = obj
    uv = obj.data.uv_layers.get("Bake") or obj.data.uv_layers.new(name="Bake")
    obj.data.uv_layers.active = uv
    bpy.ops.object.mode_set(mode="EDIT")
    bpy.ops.mesh.select_all(action="SELECT")
    bpy.ops.uv.smart_project(angle_limit=math.radians(60), island_margin=margin, area_weight=1.0, scale_to_bounds=True)
    try:
        # Axis-aligned islands keep straight grain straight in the lightmap.
        bpy.ops.uv.pack_islands(margin=margin, rotate=True, rotate_method="AXIS_ALIGNED")
    except TypeError:
        bpy.ops.uv.pack_islands(margin=margin, rotate=False)
    bpy.ops.object.mode_set(mode="OBJECT")


def bake(obj, size, samples, out_dir):
    """Bake diffuse + emission lighting for `obj` into one image."""
    image = bpy.data.images.new(f"{obj.name}_bake", size, size, alpha=False, float_buffer=True)
    for slot in obj.material_slots:
        nodes = slot.material.node_tree.nodes
        node = nodes.new("ShaderNodeTexImage"); node.image = image; node.name = "BakeTarget"
        uvmap = nodes.new("ShaderNodeUVMap"); uvmap.uv_map = "Bake"
        slot.material.node_tree.links.new(uvmap.outputs[0], node.inputs[0])
        for n in nodes:
            n.select = False
        node.select = True
        nodes.active = node
    bpy.ops.object.select_all(action="DESELECT")
    obj.select_set(True)
    bpy.context.view_layer.objects.active = obj
    scene = bpy.context.scene
    scene.cycles.samples = samples
    scene.cycles.use_denoising = False
    bake_settings = scene.render.bake
    bake_settings.use_pass_direct = True; bake_settings.use_pass_indirect = True
    bake_settings.use_pass_diffuse = True; bake_settings.use_pass_glossy = False
    bake_settings.use_pass_transmission = True; bake_settings.use_pass_emit = True
    bake_settings.margin = 12
    bpy.ops.object.bake(type="COMBINED", uv_layer="Bake")
    raw = os.path.join(out_dir, f"{obj.name}_raw.exr")
    save_linear_exr(image, raw)
    return raw


def save_linear_exr(image, path):
    """Write a float image to EXR with no view transform.

    Image.save() runs pixels through the current scene's view transform, so a
    bake saved that way is already display-encoded before tone mapping runs.
    """
    linear = bpy.data.scenes.new("LinearSave")
    linear.view_settings.view_transform = "Raw"; linear.view_settings.look = "None"
    linear.view_settings.exposure = 0.0; linear.view_settings.gamma = 1.0
    linear.render.image_settings.file_format = "OPEN_EXR"
    linear.render.image_settings.color_depth = "32"
    image.save_render(path, scene=linear)
    bpy.data.scenes.remove(linear)


def denoise_to_png(raw_path, png_path, size, exposure=0.0, look="AgX - Medium High Contrast"):
    """Denoise a baked EXR with OIDN, then tone-map it with AgX into sRGB.

    The compositor only denoises (linear EXR in, linear EXR out). Tone mapping
    goes through Image.save_render with the bake scene's view settings, which
    is the same transform the look-check renders use.
    """
    scene = bpy.data.scenes.new("DenoisePass")
    scene.render.resolution_x = size; scene.render.resolution_y = size; scene.render.resolution_percentage = 100
    scene.render.image_settings.file_format = "OPEN_EXR"; scene.render.image_settings.color_depth = "32"
    # A new scene defaults to AgX, and the compositor bakes that view into
    # its output even for EXR. Keep this pass linear so AgX runs exactly once.
    scene.view_settings.view_transform = "Raw"; scene.view_settings.look = "None"
    scene.view_settings.exposure = 0.0
    scene.use_nodes = True
    tree = scene.node_tree
    for n in list(tree.nodes):
        tree.nodes.remove(n)
    img = tree.nodes.new("CompositorNodeImage"); img.image = bpy.data.images.load(raw_path)
    den = tree.nodes.new("CompositorNodeDenoise"); den.prefilter = "ACCURATE"
    comp = tree.nodes.new("CompositorNodeComposite")
    tree.links.new(img.outputs[0], den.inputs[0]); tree.links.new(den.outputs[0], comp.inputs[0])
    cam = bpy.data.objects.new("DenoiseCam", bpy.data.cameras.new("DenoiseCam"))
    scene.collection.objects.link(cam); scene.camera = cam
    denoised = raw_path.replace(".exr", "_denoised.exr")
    scene.render.filepath = denoised
    bpy.ops.render.render(write_still=True, scene=scene.name)
    bpy.data.scenes.remove(scene)

    tone = bpy.data.scenes.new("ToneMap")
    tone.view_settings.view_transform = "AgX"; tone.view_settings.look = look
    tone.view_settings.exposure = exposure
    if png_path.lower().endswith(".jpg"):
        tone.render.image_settings.file_format = "JPEG"; tone.render.image_settings.quality = 92
    else:
        tone.render.image_settings.file_format = "PNG"; tone.render.image_settings.color_depth = "8"
    linear = bpy.data.images.load(denoised, check_existing=False)
    linear.save_render(png_path, scene=tone)
    bpy.data.images.remove(linear)
    bpy.data.scenes.remove(tone)
    os.remove(denoised)


def use_baked(obj, png_path, name):
    """Replace materials with one emissive material showing the baked image."""
    mat, nodes, links, bsdf = _mat(name)
    bsdf.inputs["Base Color"].default_value = (0, 0, 0, 1)
    bsdf.inputs["Roughness"].default_value = 1.0
    bsdf.inputs["Specular IOR Level"].default_value = 0.0
    tex = nodes.new("ShaderNodeTexImage"); tex.image = bpy.data.images.load(png_path)
    uvmap = nodes.new("ShaderNodeUVMap"); uvmap.uv_map = "Bake"
    links.new(uvmap.outputs[0], tex.inputs[0])
    links.new(tex.outputs["Color"], bsdf.inputs["Emission Color"])
    bsdf.inputs["Emission Strength"].default_value = 1.0
    obj.data.materials.clear()
    obj.data.materials.append(mat)
    # Keep only the bake UVs, renamed to the conventional st set.
    for layer in list(obj.data.uv_layers):
        if layer.name != "Bake":
            obj.data.uv_layers.remove(layer)
    obj.data.uv_layers["Bake"].name = "UVMap"
    uvmap.uv_map = "UVMap"


def export_usdz(path):
    bpy.ops.object.select_all(action="DESELECT")
    bpy.ops.wm.usd_export(filepath=path, selected_objects_only=False, export_materials=True,
                          generate_preview_surface=True, export_textures=True, export_uvmaps=True,
                          export_normals=True, export_lights=False, export_cameras=False,
                          convert_orientation=True, export_global_forward_selection="NEGATIVE_Z",
                          export_global_up_selection="Y", triangulate_meshes=True,
                          usdz_downscale_size="KEEP", root_prim_path="/root")


def preview(path, eye=(0, 0, 1.15), target=(0, 3.5, 1.2), lens=20, samples=64, size=(1600, 900)):
    scene = bpy.context.scene
    cam = bpy.data.objects.new("PreviewCam", bpy.data.cameras.new("PreviewCam"))
    scene.collection.objects.link(cam)
    cam.data.lens = lens
    cam.location = eye
    direction = Vector(target) - Vector(eye)
    cam.rotation_euler = direction.to_track_quat("-Z", "Y").to_euler()
    scene.camera = cam
    scene.cycles.samples = samples; scene.cycles.use_denoising = True
    if not any(o.type == "LIGHT" for o in scene.objects):
        # A baked (emissive) room is already tone-mapped; show it as the headset would.
        scene.view_settings.view_transform = "Standard"; scene.view_settings.look = "None"
        scene.view_settings.exposure = 0.0
    scene.render.resolution_x, scene.render.resolution_y = size
    scene.render.image_settings.file_format = "PNG"
    scene.render.filepath = path
    bpy.ops.render.render(write_still=True)
    bpy.data.objects.remove(cam)


def cull_outer_faces(obj, bounds_min, bounds_max, tolerance=0.02):
    """Delete faces outside the room that face away from it.

    Wall exteriors, the floor's underside and the ceiling's top are never seen
    from the seat, but would otherwise take lightmap space.
    """
    import bmesh
    centre = (Vector(bounds_min) + Vector(bounds_max)) / 2
    bm = bmesh.new(); bm.from_mesh(obj.data)
    doomed = []
    for f in bm.faces:
        c = obj.matrix_world @ f.calc_center_median()
        outside = any(c[i] < bounds_min[i] - tolerance or c[i] > bounds_max[i] + tolerance for i in range(3))
        n = (obj.matrix_world.to_3x3() @ f.normal).normalized()
        if outside and n.dot(c - centre) > 0:
            doomed.append(f)
    bmesh.ops.delete(bm, geom=doomed, context="FACES")
    bm.to_mesh(obj.data); bm.free()
    return len(doomed)

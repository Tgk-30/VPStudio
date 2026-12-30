"""Joinery, textiles, a stone hearth and the bake pass shared by the two lodges."""
import math
import os
import random

import bpy
import numpy as np
from mathutils import Vector

import vpenv as v
import vpsky


def timber(name, base, axis="X", across="Z", width=.155):
    """Sawn boards: wandering early/latewood, dried pores and worn joint edges."""
    mat, nodes, links, bsdf = v._mat(name)
    pos = v._world_pos(nodes)
    tint = None
    for scale, weight in ((8, .50), (39, .35), (145, .15)):
        mapping = nodes.new("ShaderNodeVectorMath")
        mapping.operation = "MULTIPLY"
        mapping.inputs[1].default_value = tuple(scale*(.054 if k in axis else 1) for k in "XYZ")
        links.new(pos, mapping.inputs[0])
        noise = nodes.new("ShaderNodeTexNoise")
        noise.inputs["Scale"].default_value = 1.
        noise.inputs["Detail"].default_value = 4.
        noise.inputs["Distortion"].default_value = .36
        links.new(mapping.outputs[0], noise.inputs[0])
        node = nodes.new("ShaderNodeMath")
        node.operation = "MULTIPLY_ADD"
        links.new(noise.outputs["Fac"], node.inputs[0])
        node.inputs[1].default_value = weight
        if tint is not None:
            links.new(tint, node.inputs[2])
        else:
            node.inputs[2].default_value = 0
        tint = node.outputs[0]
    sep = nodes.new("ShaderNodeSeparateXYZ")
    links.new(pos, sep.inputs[0])
    div = nodes.new("ShaderNodeMath")
    div.operation = "DIVIDE"
    div.inputs[1].default_value = width
    links.new(sep.outputs[across], div.inputs[0])
    whole = nodes.new("ShaderNodeMath")
    whole.operation = "FLOOR"
    links.new(div.outputs[0], whole.inputs[0])
    random_board = nodes.new("ShaderNodeTexWhiteNoise")
    random_board.noise_dimensions = "1D"
    links.new(whole.outputs[0], random_board.inputs["W"])
    add = nodes.new("ShaderNodeMath")
    add.operation = "MULTIPLY_ADD"
    links.new(random_board.outputs[0], add.inputs[0])
    add.inputs[1].default_value = .104
    links.new(tint, add.inputs[2])
    colour = nodes.new("ShaderNodeValToRGB")
    ramp = colour.color_ramp
    ramp.elements[0].position = .318
    ramp.elements[1].position = .78
    # Set endpoints before inserting knots: Blender reorders the RNA collection.
    ramp.elements[0].color = (*[c*.29 for c in base], 1)
    ramp.elements[1].color = (*[c*1.38 for c in base], 1)
    for position, gain in ((.45, .70), (.475, .46), (.525, .82), (.636, 1.12)):
        ramp.elements.new(position).color = (*[c*gain for c in base], 1)
    links.new(add.outputs[0], colour.inputs[0])
    frac = nodes.new("ShaderNodeMath")
    frac.operation = "FRACT"
    links.new(div.outputs[0], frac.inputs[0])
    edge = nodes.new("ShaderNodeValToRGB")
    ramp = edge.color_ramp
    ramp.elements[0].color = (.18, .15, .13, 1)
    ramp.elements.new(.008).color = (.25, .21, .18, 1)
    ramp.elements.new(.018).color = (1.32, 1.21, 1.12, 1)
    ramp.elements.new(.04).color = (1, 1, 1, 1)
    ramp.elements.new(.98).color = (1, 1, 1, 1)
    ramp.elements[-1].color = (.25, .21, .18, 1)
    links.new(frac.outputs[0], edge.inputs[0])
    product = nodes.new("ShaderNodeMixRGB")
    product.blend_type = "MULTIPLY"
    product.inputs[0].default_value = 1
    links.new(colour.outputs[0], product.inputs[1])
    links.new(edge.outputs[0], product.inputs[2])
    links.new(product.outputs[0], bsdf.inputs["Base Color"])
    return mat


def kilim(out, winter):
    """Worn, undyed warp showing through hand-dyed stepped diamonds and borders."""
    n = 1536
    y, x = np.mgrid[:n, :n].astype(np.float32)/n
    rng = np.random.default_rng(712)
    grain = rng.normal(0, .034, (n, n)).astype(np.float32)
    u, t = np.floor(680*x)/680, np.floor(510*y)/510
    border = np.minimum(np.minimum(u, 1-u)*4, np.minimum(t, 1-t)*3)
    a, b = u*8, t*6
    diamond = np.abs(a%1-.5) + np.abs(b%1-.5)
    band = np.abs((a+b)%1-.5) + np.abs((a-b)%1-.5)
    indices = np.select([border < .025, border < .046, border < .069, border < .182, border < .21,
                         diamond < .07, diamond < .124, diamond < .24, diamond < .28, diamond < .33,
                         band < .29, band < .36],
                        [0, 2, 1, np.where(np.abs((a+t*6)*3%1-.5)+np.abs(border-.126)*7 < .38, 2, 3),
                         2, 2, 3, 1, 2, 3, 0, 2], default=1)
    palette = [[70, 33, 24], [98, 37, 24], [164, 115, 65], [36, 51, 44]] if winter else [
        [75, 53, 38], [126, 92, 66], [178, 147, 104], [45, 54, 61]]
    pile = 1 + grain + rng.normal(0, .04, (n, 1)) + .065*np.sin(x*math.tau*594)
    fade = vpsky.upsample(rng.random((42, 35)), n, n)*.36
    rgb = (np.array(palette)[indices]*(1-fade[:, :, None])+fade[:, :, None]*117)*pile[:, :, None]
    path = os.path.join(out, 'Wool.jpg')
    vpsky.save_display_image(rgb/255, path, quality=95)
    mat, nodes, links, bsdf = v._mat("Wool")
    tex = nodes.new("ShaderNodeTexImage")
    tex.image = bpy.data.images.load(path)
    mapping = nodes.new("ShaderNodeMapping")
    mapping.inputs["Scale"].default_value = (.25, 1/3, 1)
    mapping.inputs["Location"].default_value = (.5, -.02, 0)
    links.new(v._world_pos(nodes), mapping.inputs[0])
    links.new(mapping.outputs[0], tex.inputs[0])
    links.new(tex.outputs[0], bsdf.inputs["Base Color"])
    bsdf.inputs["Roughness"].default_value = .94
    return v.box("Kilim", (4, 3, .014), (0, 1.56, .008), mat, .005)


def swing(objects, x, y, angle):
    """Place a group built facing -Y against a diagonal or side wall."""
    for obj in objects:
        a, b = obj.location.xy
        obj.location.xy = x + a*math.cos(angle) - b*math.sin(angle), y + a*math.sin(angle) + b*math.cos(angle)
        obj.rotation_euler.z += angle


def hearth(out, h, oak, winter):
    """Split-face granite or pale limestone returns, blackened lintel and firebrick."""
    rng = random.Random(2416)
    iron = v.mat_plain("Iron", (.021, .016, .014))
    coal = v.mat_plain("Cinders", (.042, .019, .012), noise=.95, noise_scale=42)
    joints = v.mat_plain("Joints", (.076, .06, .042))
    rock = (.41, .34, .27) if winter else (.33, .314, .289)
    stones = []
    for i in range(8):
        value = rng.uniform(.62, 1.16)
        colour = tuple(c*value*rng.uniform(.946, 1.065) for c in rock)
        stone = v.mat_plain(f"Rock{i}", colour, noise=1, noise_scale=18)
        nodes, links = stone.node_tree.nodes, stone.node_tree.links
        pores = nodes.new("ShaderNodeTexNoise")
        pores.inputs["Scale"].default_value = 87
        links.new(v._world_pos(nodes), pores.inputs[0])
        bump = nodes.new("ShaderNodeBump")
        bump.inputs["Distance"].default_value = .003
        bump.inputs["Strength"].default_value = .71
        links.new(pores.outputs["Fac"], bump.inputs["Height"])
        links.new(bump.outputs[0], nodes["Principled BSDF"].inputs["Normal"])
        stones.append(stone)
    parts = []
    def slab(name, x, y, z, w, d, height, mat, bevel=.0):
        block = v.box(name, (w, d, height), (x, y, z), mat, bevel)
        if bevel:
            block.modifiers[0].segments = 1 if name == "Ashlar" else 2
        parts.append(block)
    slab("Plinth", 0, -.08, .064, 1.95, .83, .128, stones[3], .016)
    slab("Flue", 0, .36, h*.5, 1.63, .12, h, joints)
    slab("Hood", 0, .15, (h+.88)/2, 1.62, .30, h-.88, joints)
    for s in (-1, 1):
        slab("Jamb", .654*s, .15, .5, .312, .30, .78, joints)
    for x0, x1, bottom, top, courses in [(-.81, -.505, .13, .88, 4), (.505, .81, .13, .88, 4),
                                          (-.81, .81, .88, h, 12 if winter else 16)]:
        level = bottom
        heights = [rng.uniform(.66, 1.32) for _ in range(courses)]
        for weight in heights:
            step = (top-bottom)*weight/sum(heights)
            x = x0
            while x < x1-.001:
                w = rng.uniform(.23, .55)
                if x+w > x1-.17:
                    w = x1-x
                relief = rng.uniform(.036, .064)
                slab("Ashlar", x+w/2, -.5*relief, level+step/2, w-.006, relief+.018,
                     step-.005, rng.choice(stones), rng.uniform(.006, .015))
                x += w
            level += step
    slab("Lintel", 0, -.06, .898, 1.23, .07, .085, iron, .006)
    slab("Mantel", 0, -.126, 1.177, 1.91, .32, .126, oak, .012)
    slab("Lip", 0, -.13, 1.11, 1.76, .26, .048, oak, .009)
    for s in (-1, 1):
        slab("Corbel", s*.68, -.115, .997, .11, .19, .225, oak, .012)
        slab("Reveal", s*.49, .135, .505, .033, .37, .754, iron, .004)
    slab("Bed", 0, .08, .15, .98, .46, .05, coal)
    slab("Back", 0, .283, .504, 1, .035, .756, iron)
    for i in range(5):
        log = v.cylinder("Char", rng.uniform(.046, .059), rng.uniform(.43, .72),
                         (rng.uniform(-.086, .086), .04+i*.035, .21+i*.026), coal, vertices=10,
                         rotation=(0, math.pi/2+rng.uniform(-.2, .2), rng.uniform(-.28, .28)))
        parts.append(log)
    for i in range(8):
        slab("Grate", (i-3.5)*.11, -.09, .207, .015, .024, .125, iron, .002)
    slab("Rail", 0, -.091, .225, .83, .021, .018, iron, .003)
    # Broken coal seams and curling tongues on an opaque rear firebrick.
    r = np.random.default_rng(26)
    y, x = np.mgrid[0:640, 0:960]/960
    def smoke(n):
        return vpsky.upsample(r.random((n, 3*n)), 960, 640)-.5
    field = sum(smoke(n)*(.56**i) for i, n in enumerate((3, 7, 13, 32, 64)))
    flame = np.maximum(0, np.sin(np.pi*x)**2*(.37+field*.48)-y*.98)
    hot = np.clip(flame*2.6, 0, 1)
    rgb = np.stack([hot**.38, hot**1.1*.58, hot**2*.21], axis=-1)
    path = os.path.join(out, "Embers.jpg")
    vpsky.save_display_image(rgb*.76 + [.044, .016, .008], path, quality=94)
    back = v.plane("Embers", .952, .635, (0, .22, .50), (0, 0, 0), iron)
    back.data.uv_layers[0].name = "Bake"
    v.use_baked(back, path, "EmbersBaked")
    fire = [back, v.point_light("CoalLight", (0, .01, .406), 6, (1, .20, .034), .19),
            v.point_light("Spill", (0, -.32, .38), 11, (1, .30, .065), .31)]
    if winter:
        swing(parts+fire, 3.24, 3.27, -math.pi/4)
    else:
        swing(parts+fire, 3.115, 3.66, 0)
    return parts


def finish(name, out, groups, samples, exposure, bounds):
    scene = bpy.context.scene
    scene.cycles.max_bounces = 4
    scene.cycles.diffuse_bounces = 3
    if os.environ.get("VPENV_LOOK"):
        scene.view_settings.view_transform = "AgX"
        scene.view_settings.look = "AgX - Medium High Contrast"
        scene.view_settings.exposure = exposure
        v.preview(os.path.join(out, "look.png"), target=(0, 4, 1.3), lens=14, samples=samples)
        return
    # Preserve the original materials for *all* groups until the last indirect pass.
    joined = []
    for label, (parts, size) in groups.items():
        print("Unwrap", label, len(parts), flush=True)
        obj = v.join(parts, label)
        obj.data.name = label
        if label in ("Floor", "Walls", "Ceiling"):
            v.cull_outer_faces(obj, *bounds)
        v.lightmap_uvs(obj, margin=.0028)
        joined.append((obj, size, os.path.join(out, label+".jpg")))
    for obj, size, path in joined:
        print("Bake", obj.name, size, flush=True)
        raw = v.bake(obj, size, samples, out)
        v.denoise_to_png(raw, path, size, exposure=exposure)
        os.remove(raw)
    for obj, _, path in joined:
        v.use_baked(obj, path, obj.name+"Baked")
    for obj in list(scene.objects):
        if obj.type == "LIGHT":
            bpy.data.objects.remove(obj, do_unlink=True)
    scene.world.node_tree.nodes["Background"].inputs[1].default_value = 0
    scene.cycles.max_bounces = 0
    v.export_usdz(os.path.join(out, name+".usdz"))
    v.preview(os.path.join(out, name+"Preview.png"), target=(0, 4, 1.32), lens=14, samples=8)
    scene.render.image_settings.file_format = "JPEG"
    scene.render.image_settings.quality = 93
    bpy.data.images["Render Result"].save_render(os.path.join(out, name+"Preview.jpg"), scene=scene)

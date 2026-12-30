"""Original Aster screening room. Run under Blender 4.5 in background mode.

All modeling dimensions are in meters. +Y looks towards the screen, Z is up.
Bake diffuse bounce, fixture glow and occlusion into one UV set per module.
No dependencies on Blender's startup file, external assets, or user settings.
"""
from math import cos, sin, pi, radians
from pathlib import Path
import argparse
import sys

import bmesh
import bpy
import numpy as np
from mathutils import Matrix, Vector

parser = argparse.ArgumentParser()
parser.add_argument("output", type=Path)
parser.add_argument("--samples", type=int, default=48)
parser.add_argument("--metal", action="store_true")
parser.add_argument("--parts", nargs="+")
args = parser.parse_args(sys.argv[sys.argv.index("--") + 1:])
args.output.mkdir(parents=True, exist_ok=True)


def surface(name, color, metallic=0, roughness=0.55, glow=0, weave=0):
    mat = bpy.data.materials.new(name)
    mat.use_nodes = True
    tree = mat.node_tree
    shader = tree.nodes.get("Principled BSDF")
    shader.inputs["Base Color"].default_value = (*color, 1)
    shader.inputs["Roughness"].default_value = roughness
    shader.inputs["Metallic"].default_value = metallic
    if glow:
        shader.inputs["Emission Color"].default_value = (*color, 1)
        shader.inputs["Emission Strength"].default_value = glow
    if weave:
        # Texture is in object space so the UV chart cuts don't interrupt the grain.
        nodes = tree.nodes
        noise = nodes.new("ShaderNodeTexNoise")
        noise.inputs["Scale"].default_value = weave
        noise.inputs["Detail"].default_value = 3.0
        pos = nodes.new("ShaderNodeTexCoord")
        tree.links.new(pos.outputs["Object"], noise.inputs["Vector"])
        ramp = nodes.new("ShaderNodeValToRGB")
        for stop, scale, x in zip(ramp.color_ramp.elements, (0.72, 1.17), (0.29, 0.69)):
            stop.position = x
            stop.color = (*(c * scale for c in color), 1)
        tree.links.new(noise.outputs["Fac"], ramp.inputs["Fac"])
        tree.links.new(ramp.outputs[0], shader.inputs["Base Color"])
        if weave in (220, 123):
            # Bake fine leather grain into reflected highlights, not just albedo.
            bump = nodes.new("ShaderNodeBump")
            bump.inputs["Strength"].default_value = 0.33
            bump.inputs["Distance"].default_value = 0.00125
            tree.links.new(noise.outputs["Fac"], bump.inputs["Height"])
            tree.links.new(bump.outputs["Normal"], shader.inputs["Normal"])
    return mat


nappa = surface("Perforated black nappa", (0.007, 0.0075, 0.008), roughness=0.44, weave=220)
piping = surface("Satin piping", (0.027, 0.031, 0.038), 0.15, 0.33)
hide = surface("Graphite leather", (0.005, 0.005, 0.006), roughness=0.31, weave=123)
carbon = surface("Brushed carbon", (0.024, 0.028, 0.034), 0.21, 0.37, weave=74)
linen = surface("Midnight acoustic felt", (0.036, 0.046, 0.065), weave=87)
aluminum = surface("Anodized alloy", (0.112, 0.131, 0.164), 0.51, 0.3)
ebony = surface("Black mask", (0.009, 0.011, 0.017), roughness=0.65)
black = surface("Blackout", (0.0017, 0.0022, 0.003))
carpet = surface("Charcoal weave", (0.017, 0.019, 0.025), roughness=0.88, weave=28)
edge = surface("Blue cove", (0.045, 0.265, 0.86), glow=0.72)
guide = surface("Aisle ribbon", (0.42, 0.56, 0.77), glow=0.51)
pilot = surface("Pin light", (0.66, 0.83, 1), glow=0.84)
inlay = surface("Reflective trim", (0.22, 0.255, 0.29), glow=0.118)


def mesh(material, vertices, faces, smooth=False):
    data = bpy.data.meshes.new(material.name)
    data.from_pydata(vertices, [], faces)
    data.materials.append(material)
    data.update()
    obj = bpy.data.objects.new(material.name, data)
    bpy.context.scene.collection.objects.link(obj)
    if smooth:
        for p in data.polygons:
            p.use_smooth = True
    return obj


def box(mat, x, y, z, w, d, h, bevel=0, segments=2, pitch=0, roll=0):
    data = bmesh.new()
    bmesh.ops.create_cube(data, size=1)
    bmesh.ops.scale(data, verts=data.verts[:], vec=(w, d, h))
    if bevel:
        bmesh.ops.bevel(data, geom=data.edges[:], offset=min(bevel, min(w, d, h) * 0.48),
                        segments=segments, affect='EDGES', profile=0.54)
    orient = Matrix.Rotation(radians(pitch), 3, 'X') @ Matrix.Rotation(radians(roll), 3, 'Y')
    data.verts.index_update()
    obj = mesh(mat, [orient @ v.co + Vector((x, y, z)) for v in data.verts],
               [tuple(v.index for v in face.verts) for face in data.faces])
    data.free()
    if bevel:
        for poly in obj.data.polygons:
            poly.use_smooth = True
        obj.modifiers.new("Cushion normals", 'WEIGHTED_NORMAL').weight = 55
    return obj


def console(x):
    # A rounded console with an open, tapered 12 cm recess. The steel lip
    # catches the ceiling strips; the inner sleeve falls into shadow.
    n = 24
    profiles = [
        (0.074, 0.110, 0.016, 6, carbon), (0.074, 0.110, 0.567, 6, aluminum),
        (0.075, 0.110, 0.58, 6, ebony), (0.075, 0.107, 0.603, 6, ebony),
        (0.070, 0.103, 0.615, 6, ebony), (0.065, 0.065, 0.615, 2, aluminum),
        (0.062, 0.062, 0.619, 2, aluminum), (0.055, 0.055, 0.619, 2, aluminum),
        (0.053, 0.053, 0.615, 2, black), (0.047, 0.047, 0.495, 2, black)
    ]
    contours = []
    for rx, ry, z, power, mat in profiles:
        points = []
        for i in range(n):
            a = 2*pi*i/n
            factor = (abs(cos(a))**power + abs(sin(a))**power)**(-1/power)
            points.append((x + rx*cos(a)*factor, 0.319 + ry*sin(a)*factor, z))
        contours.append(points)
    for (_, _, _, _, mat), lower, upper in zip(profiles, contours, contours[1:]):
        mesh(mat, lower+upper, [(i, (i+1)%n, n+(i+1)%n, n+i) for i in range(n)], smooth=True)
    mesh(black, contours[-1], [tuple(range(n))])
    # A recessed pair of backlit recline switches.
    box(black, x, 0.397, 0.614, 0.061, 0.015, 0.005)
    for sign in (-1, 1):
        box(inlay, x+0.015*sign, 0.397, 0.617, 0.024, 0.011, 0.002)
        box(guide, x+0.015*sign, 0.397, 0.619, 0.009, 0.003, 0.001)


def light(pos, target, watts, color, width, depth=None):
    data = bpy.data.lights.new("Bounce", type="AREA")
    data.shape, data.energy, data.color, data.size = "RECTANGLE", watts, color, width
    data.size_y = depth or width
    obj = bpy.data.objects.new("Bounce", data)
    bpy.context.scene.collection.objects.link(obj)
    obj.location = pos
    obj.rotation_euler = (Vector(target) - obj.location).to_track_quat('-Z', 'Y').to_euler()


blue = (0.055, 0.255, 1)
soft = (0.96, 0.86, 0.72)
cool = (0.64, 0.77, 1)


def chair():
    # Separate headrest, lumbar channels, tilted shoulders and leather shell.
    box(black, 0, -0.01, 0.175, 0.69, 0.63, 0.35, 0.04, 1)
    box(hide, 0, 0.065, 0.315, 0.77, 0.79, 0.21, 0.083)
    box(nappa, 0, 0.083, 0.423, 0.729, 0.691, 0.186, 0.089, 3, -4)
    box(hide, 0, -0.383, 0.701, 0.735, 0.214, 0.969, 0.106, 3, 10)
    box(piping, 0, -0.337, 0.82, 0.737, 0.134, 0.693, 0.066, 2, 10)
    box(nappa, 0, -0.284, 0.826, 0.728, 0.198, 0.673, 0.095, 3, 10)
    for k in range(-2, 3):
        box(nappa, k*0.094, -0.194, 0.744, 0.094, 0.085, 0.435, 0.04, 2, 11)
    box(nappa, 0, -0.273, 1.059, 0.61, 0.198, 0.255, 0.097, 3, 11)
    box(hide, 0, -0.46, 1.125, 0.683, 0.148, 0.16, 0.071, 3, 10)
    box(aluminum, 0, -0.496, 0.71, 0.63, 0.01, 0.009, pitch=10)
    # Two leather arms with inset tables, illuminated controls and cup rings.
    for side in (-1, 1):
        x = side*0.429
        box(nappa, side*0.289, -0.178, 0.739, 0.135, 0.175, 0.514, 0.066, 2, 13)
        box(nappa, side*0.289, 0.074, 0.474, 0.133, 0.682, 0.115, 0.052, 2, -4)
        box(carbon, x, -0.117, 0.286, 0.148, 0.701, 0.572, 0.036, 2)
        box(aluminum, x, -0.113, 0.572, 0.152, 0.685, 0.018)
        box(hide, x, -0.113, 0.611, 0.162, 0.689, 0.104, 0.048, 3)
        console(x)
        box(inlay, x, 0.429, 0.388, 0.011, 0.004, 0.294)
        box(edge, x, 0.429, 0.126, 0.081, 0.006, 0.009)
    light((0.84, 0.09, 1.99), (0, 0, 0.78), 18, soft, 0.25, 1.9)
    light((-0.85, 0.33, 1.52), (0, 0, 0.78), 11, cool, 0.13, 1.6)
    light((0.75, 1.7, 2.6), (0, 0, 0.6), 21, cool, 2.2)
    light((-1.65, -0.7, 2.26), (0, 0, 0.55), 32, blue, 1.55)
    light((0.6, -1.8, 0.98), (0, 0, 0.5), 6, cool, 2.3)


bronze = surface("Brushed bronze", (0.27, 0.145, 0.059), 0.57, 0.35, weave=105)
amber = surface("Amber diffuser", (1, 0.51, 0.17), glow=0.96)
smoke = surface("Smoked optical glass", (0.006, 0.014, 0.025), 0.38, 0.13)
warm = (1, 0.504, 0.196)


def grille(x, z):
    # Tilt each cabinet and its slats together, toward the seating.
    box(black, x, -0.22, z, 0.79, 0.24, 1.265, 0.045, 2, 9)
    box(carbon, x, -0.331, z-0.021, 0.686, 0.055, 1.094, 0.012, 1, 9)
    for j in range(-8, 9):
        box(ebony, x, -0.361-j*0.0096, z-0.026+j*0.0606, 0.667, 0.018, 0.037, pitch=9)


def gallery():
    # Three 4.8 m acoustic bays per side. Use the real wall height so
    # the cabinets and sconces have the same proportions on all walls.
    box(black, 0, 0.06, 4.62, 4.8, 0.12, 9.24)
    for j in range(12):
        x = -2.2+j*0.4
        depth = 0.089+0.051*sin((j+0.5)*pi/12)**2
        box(linen, x, -depth/2, 5.57, 0.386, depth, 7.29, 0.012, 1)
    for i in range(8):
        box(carbon, -2.1+0.6*i, -0.077, 1.018, 0.594, 0.15, 2.036, 0.008, 1)
    # A recessed footlight, not a white line at eye level in the front row.
    for z, d, h, mat in [(0.49, 0.2, 0.76, ebony), (0.971, 0.214, 0.075, carbon),
                          (2.049, 0.19, 0.073, bronze), (9.10, 0.21, 0.28, black),
                          (8.88, 0.185, 0.031, edge)]:
        box(mat, 0, -d/2, z, 4.8, d, h)
    box(amber, 0, -0.178, 0.927, 4.8, 0.028, 0.011)
    box(bronze, 0, -0.207, 0.932, 4.8, 0.014, 0.031)
    grille(0, 5.83)
    for s in (-1, 1):
        center = s*1.6
        for j in range(-3, 4):
            depth = 0.168+0.066*cos(j*pi/6)
            box(ebony, center+0.09*j, -depth/2, 5.461, 0.059, depth, 6.732, 0.006, 1)
        # Indirect amber light behind a narrow floating bronze blade.
        box(black, center, -0.245, 4.63, 0.161, 0.126, 2.547, 0.016, 1)
        box(amber, center, -0.296, 4.63, 0.123, 0.045, 2.454)
        box(bronze, center, -0.323, 4.63, 0.081, 0.021, 2.549)
        for sign in (-1, 1):
            light((center+0.104*sign, -0.303, 4.63), (center+0.38*sign, 0, 4.63),
                  8.4, warm, 0.046, 2.47)
    light((0, -0.52, 8.79), (0, 0, 7.68), 40, blue, 4.8, 0.16)
    light((0, -0.237, 0.914), (0, -0.18, 0.48), 4.6, warm, 4.8, 0.046)
    light((0, -3.6, 4.82), (0, 0, 4.6), 61, cool, 5.4, 6.2)


def stage():
    # Matte screen wall. No second picture or fixed opening baked into the kit:
    # the movie plane, masking and AVKit region share a live transform.
    box(black, 0, 0.035, 2.75, 2.4, 0.07, 5.5)
    for i in range(6):
        box(ebony, i*0.4-1, -0.022, 2.75, 0.398, 0.045, 5.48, 0.005, 1)
    box(black, 0, -0.052, 0.11, 2.4, 0.104, 0.22)
    # Shield the strip behind the kick plate. A bare blue emitter on
    # this atlas bleeds into the narrow panel seams at oblique angles.
    box(ebony, 0, -0.105, 0.209, 2.4, 0.02, 0.022)
    light((0, -0.4, 0.23), (0, 0, 0.4), 8, blue, 2.4, 0.078)
    light((0, -2.8, 2.8), (0, 0, 2.9), 24, cool, 4.2)


def wings():
    # Two banks of fluted acoustic fins set into the returns, well outside
    # even the widest movie. Centre-facing edges are matte black, not LEDs.
    for side in (-1, 1):
        x = side * 6.16
        box(black, x, -0.098, 4.58, 1.398, 0.1, 8.39, 0.018, 1)
        box(linen, x, -0.15, 4.58, 1.32, 0.052, 8.33)
        for i in range(15):
            taper = sin(pi * (i + 0.5) / 15)
            depth = 0.049 + 0.127 * taper**2
            box(ebony, x+side*(i-7)*0.087, -0.166-depth/2, 4.58,
                0.048, depth, 8.284, 0.006, 1)
        for sign in (-1, 1):
            # A narrow bronze reveal catches the spill from the hidden strips.
            box(bronze, x+sign*0.674, -0.194, 4.58, 0.024, 0.105, 8.37, 0.003, 1)
        for z, sign, tint, energy in [(0.64, 1, warm, 16), (8.52, -1, blue, 25)]:
            box(black, x, -0.28, z-sign*0.12, 1.39, 0.264, 0.26, 0.014, 1)
            box(bronze, x, -0.40, z+sign*0.046, 1.382, 0.028, 0.118, 0.005, 1)
            light((x, -0.362, z+sign*0.02), (x, -0.208, z+sign*1.2),
                  energy, tint, 1.257, 0.041)
        light((x, -2.83, 4.9), (x, 0, 4.6), 22, cool, 2.1, 7.6)


def portal(x):
    # Double acoustic doors, inset panic bars and a hood shielding the
    # seating from the downlight. The threshold sits on the upper landing.
    box(black, x, -0.068, 1.16, 1.78, 0.136, 2.32)
    for side in (-1, 1):
        post = x+side*0.86
        box(carbon, post, -0.15, 1.15, 0.098, 0.126, 2.3, 0.009, 1)
        box(bronze, post, -0.214, 1.15, 0.027, 0.012, 2.29)
        leaf = x+side*0.401
        box(ebony, leaf, -0.146, 1.106, 0.786, 0.052, 2.198, 0.007, 1)
        box(linen, leaf, -0.173, 1.606, 0.689, 0.016, 1.042)
        box(carbon, leaf, -0.175, 0.131, 0.774, 0.024, 0.229)
        box(black, leaf, -0.19, 0.98, 0.705, 0.047, 0.114, 0.01, 1)
        box(aluminum, leaf, -0.228, 0.986, 0.642, 0.048, 0.047, 0.012)
    box(black, x, -0.189, 2.283, 1.825, 0.375, 0.126, 0.018, 1)
    box(amber, x, -0.316, 2.218, 1.486, 0.054, 0.011)
    box(bronze, x, -0.381, 2.256, 1.8, 0.01, 0.019)
    light((x, -0.329, 2.185), (x, 0, 0.6), 6, warm, 1.42, 0.048)
    light((x, -1.15, 1.59), (x, 0, 1.09), 4, soft, 1.35, 1.4)


def booth():
    # Full-size back elevation, not a stretched side-wall repeat. Local
    # zero is the top landing. Coves line up with the two adjacent bays.
    box(black, 0, 0.061, 2.38, 14.4, 0.122, 9.24)
    for i in range(24):
        x = (i-11.5)*0.6
        bottom = 2.385 if abs(x) > 5.1 else 0
        box(linen, x, -0.042, (6.96+bottom)/2, 0.584, 0.084, 6.96-bottom, 0.009, 1)
    box(ebony, 0, -0.11, 6.86, 14.4, 0.22, 0.28)
    box(edge, 0, -0.146, 6.64, 14.4, 0.079, 0.031)
    box(ebony, 0, -0.092, 0.093, 10.2, 0.12, 0.186)
    for s in (-1, 1):
        portal(s*6.02)
        grille(s*3.42, 3.84)
        for axis in (1.79, 4.83):
            x = s*axis
            for j in range(-3, 4):
                depth = 0.153+0.059*cos(j*pi/6)
                box(ebony, x+0.084*j, -depth/2, 3.392, 0.055, depth, 6.40, 0.006, 1)
            box(black, x, -0.244, 2.39, 0.147, 0.127, 1.59, 0.018, 1)
            box(bronze, x, -0.309, 2.39, 0.103, 0.038, 1.582)
            box(amber, x, -0.33, 2.39, 0.033, 0.011, 1.481)
            for sign in (-1, 1):
                light((x+0.105*sign, -0.273, 2.39), (x+sign*0.36, 0, 2.39),
                      5.8, warm, 0.048, 1.46)
    # Absorptive surround with three separate panes, a deep sill and
    # recessed glass lens. No beam or second image plane in the room.
    box(black, 0, -0.112, 3.51, 2.72, 0.12, 1.107, 0.026, 1)
    for col in (-1, 0, 1):
        x = col*0.837
        box(smoke, x, -0.183, 3.51, 0.802, 0.037, 0.743, pitch=3)
        for sign in (-1, 1):
            box(carbon, x+0.411*sign, -0.235, 3.51, 0.027, 0.14, 0.74)
    for sign in (-1, 1):
        box(carbon, 0, -0.24, 3.91 if sign > 0 else 3.11, 2.62, 0.217, 0.066, 0.011, 1)
    for radius, y, mat in [(0.171, -0.218, black), (0.125, -0.236, aluminum),
                           (0.111, -0.253, smoke), (0.054, -0.266, pilot)]:
        verts = [(radius*cos(k*pi/16), y, 3.51+radius*sin(k*pi/16)) for k in range(32)]
        mesh(mat, verts, [tuple(range(32))])
    light((0, -0.52, 6.55), (0, 0, 5.44), 121, blue, 14.4, 0.16)
    light((0, -0.48, 3.85), (0, 0, 3.4), 3, cool, 2.14, 0.066)
    light((0, -3.6, 2.87), (0, 0, 2.7), 159, cool, 13, 5.8)


def landings():
    # The moving seating modules only cover -7.2 ... +0.8. Fixed carpet
    # bridges the remaining 1.4 m to the doors; both flights meet the apron.
    box(carpet, 0, -7.9, -0.105, 14.4, 1.4, 0.21)
    box(ebony, 0, -7.89, -1.18, 14.4, 1.38, 2.05)
    light((0, -7.75, 2.17), (0, -7.87, 0), 39, cool, 12.6, 1)
    for s in (-1, 1):
        x = s*6.02
        box(aluminum, x, -8.39, 0.004, 1.717, 0.124, 0.008)
        light((x, -8.227, 1.32), (x, -8.287, 0), 9, warm, 1.6, 0.072)
        for i in range(3):
            top = -1.53-(i+1)*0.1775
            y = 1.01+i*0.42
            box(carpet, x, y, (top-2.25)/2, 1.78, 0.42, top+2.25)
            box(aluminum, x, y+0.175, top+0.002, 1.78, 0.07, 0.008)
            box(ebony, x, y+0.16, top+0.006, 1.74, 0.023, 0.003)
            box(guide, x, y+0.195, top+0.006, 1.62, 0.016, 0.003)
            box(guide, x, y+0.212, top-0.033, 1.62, 0.014, 0.015)
            light((x, y+0.263, top-0.033), (x, y+0.31, top-0.21), 0.88, soft, 1.61, 0.024)
        light((x, 0.85, -1.395), (x, 0.97, -1.71), 1.26, soft, 1.72, 0.025)
        light((x, 0.88, 0.67), (x, 1.71, -2.21), 11, cool, 1.92)


def coffer():
    box(black, 0, 0, 0.035, 2.4, 2.4, 0.07)
    for i in range(12):
        y = -1.1+i*0.2
        box(linen, 0, y, -0.034, 2.4, 0.186, 0.068, 0.014, 1)
    # Continuous concealed coves, interrupted only at the two side walls.
    box(ebony, 0, 1.084, -0.111, 2.4, 0.226, 0.222)
    box(aluminum, 0, 0.949, -0.164, 2.4, 0.046, 0.01)
    box(edge, 0, 0.935, -0.106, 2.4, 0.033, 0.012)
    for x in [-0.676, 0.676]:
        box(black, x, -0.1, -0.08, 0.26, 0.182, 0.026)
        for j in [-1, 0, 1]:
            box(pilot, x+0.056*j, -0.1, -0.097, 0.032, 0.034, 0.01, 0.004, 1)
    light((0, 0.886, -0.127), (0, 0.465, 0), 9, blue, 2.4, 0.031)
    light((0, 0, -2.2), (0, 0, 0), 19, cool, 3.5)


def step():
    # Extend the front fascia to the floor even on the deep screen mezzanine.
    box(black, 0, 0.762, -0.605, 10.26, 0.063, 0.867)
    box(carpet, 0, 0, -0.115, 10.26, 1.6, 0.23)
    box(ebony, 0, 0.792, -0.06, 10.26, 0.024, 0.079)
    box(guide, 0, 0.805, -0.071, 10.26, 0.009, 0.009)
    light((0, 0.7, 2), (0, 0, 0), 120, cool, 13, 2)


def aisles():
    # A complete pair of steps, including the light thrown across their
    # carpet. Instances stay at the same elevation when the seat gap moves.
    for s in (-1, 1):
        x = s*6.165
        box(black, x, 0.762, -0.605, 2.07, 0.063, 0.867)
        for y, top in [(-0.4, 0), (0.4, -0.17)]:
            box(carpet, x, y, top-0.092, 2.07, 0.8, 0.184)
            # Recessed strip across the top of the nose is visible looking
            # down the aisle. The vertical return is visible walking up it.
            box(aluminum, x, y+0.365, top+0.002, 2.07, 0.07, 0.008)
            box(ebony, x, y+0.35, top+0.006, 1.98, 0.023, 0.003)
            box(guide, x, y+0.385, top+0.006, 1.72, 0.016, 0.003)
            box(guide, x, y+0.4, top-0.026, 1.72, 0.014, 0.018)
            for j in (-1, 1):
                box(inlay, x+0.77*j, y-0.035, top+0.002, 0.023, 0.702, 0.004)
            # Include the pool cast by the riser of the preceding tier.
            light((x, y-0.35, top+0.138), (x, y-0.25, top), 1.26, soft, 1.72, 0.025)

        # Shield the lamp from seated eyes. Only the narrow bronze lip and
        # its small amber returns should be visible from the center seats.
        post = 5.02*s
        box(black, post, -0.388, 0.033, 0.204, 0.45, 0.066, 0.016)
        box(carbon, post, -0.388, 0.297, 0.18, 0.404, 0.516, 0.029)
        box(ebony, post, -0.388, 0.565, 0.201, 0.435, 0.068, 0.02)
        box(bronze, post, -0.388, 0.529, 0.2, 0.428, 0.01, 0.004, 1)
        box(black, 5.111*s, -0.388, 0.378, 0.02, 0.344, 0.19, 0.009, 1)
        box(amber, 5.122*s, -0.388, 0.415, 0.012, 0.285, 0.051)
        for i in range(3):
            box(bronze, 5.128*s, -0.388, 0.385+0.03*i, 0.047, 0.32, 0.009, roll=-s*24)
        for end in (-1, 1):
            box(amber, post, -0.388+0.202*end, 0.46, 0.092, 0.007, 0.022)
        light((s*5.16, -0.388, 0.4), (s*5.65, -0.388, 0), 3.7, warm, 0.28, 0.056)
        light((x, 0, 2.1), (x, 0, -0.085), 8.0, cool, 2.1, 1.6)


def contact_shadows(open_middle):
    # Bake seat contact shadows into the carpet, not onto the model's UVs.
    for x in (-5.02, 5.02):
        box(black, x, -0.388, 0.29, 0.2, 0.43, 0.58)
    for i in range(-4, 5):
        if i == 0 and open_middle:
            continue
        box(black, 1.07*i, -0.04, 0.23, 0.994, 0.74, 0.455)
        light((1.07*i+0.43, 0.459, 0.114), (1.07*i+0.43, 0.5, 0), 0.055, blue, 0.081, 0.024)


def apron():
    # Honed graphite slabs. Keep the joints and bronze dividers flush:
    # the complete floor is also one continuous optical surface in RealityKit.
    stone = surface("Graphite aggregate", (0.023, 0.026, 0.033), roughness=0.64, weave=42)
    joint = surface("Recessed seal", (0.005, 0.006, 0.009), roughness=0.86)
    brass = surface("Inlaid bronze", (0.186, 0.106, 0.052), 0.29, 0.45, weave=78)
    # The two returns line up with the inside edges of the stair flights.
    cuts = sorted({0.4, 5.8, 5.173, 5.197} | {1.2*i+d for i in range(1, 5) for d in (-0.006, 0.006)})
    edges = sorted({-7.2, 7.2, -5.14, -5.12, 5.12, 5.14} |
                   {1.2*i+d for i in range(-5, 6) for d in (-0.006, 0.006)})
    for a, b in zip(edges, edges[1:]):
        for c, d in zip(cuts, cuts[1:]):
            if (5.12 <= abs((a+b)/2) <= 5.14 and d <= 5.197) or (c == 5.173 and abs(a+b) < 10.26):
                mat = brass
            elif min(b-a, d-c) < 0.02:
                mat = joint
            else:
                mat = stone
            mesh(mat, [(a,c,0), (b,c,0), (b,d,0), (a,d,0)], [(0,1,2,3)])
    mesh(black, [(-7.2,-8.6,0), (7.2,-8.6,0), (7.2,0.4,0), (-7.2,0.4,0)], [(0,1,2,3)])
    light((0, 2.76, 4.18), (0, 3.32, 0), 188, cool, 11.8, 2.58)
    light((0, 5.48, 0.235), (0, 5.21, 0), 18, blue, 10.5, 0.082)
    for side in [-1, 1]:
        x = side*6.02
        light((x, 5.27, 0.61), (x, 4.95, 0), 7.8, warm, 1.28, 0.06)
        light((side*6.88, 3.44, 0.92), (x, 3.39, 0), 4.7, warm, 0.054, 1.04)
        light((x, 2.09, 0.146), (x, 2.18, 0), 0.81, soft, 1.61, 0.022)


def apron_shadows():
    # Occluders only. The real structures are in the adjacent modules.
    box(black, 0, 0.1, 0.44, 10.26, 1.4, 0.88)
    box(black, 0, 5.78, 2.3, 14.4, 0.16, 4.6)
    for side in [-1, 1]:
        box(black, side*7.2, 3.1, 2.3, 0.22, 5.4, 4.6)
        for i in range(3):
            h = 0.1775*(3-i)
            box(black, side*6.02, 1.01+i*0.42, h/2, 1.78, 0.42, h)


def bake(name, make, resolution):
    bpy.ops.object.select_all(action='SELECT')
    bpy.ops.object.delete(use_global=False)
    make()
    scene = bpy.context.scene
    models = [o for o in scene.objects if o.type == "MESH"]
    for obj in models:
        obj.select_set(True)
    bpy.context.view_layer.objects.active = models[0]
    bpy.ops.object.convert(target='MESH')
    bpy.ops.object.join()
    obj = bpy.context.object
    obj.name = name
    height = resolution
    if name == "Graphite":
        # A single uninterrupted chart, with square texels in the visible
        # 14.4 x 5.4 m. Reserve only the bottom quarter for under the risers.
        height //= 2
        gutter = 0
        uv = obj.data.uv_layers.new()
        for loop in obj.data.loops:
            x, y, _ = obj.data.vertices[loop.vertex_index].co
            uv.data[loop.index].uv = (0.5+x/14.4, 0.25+(y-0.4)/(7.2 if y >= 0.4 else 36))
        apron_shadows()
    else:
        bpy.ops.object.mode_set(mode='EDIT')
        bpy.ops.mesh.select_all(action='SELECT')
        # The bevels between the tall black panels are seen almost edge-on.
        # Leave room for their mip chain next to the much brighter floor wash.
        gutter = 18 if name == "Stage" else 3.5
        bpy.ops.uv.smart_project(angle_limit=radians(63), island_margin=gutter/resolution,
                                 margin_method='FRACTION', rotate_method='AXIS_ALIGNED')
        bpy.ops.object.mode_set(mode='OBJECT')
    img = bpy.data.images.new(name, resolution, height, alpha=False, float_buffer=False)
    for mat in set(obj.data.materials):
        nodes = mat.node_tree.nodes
        nodes.active = nodes.new("ShaderNodeTexImage")
        nodes.active.image = img

    if name in ("Tread", "Loge"):
        contact_shadows(name == "Loge")
    geo = obj.data
    geo.calc_loop_triangles()
    corners = np.array([t.loops[:] for t in geo.loop_triangles], dtype=np.int32).reshape(-1)
    vertex = np.array([v.co[:] for v in geo.vertices], dtype=np.float32)
    index = np.array([loop.vertex_index for loop in geo.loops], dtype=np.int32)[corners]
    st = np.array([uv.uv[:] for uv in geo.uv_layers.active.data], dtype=np.float32)[corners]
    if np.min(st) < -0.001 or np.max(st) > 1.001:
        raise ValueError("Lightmap overflow")
    np.savez(args.output/(name+".npz"), vertex=vertex, index=index, st=st)
    print("BAKING", name, len(index)//3, resolution, flush=True)
    bpy.ops.object.bake(type="COMBINED", pass_filter={'EMIT', 'DIRECT', 'INDIRECT', 'DIFFUSE', 'GLOSSY'},
                        margin=round(gutter), margin_type='EXTEND')
    img.filepath_raw = str(args.output/(name+".png"))
    img.file_format = 'PNG'
    img.save()
    print("COMPLETE", name, flush=True)


scene = bpy.context.scene
scene.render.engine = 'CYCLES'
scene.world.use_nodes = True
scene.world.node_tree.nodes['Background'].inputs["Color"].default_value = (0.035, 0.042, 0.068, 1)
scene.world.node_tree.nodes['Background'].inputs["Strength"].default_value = 0.7
scene.cycles.samples = args.samples
scene.cycles.use_denoising = True
scene.cycles.max_bounces = 3
scene.cycles.sample_clamp_indirect = 2
scene.cycles.seed = 464
if args.metal:
    preferences = bpy.context.preferences.addons["cycles"].preferences
    preferences.compute_device_type = 'METAL'
    preferences.refresh_devices()
    if not any(device.type == 'METAL' for device in preferences.devices):
        raise RuntimeError("Missing Metal device")
    for device in preferences.devices:
        device.use = device.type == 'METAL'
    scene.cycles.device = 'GPU'

for spec in [('Chaise', chair, 2048), ('Bay', gallery, 2048), ('Stage', stage, 1024),
             ('Wings', wings, 1536),
             ('Booth', booth, 3072), ('Landings', landings, 1536),
             ('Ceiling', coffer, 1024), ('Tread', step, 1536), ('Loge', step, 1536),
             ('Aisles', aisles, 1536), ('Graphite', apron, 2048)]:
    if not args.parts or spec[0] in args.parts:
        bake(*spec)

"""Render the shipped USDZ, not the source kit. No video or headset needed."""
import argparse
import json
import sys
from pathlib import Path
from math import atan2, radians, tan

import bpy
from bpy_extras.object_utils import world_to_camera_view
from mathutils import Vector

parser = argparse.ArgumentParser()
parser.add_argument("asset", type=Path)
parser.add_argument("out", type=Path)
parser.add_argument("--width", type=int, default=1536)
mode = parser.add_mutually_exclusive_group()
mode.add_argument("--lights", type=Path, help="Directory of sRGB tints sampled from the room materials")
mode.add_argument("--catalog", action="store_true", help="Render the bundled room card from the stage")
mode.add_argument("--seat-views", action="store_true", help="Render four empty seat views and a lens calibration file")
parser.add_argument("--empty-room", action="store_true", help="Show --lights without a picture, as in the browser")
args = parser.parse_args(sys.argv[sys.argv.index("--")+1:])
if args.empty_room and not args.lights:
    parser.error("--empty-room requires --lights")
bpy.ops.object.select_all(action='SELECT')
bpy.ops.object.delete()
bpy.ops.wm.usd_import(filepath=str(args.asset), import_textures_mode="IMPORT_PACK")
scene = bpy.context.scene
models = [o for o in scene.objects if o.type == 'MESH']
assert len(models) == 25 and {"Wings", "Aisles", "VaultFront", "VaultBack"} <= {o.name for o in models}
for o in models:
    print(o.name, tuple(o.location), len(o.data.vertices))
for mat in {o.data.materials[0] for o in models}:
    nodes = mat.node_tree.nodes
    tex = next((n for n in nodes if n.type == 'TEX_IMAGE'), None)
    assert tex and tex.image and tex.image.packed_file and tex.image.size[0] >= 1024, mat.name
    output = next(n for n in nodes if n.type == 'OUTPUT_MATERIAL')
    shader = nodes.new('ShaderNodeEmission')
    mat.node_tree.links.new(tex.outputs[0], shader.inputs["Color"])
    mat.node_tree.links.new(shader.outputs[0], output.inputs['Surface'])

scene.render.engine = 'CYCLES'
scene.cycles.samples = 16
scene.cycles.max_bounces = 2
scene.cycles.use_denoising = False
scene.render.resolution_x = args.width
scene.render.resolution_y = args.width*9//16
scene.render.resolution_percentage = 100
scene.view_settings.view_transform = 'Standard'
scene.world.use_nodes=True
scene.world.node_tree.nodes["Background"].inputs[0].default_value=(0.001,0.001,0.001,1)
args.out.mkdir(exist_ok=True, parents=True)
bpy.ops.object.camera_add(location=(0,0,0))
camera=bpy.context.object
scene.camera=camera

def take(id, xyz, target, angle):
    camera.location = xyz
    camera.rotation_euler = (Vector(target)-Vector(xyz)).to_track_quat('-Z','Y').to_euler()
    camera.data.angle = radians(angle)
    scene.render.filepath = str(args.out/(id+scene.render.file_extension))
    bpy.ops.render.render(write_still=True)

# A neutral card is only a size reference in these offline views. It is
# never written to the exported room or used as an in-app movie surface.
bpy.ops.mesh.primitive_cube_add(size=1,location=(0,5.2,2.8))
screen=bpy.context.object
mat=bpy.data.materials.new('Picture bounds')
mat.use_nodes=True
shader=mat.node_tree.nodes.new('ShaderNodeEmission')
shader.inputs[0].default_value=(0.34,0.36,0.405,1)
mat.node_tree.links.new(shader.outputs[0],mat.node_tree.nodes['Material Output'].inputs[0])
screen.data.materials.append(mat)

def position(row, ratio):
    screen.scale=(min(10.6,7.2*ratio),0.015,min(7.2,10.6/ratio))
    for i in range(5):
        tier = row if i==2 else (2 if i==row else i)
        for prefix in ('Row','Tread'):
            bpy.data.objects[prefix+str(i)].location=(0,-1.36+0.34*tier,1.6*tier)

def linear(value):
    return value / 12.92 if value < 0.04045 else ((value + 0.055) / 1.055) ** 2.4


position(2, 1.90)
gallery = ((-4.3,-7.25,2.45), (1.5,2.9,1.25), 88)
reverse = ((0.76,3.3,0.8),(0,-4,0.82),96)
aisle = ((5.84,-6.6,1.42),(5.43,-2.4,-0.88),74)
fixture = ((5.77,-2.93,0.16),(5.14,-1.99,-0.68),62)
if args.seat_views:
    if args.width % 16:
        parser.error("--seat-views needs a multiple of 16 for a 16:9 sensor")
    # The four cards compare distances. Keep the same lens and bisect the
    # opening vertically from each eye. No movie or screen in the JPEG.
    scene.render.image_settings.file_format = 'JPEG'
    scene.render.image_settings.quality = 94
    screen.hide_render = True
    samples = []
    for row in (0, 1, 2, 4):
        eye = (0, -1.6 * row, 0.34 * row)
        distance = 5.2 - eye[1]
        pitch = (atan2(6.4 - eye[2], distance) + atan2(-0.8 - eye[2], distance)) / 2
        position(row, 1)
        take(f"AsterSeat{row}", eye, (0, 5.2, eye[2] + distance * tan(pitch)), 110)
        # Independent reference via Blender's actual camera matrix. Keep it
        # beside the review outputs, not in the application bundle.
        for ratio in (0, 0.5625, 1, 4/3, 1.43, 16/9, 1.9, 2.39, 3.55):
            half_width = min(5.3, 3.6 * ratio) if ratio else 5.3
            half_height = min(3.6, 5.3 / ratio) if ratio else 3.6
            corners = []
            for x, y in ((-1, 1), (1, 1), (1, -1), (-1, -1)):
                point = Vector((x * half_width, 5.2, 2.8 + y * half_height))
                u, v, z = world_to_camera_view(scene, camera, point)
                assert z > 0 and 0 < u < 1 and 0 < v < 1
                corners.append([u, 1 - v])
            samples.append(dict(row=row, ratio=ratio, corners=corners))
    (args.out / "seat-projection.json").write_text(json.dumps(samples, indent=2) + "\n")
elif args.catalog:
    bpy.data.objects.remove(screen, do_unlink=True)
    scene.render.image_settings.file_format = 'JPEG'
    scene.render.image_settings.quality = 94
    take("AsterCinemaSeats", *reverse)
elif args.lights:
    if args.empty_room:
        bpy.data.objects.remove(screen, do_unlink=True)
    # Keep a separate input per part even when two parts share a texture.
    filters = {}
    for obj in models:
        material = obj.data.materials[0].copy()
        obj.data.materials[0] = material
        tree = material.node_tree
        image = next(n for n in tree.nodes if n.type == 'TEX_IMAGE')
        emission = next(n for n in tree.nodes if n.type == 'EMISSION')
        tint = tree.nodes.new('ShaderNodeVectorMath')
        tint.operation = 'MULTIPLY'
        tree.links.new(image.outputs[0], tint.inputs[0])
        tree.links.new(tint.outputs[0], emission.inputs['Color'])
        filters[obj.name] = tint.inputs[1]
    scene.cycles.use_denoising = True
    for sample in ("house", "mid", "dark"):
        colors = json.loads((args.lights / (sample + ".json")).read_text())
        assert colors.keys() == filters.keys()
        for part, rgb in colors.items():
            filters[part].default_value = tuple(map(linear, rgb))
        take(sample, *gallery)
        if args.empty_room:
            take(sample+"-wall", (0, -3.2, 0.68), (0, 5.2, 2.58), 101)
            take(sample+"-seats", *reverse)
            take(sample+"-aisle", *aisle)
            take(sample+"-apron", (4.54, 0.18, 0.32), (5.24, 3.76, -1.76), 87)
else:
    take("gallery", *gallery)
    take("reverse", *reverse)
    take("booth", (0, -2.7, 1.75), (0, -8.6, 2.59), 106)
    take("entry", (5.66, -4.86, 1.16), (6.02, -8.6, 1.08), 72)
    take("stairs", (4.22, 3.22, 0.18), (6.02, -0.24, -1.42), 81)
    take("aisle", *aisle)
    take("fixture", *fixture)
    take("detail",(-1.76,-3.56,1.22),(-.45,-4.86,.37),78)
    for label, tier, ratio in (("front",0,1.43),("close",1,16/9),("balanced",2,1.90),
                               ("rear",4,2.39),("square",2,1),("portrait",2,9/16)):
        position(tier,ratio)
        take(label,(0,-1.6*tier,0.34*tier),(0,5.2,2.0),115 if tier==0 else 98)

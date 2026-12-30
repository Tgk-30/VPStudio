"""Void: the picture and nothing else.

Pure black all around. The only other surface is a very dark floor that
catches the picture's glow beneath it and fades to black within a few metres,
so its edge never shows. A black sphere closes the space even when the
immersive view is not fully immersive.

blender -b -P void.py -- <out_dir> [bake_samples] [bake_size]
VPENV_LOOK=1 renders quick look checks instead of baking.
"""
import math
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import bpy  # noqa: E402
import numpy as np  # noqa: E402
import vpenv as v  # noqa: E402
import vpsky as s  # noqa: E402

args = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
OUT = os.path.abspath(args[0] if args else "out")
SAMPLES = int(args[1]) if len(args) > 1 else 512
SIZE = int(args[2]) if len(args) > 2 else 2048
os.makedirs(OUT, exist_ok=True)
EXPOSURE = 0.0

scene = v.reset()
v.world_color((0.0, 0.0, 0.0), 0.0)

SCREEN_W, SCREEN_H, SCREEN_Z, SCREEN_Y = 3.4, 3.4 * 9 / 16, 1.5, 4.0
FLOOR_R = 9.0

# The floor: near-black satin, darkening with distance from the picture so it
# melts into the void. Fine grain breaks up 8-bit banding in the dark gradient.
floor_mat, nodes, links, bsdf = v._mat("VoidFloor")
bsdf.inputs["Roughness"].default_value = 0.6
pos = v._world_pos(nodes)
centre = nodes.new("ShaderNodeVectorMath"); centre.operation = "DISTANCE"
centre.inputs[1].default_value = (0, SCREEN_Y - 0.5, 0)
links.new(pos, centre.inputs[0])
fade = nodes.new("ShaderNodeMapRange")
fade.inputs[1].default_value = 2.0; fade.inputs[2].default_value = FLOOR_R - 1.0
fade.inputs[3].default_value = 1.0; fade.inputs[4].default_value = 0.0
fade.interpolation_type = "SMOOTHSTEP"
links.new(centre.outputs["Value"], fade.inputs[0])
grain = nodes.new("ShaderNodeTexNoise"); grain.inputs["Scale"].default_value = 140; grain.inputs["Detail"].default_value = 4
links.new(pos, grain.inputs["Vector"])
tone = nodes.new("ShaderNodeMapRange"); tone.inputs[3].default_value = 0.028; tone.inputs[4].default_value = 0.045
links.new(grain.outputs["Fac"], tone.inputs[0])
mul = nodes.new("ShaderNodeMath"); mul.operation = "MULTIPLY"
links.new(tone.outputs[0], mul.inputs[0]); links.new(fade.outputs[0], mul.inputs[1])
links.new(mul.outputs[0], bsdf.inputs["Base Color"])

floor = v.cylinder("Floor", FLOOR_R, 0.02, (0, 1.0, -0.01), floor_mat, vertices=96)

bezel = v.mat_plain("Bezel", (0.006, 0.006, 0.006), roughness=0.35)
frame = v.box("Bezel", (SCREEN_W + 0.04, 0.04, SCREEN_H + 0.04), (0, SCREEN_Y + 0.025, SCREEN_Z), bezel, bevel=0.008)
screen_black = v.mat_plain("ScreenBlack", (0.0, 0.0, 0.0), roughness=0.2)
screen = v.plane("Screen", SCREEN_W, SCREEN_H, (0, SCREEN_Y, SCREEN_Z), (0, 0, 0), screen_black)

# The picture's light, falling on the floor below and in front of it.
v.area_light("PictureGlow", SCREEN_W, (0, SCREEN_Y - 0.05, SCREEN_Z), (math.radians(-90), 0, 0), 40, (0.82, 0.87, 1.0), size_y=SCREEN_H)

if os.environ.get("VPENV_LOOK"):
    scene.view_settings.view_transform = "AgX"
    scene.view_settings.look = "AgX - Medium High Contrast"
    scene.view_settings.exposure = float(os.environ.get("VPENV_EXPOSURE", str(EXPOSURE)))
    v.preview(os.path.join(OUT, "look_front.png"), samples=128, size=(1280, 720))
    v.preview(os.path.join(OUT, "look_down.png"), target=(0, 2.5, 0.0), samples=128, size=(1280, 720))
    sys.exit(0)

# ---------------------------------------------------------------- bake
groups = {"Floor": ([floor], SIZE), "Frame": ([frame], 512)}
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

# Black all around: a tiny black image on an inward sphere.
black = os.path.join(OUT, "VoidBlack.jpg")
s.save_display_image(np.full((32, 64, 3), -1.0, dtype=np.float32), black, quality=90)  # below 0: no dither
sphere = s.sky_sphere("Surround", 60.0, black, segments=(32, 16))
print(f"surround faces inward: {s.check_inward(sphere):.3f}")

v.export_usdz(os.path.join(OUT, "Void.usdz"))
# The picker preview shows the picture lit (the exported screen stays plain;
# the app puts the video on it).
glow = v.mat_emit("PreviewPicture", (0.3, 0.36, 0.46), 1.0)
screen.data.materials.clear(); screen.data.materials.append(glow)
v.preview(os.path.join(OUT, "VoidPreview.png"))
bpy.ops.wm.save_as_mainfile(filepath=os.path.join(OUT, "Void.blend"))
print("DONE", OUT)

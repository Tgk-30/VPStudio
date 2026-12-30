"""Skyline Loft: a modern apartment high above a city at night.

blender -b -P skyline_loft.py -- <out_dir> [bake_samples] [bake_size]
VPENV_LOOK=1 renders three quick look checks instead of baking.
"""
import math
import os
import random
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import bpy  # noqa: E402
import numpy as np
import vpenv as v
import vplodge as lodge
import vpoutlook
import vpsky

args = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
OUT = os.path.abspath(args[0] if args else "out")
SAMPLES = int(args[1]) if len(args) > 1 else 48
SIZE = min(4096, int(args[2])) if len(args) > 2 else 4096
os.makedirs(OUT, exist_ok=True)
EXPOSURE = -1.11  # night: the city, cove light and the picture carry the room
rng = random.Random(11)

scene = v.reset()
scene.cycles.max_bounces = 4
v.world_color((0.006, 0.008, 0.02), 1.0)

# Room bounds (metres). Viewer seat at the origin, looking +Y. Glass on the left (-X).
X0, X1, Y0, Y1, H = -3.6, 3.2, -2.4, 4.2, 3.1
T = 0.15

# ---------------------------------------------------------------- materials
floor_wood = lodge.timber("Ash", (.297, .204, .142), "Y", "X", .207)
walnut = lodge.timber("Walnut", (.22, .102, .051), "Z", "X", .383)
oak = lodge.timber("Oak", (.43, .26, .14), "XY", width=.3)
plaster = v.mat_plain("Plaster", (.396, .352, .295), roughness=.9, noise=.66, noise_scale=18)
ceiling_mat = v.mat_plain("Ceiling", (0.41, 0.38, 0.34), roughness=0.92, noise=0.04, noise_scale=4.0)
steel = v.mat_plain("BlackSteel", (0.02, 0.02, 0.022), roughness=0.35, metallic=0.9)
leather = v.mat_plain("Leather", (0.2, 0.1, 0.055), roughness=0.42, noise=0.12, noise_scale=30)
wool = v.mat_fabric("WoolRug", (0.3, 0.29, 0.27), weave=120)
cushion = v.mat_fabric("Cushion", (0.52, 0.47, 0.38), weave=180)
throw = v.mat_fabric("Throw", (0.16, 0.22, 0.3), weave=260)
marble = v.mat_plain("BlackMarble", (0.03, 0.03, 0.032), roughness=0.18, noise=0.25, noise_scale=6)
brass = v.mat_plain("Brass", (0.62, 0.47, 0.22), roughness=0.3, metallic=1.0)
shade = v.mat_plain("LampShade", (0.93, 0.88, 0.78), roughness=0.9)
ceramic = v.mat_plain("Ceramic", (0.82, 0.8, 0.76), roughness=0.45)
leaf = v.mat_plain("Leaf", (0.03, 0.1, 0.035), roughness=0.6, noise=0.3, noise_scale=14)
stem = v.mat_plain("Stem", (0.05, 0.07, 0.03), roughness=0.8)
bezel = v.mat_plain("Bezel", (0.012, 0.012, 0.012), roughness=0.3)
cove = v.mat_emit("CoveLight", (1, .572, .263), .45)
canvas = v.mat_plain("Canvas", (0.55, 0.32, 0.2), roughness=0.85, noise=0.5, noise_scale=1.5)

shell, props = [], []

# ---------------------------------------------------------------- shell
shell.append(v.box("Floor", (X1 - X0, Y1 - Y0, 0.1), ((X0 + X1) / 2, (Y0 + Y1) / 2, -0.05), floor_wood))
shell.append(v.box("Ceiling", (X1 - X0, Y1 - Y0, 0.1), ((X0 + X1) / 2, (Y0 + Y1) / 2, H + 0.05), ceiling_mat))
shell.append(v.box("WallFront", (X1+2.30, T, H), ((X1-2.30)/2, Y1+T/2, H/2), plaster))
shell.append(v.box("CornerSill", (1.30, .19, .08), (-2.95, Y1, .04), steel))
for x in (-3.56, -2.315):
    shell.append(v.box("Rebate", (.058, .19, 2.9), (x, Y1-.012, 1.45), steel, bevel=.004))
shell.append(v.box("WallBack", (X1 - X0, T, H), ((X0 + X1) / 2, Y0 - T / 2, H / 2), plaster))
shell.append(v.box("WallRight", (T, Y1 - Y0, H), (X1 + T / 2, (Y0 + Y1) / 2, H / 2), plaster))
# Walnut feature wall behind the picture, with a warm cove above it.
shell.append(v.box("FeatureWall", (4.6, 0.05, H - 0.25), (0, Y1 - 0.025, (H - 0.25) / 2), walnut))
shell.append(v.box("CoveSoffit", (X1 - X0, 0.3, 0.2), ((X0 + X1) / 2, Y1 - 0.15, H - 0.1), ceiling_mat))
shell.append(v.box("CoveStrip", (X1 - X0 - 0.2, 0.02, 0.02), ((X0 + X1) / 2, Y1 - 0.31, H - 0.21), cove))
# Glass wall: low sill, steel mullions floor to ceiling.
GY0, GY1, SILL, HEAD = -1.9, 3.95, 0.08, H - 0.12
shell.append(v.box("GlassSill", (T, Y1 - Y0, SILL), (X0 - T / 2, (Y0 + Y1) / 2, SILL / 2), steel))
shell.append(v.box("GlassHead", (T, Y1 - Y0, H - HEAD), (X0 - T / 2, (Y0 + Y1) / 2, (H + HEAD) / 2), steel))
shell.append(v.box("GlassEndA", (T, GY0 - Y0, HEAD - SILL), (X0 - T / 2, (Y0 + GY0) / 2, (SILL + HEAD) / 2), plaster))
shell.append(v.box("GlassEndB", (T, Y1 - GY1, HEAD - SILL), (X0 - T / 2, (GY1 + Y1) / 2, (SILL + HEAD) / 2), plaster))
for i in range(6):
    y = GY0 + i * (GY1 - GY0) / 5
    shell.append(v.box(f"Mullion{i}", (0.06, 0.05, HEAD - SILL), (X0 - 0.03, y, (SILL + HEAD) / 2), steel))
for name, size, loc in [("BaseBack", (X1 - X0, 0.02, 0.08), ((X0 + X1) / 2, Y0 + 0.01, 0.04)),
                        ("BaseRight", (0.02, Y1 - Y0, 0.08), (X1 - 0.01, (Y0 + Y1) / 2, 0.04))]:
    shell.append(v.box(name, size, loc, steel))

# ---------------------------------------------------------------- picture wall
SCREEN_W, SCREEN_H, SCREEN_Z = 3.5, 3.5 * 9 / 16, 1.55
props.append(v.box("Bezel", (SCREEN_W + 0.05, 0.04, SCREEN_H + 0.05), (0, Y1 - 0.08, SCREEN_Z), bezel))
screen_black = v.mat_plain("ScreenBlack", (0.0, 0.0, 0.0), roughness=0.2)
screen = v.plane("Screen", SCREEN_W, SCREEN_H, (0, Y1 - 0.105, SCREEN_Z), (0, 0, 0), screen_black)
# Full-height bookmatched panels, with a deep, fluted return. Leave the
# lower bay open instead of boxing the playback bar into a console top.
for side in (-1, 1):
    for i in range(6):
        obj = v.box("Fin", (.022, .051, 2.81), (side*(2.022+i*.048), Y1-.071, 1.405), oak, .003)
        obj.modifiers[0].segments = 1
        shell.append(obj)
    props.append(v.box("Tower", (.204, .278, .98), (side*2.167, Y1-.311, .515), walnut, .016))
    props.append(v.box("Grille", (.191, .024, .952), (side*2.167, Y1-.451, .524), bezel, .009))
    props.append(v.box("Foot", (.236, .308, .035), (side*2.167, Y1-.311, .018), steel, .005))
# A built-in at the end of the gallery, with light caught in its reveals.
cases = v.bookshelf("BuiltIn", (2.744, 3.99, 0), .86, 2.8, walnut, rng, shelves=7)
props += cases
for i in range(7):
    props.append(v.box("Valance", (.795, .046, .039), (2.744, 3.835, .4*(i+1)-.017), oak, .005))
    v.area_light("CaseLight", .72, (2.744, 3.77, .4*(i+1)-.049), (0, 0, 0),
                 .81, (1, .53, .243), size_y=.069)

# ---------------------------------------------------------------- seating
props += v.sofa("Sofa", (0, -0.5, 0), 2.7, leather, steel, seat_h=0.42)
props.append(v.box("Pillow0", (0.44, 0.14, 0.4), (-1.0, -0.72, 0.7), cushion, bevel=0.06,
                   rotation=(math.radians(-12), 0, math.radians(8))))
props.append(v.box("Pillow1", (0.44, 0.14, 0.4), (1.0, -0.72, 0.7), cushion, bevel=0.06,
                   rotation=(math.radians(-12), 0, math.radians(-9))))
props.append(v.box("Throw", (0.55, 0.75, 0.035), (-1.05, -0.32, 0.46), throw, bevel=0.012))
props.append(v.box("Rug", (3.7, 3.1, .015), (0, .96, .008), wool, .006))
for i in range(6):
    props.append(v.box("Selvedge", (3.68, .009+.002*i, .002), (0, 2.49-i*.028, .016), throw))
props.append(v.box("CoffeeTop", (1.3, 0.7, 0.04), (0, 0.9, 0.38), marble, bevel=0.008))
props.append(v.box("CoffeeBase", (1.0, 0.45, 0.34), (0, 0.9, 0.18), steel, bevel=0.01))
props.append(v.box("BookStack", (0.26, 0.2, 0.08), (0.3, 0.85, 0.44), v.mat_plain("Covers", (0.7, 0.66, 0.58), 0.7)))
props.append(v.cylinder("Bowl", 0.12, 0.06, (-0.3, 0.95, 0.43), brass))
# Arc floor lamp reaching over the sofa from the window side.
props.append(v.box("ArcBase", (0.32, 0.32, 0.06), (-2.2, -0.6, 0.03), marble, bevel=0.01))
props.append(v.cylinder("ArcPole", 0.015, 1.9, (-2.2, -0.6, 1.0), brass))
props.append(v.cylinder("ArcReach", 0.013, 1.2, (-1.65, -0.6, 1.95), brass, rotation=(0, math.radians(90), 0)))
props.append(v.sphere("ArcShade", 0.2, (-1.1, -0.6, 1.85), shade, scale=(1, 1, 0.55)))
v.point_light("ArcBulb", (-1.1, -0.6, 1.78), 28, v.kelvin(2700), radius=0.07)
props.append(v.box("SideTable", (0.42, 0.42, 0.5), (1.75, -0.5, 0.25), oak, bevel=0.01))
props += v.table_lamp("SideLamp", (1.75, -0.5, 0.5), brass, shade, v.kelvin(2700), energy=12)

# ---------------------------------------------------------------- right wall and corners
props += v.bookshelf("Shelf", (X1 - 0.2, 1.6, 0), 1.6, 2.3, walnut, rng)
for o in [o for o in props if o.name.startswith("Shelf")]:
    dx, dy = o.location.x - (X1 - 0.2), o.location.y - 1.6
    o.location = (X1 - 0.2 + dy, 1.6 - dx, o.location.z)
    o.rotation_euler.z += math.radians(-90)
props.append(v.box("ArtFrame", (0.04, 1.3, 0.9), (X1 - 0.02, -1.0, 1.55), steel))
props.append(v.box("Art", (0.01, 1.22, 0.82), (X1 - 0.045, -1.0, 1.55), canvas))
props += v.plant("PlantSmall", (X0 + 0.45, -1.6, 0), ceramic, leaf, rng, height=0.9, mat_stem=stem)

# ---------------------------------------------------------------- the city outside
# Atmospheric layers of towers. Paint at the final angular resolution:
# repacking the distant facades with smart UVs used to smear every window.
def skyline():
    w, h = 4096, 1664
    gen = np.random.default_rng(1811)
    altitude = np.arange(h)[:, None]-737
    haze = np.exp(-np.abs(altitude)/226)
    sky = np.empty((h, w, 3), np.float32)
    sky[:] = [8, 15, 33] + haze[:, :, None]*[89, 52, 36]
    clouds = vpsky.upsample(gen.random((42, 15)), w, h)
    sky += clouds[:, :, None]*[11, 9, 13]
    for layer, pitch in enumerate((3, 5, 8, 12, 18)):
        x = -48
        while x < w:
            cols = int(gen.integers(5, 18))
            width = cols*pitch
            top = int(737+gen.normal(36, 84+layer*28)-layer**3*4)
            if layer == 3 and 2660 < x < 2900:
                top = 1091
            top = max(74, min(h-120, top))
            left, right = max(x, 0), min(w, x+width)
            tint = np.array([11, 18, 29])+(4-layer)*np.array([9, 6, 7])
            sky[:top, left:right] = tint
            sky[:top, left:left+(right-left)//3] *= .7
            roof = (left+right)//2
            sky[top:top+pitch, max(left, roof-width//5):min(right, roof+width//5)] = tint*.82
            if top > 887:
                sky[top:top+4*pitch, roof:roof+2] = tint
                sky[top+4*pitch:top+4*pitch+3, roof:roof+3] = [134, 47, 29]
            step = int(pitch*gen.uniform(1.15, 1.87))
            rows = top//step
            if rows:
                lit = gen.random((rows, cols)) < gen.uniform(.13, .62)
                colour = np.array(gen.choice([[158, 121, 71], [83, 118, 151], [144, 147, 144]]))
                colours = colour*gen.uniform(.32, 1.02, (rows, cols, 1))
                colours *= gen.uniform(.55, 1, (rows, 1, 1))
                for xx in range(cols):
                    start = x+xx*pitch+1
                    end = min(w, start+int(pitch*.65))
                    if start < 0 or start >= w:
                        continue
                    on = np.where(lit[:, xx])[0]
                    for k in range(1, int(step*.61)):
                        sky[on*step+k, start:end] = colours[on, xx, None]
            x += width+int(gen.uniform(.01, .28+layer*.21)*width)
    path = os.path.join(OUT, "City.jpg")
    vpsky.save_display_image(np.clip(sky/255, 0, .58), path, quality=96)
    vpoutlook.wrap(path)


skyline()
# ---------------------------------------------------------------- lights
v.area_light("WallReturn", 4.22, (.21, 2.795, 1.581), (math.pi/2, 0, 0), 19, (1, .67, .473), size_y=1.69)
v.area_light("CityGlow", 5.5, (X0 - 0.5, 1.0, 1.6), (0, math.radians(-90), 0), 62, (.35, .51, 1), size_y=2.8)
v.area_light("CoveWash", 6.4, ((X0 + X1) / 2, Y1 - 0.35, H - 0.25), (math.radians(-60), 0, 0), 34, (1, .543, .29), size_y=0.2)
v.area_light("PictureGlow", 2.8, (0, Y1 - 0.5, SCREEN_Z), (math.radians(-90), 0, 0), 16, (0.75, 0.82, 1.0), size_y=1.5)
v.area_light("ShelfWash", 1.6, (X1 - 0.5, 1.6, H - 0.2), (0, 0, 0), 11, (1, .61, .34), size_y=1.8)

# ---------------------------------------------------------------- look check (no bake)
if os.environ.get("VPENV_LOOK"):
    scene.view_settings.view_transform = "AgX"
    scene.view_settings.look = "AgX - Medium High Contrast"
    scene.view_settings.exposure = float(os.environ.get("VPENV_EXPOSURE", str(EXPOSURE)))
    v.preview(os.path.join(OUT, "look_front.png"), samples=128, size=(1280, 720))
    v.preview(os.path.join(OUT, "look_left.png"), target=(-3.0, 1.6, 1.25), samples=128, size=(1280, 720))
    v.preview(os.path.join(OUT, "look_right.png"), target=(3.0, 0.6, 1.1), samples=128, size=(1280, 720))
    sys.exit(0)

# ---------------------------------------------------------------- bake
def named(objs, *prefixes):
    return [o for o in objs if o.name.startswith(prefixes)]

floor_objs = named(shell, "Floor")
ceiling_objs = named(shell, "Ceiling", "CoveSoffit")
wall_objs = [o for o in shell if o not in floor_objs and o not in ceiling_objs]
groups = {
    "Floor": (floor_objs, SIZE),
    "Walls": (wall_objs, SIZE),
    "Ceiling": (ceiling_objs, max(1024, SIZE // 2)),
    "Furnishings": (props, SIZE),
}
joined = {name: (v.join(objs, name), size) for name, (objs, size) in groups.items()}
for name in ("Floor", "Walls", "Ceiling"):
    culled = v.cull_outer_faces(joined[name][0], (X0, Y0, 0), (X1, Y1, H))
    print(f"culled {culled} hidden faces from {name}")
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

v.export_usdz(os.path.join(OUT, "SkylineLoft.usdz"))
scene.cycles.max_bounces = 0
v.preview(os.path.join(OUT, "SkylineLoftPreview.png"), target=(0, 4, 1.32), lens=15, samples=8)
scene.render.image_settings.file_format = "JPEG"
scene.render.image_settings.quality = 93
bpy.data.images["Render Result"].save_render(os.path.join(OUT, "SkylineLoftPreview.jpg"), scene=scene)
bpy.ops.wm.save_as_mainfile(filepath=os.path.join(OUT, "SkylineLoft.blend"))
print("DONE", OUT)

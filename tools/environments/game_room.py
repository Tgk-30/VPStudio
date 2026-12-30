"""Game Room: a windowless lounge built for playing and watching.

Charcoal walls with fabric acoustic panels, a low media unit, bias lighting
behind the screen, LED coves, speakers mounted on the front and side walls,
a deep sofa and a small rectangular coffee table with a controller on it.

blender -b -P game_room.py -- <out_dir> [bake_samples] [bake_size]
VPENV_LOOK=1 renders three quick look checks instead of baking.
"""
import math
import os
import random
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import bpy  # noqa: E402
import vpenv as v  # noqa: E402
import vplodge as lodge  # noqa: E402

args = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
OUT = os.path.abspath(args[0] if args else "out")
SAMPLES = int(args[1]) if len(args) > 1 else 48
SIZE = min(4096, int(args[2])) if len(args) > 2 else 4096
os.makedirs(OUT, exist_ok=True)
EXPOSURE = -0.15  # a dim room: LED coves, bias light and lamps set the mood
rng = random.Random(23)

scene = v.reset()
scene.cycles.max_bounces = 4
v.world_color((0.0, 0.0, 0.0), 0.0)

# Room bounds (metres). Viewer seat at the origin, looking +Y. No windows.
X0, X1, Y0, Y1, H = -3.0, 3.0, -2.3, 4.0, 2.7
T = 0.15

# ---------------------------------------------------------------- materials
carpet = v.mat_fabric("Carpet", (0.075, 0.075, 0.085), weave=94)
wall = v.mat_plain("Charcoal", (0.085, 0.087, 0.095), roughness=0.9, noise=.74, noise_scale=21)
ceiling_mat = v.mat_plain("CeilingBlack", (0.03, 0.03, 0.035), roughness=0.95)
felt = v.mat_fabric("AcousticFelt", (0.16, 0.2, 0.25), weave=79)
felt_dark = v.mat_fabric("AcousticFeltDark", (0.07, 0.075, 0.09), weave=79)
slats = lodge.timber("Slats", (.245, .134, .078), "Z", "X", .09)
oak = lodge.timber("Oak", (.41, .23, .116), "X", "Y", .15)
bronze = v.mat_plain("Bronze", (.314, .172, .069), noise=.69, noise_scale=32)
graphite = v.mat_plain("Graphite", (.069, .068, .081), noise=.78, noise_scale=49)
black = v.mat_plain("MatteBlack", (0.018, 0.018, 0.02), roughness=0.55)
gloss_black = v.mat_plain("GlossBlack", (0.01, 0.01, 0.012), roughness=0.18)
grille = v.mat_fabric("SpeakerGrille", (0.025, 0.025, 0.028), weave=600)
sofa_fabric = v.mat_fabric("SofaFabric", (0.15, 0.155, 0.17), weave=200)
cushion = v.mat_fabric("Cushion", (0.38, 0.12, 0.1), weave=180)
rug = v.mat_fabric("Rug", (0.2, 0.21, 0.24), weave=110)
steel = v.mat_plain("Steel", (0.5, 0.5, 0.52), roughness=0.3, metallic=1.0)
controller_mat = v.mat_plain("Controller", (0.06, 0.06, 0.07), roughness=0.4)
console_mat = v.mat_plain("Console", (0.85, 0.85, 0.86), roughness=0.35)
ceramic = v.mat_plain("Ceramic", (0.78, 0.76, 0.72), roughness=0.45)
leaf = v.mat_plain("Leaf", (0.03, 0.1, 0.035), roughness=0.6, noise=0.3, noise_scale=14)
stem = v.mat_plain("Stem", (0.05, 0.07, 0.03), roughness=0.8)
bezel = v.mat_plain("Bezel", (0.012, 0.012, 0.012), roughness=0.3)
led_cyan = v.mat_emit("LEDCyan", (0.1, 0.55, 1.0), .53)
led_magenta = v.mat_emit("LEDMagenta", (0.85, 0.12, 0.75), .38)
bias = v.mat_emit("BiasLight", (0.35, 0.3, 1.0), .52)
warm = v.mat_emit("Warm", v.kelvin(2700), .46)

shell, props = [], []

# ---------------------------------------------------------------- shell
shell.append(v.box("Floor", (X1 - X0, Y1 - Y0, 0.1), ((X0 + X1) / 2, (Y0 + Y1) / 2, -0.05), carpet))
shell.append(v.box("Ceiling", (X1 - X0, Y1 - Y0, 0.1), ((X0 + X1) / 2, (Y0 + Y1) / 2, H + 0.05), ceiling_mat))
shell.append(v.box("WallFront", (X1 - X0, T, H), (0, Y1 + T / 2, H / 2), wall))
shell.append(v.box("WallBack", (X1 - X0, T, H), (0, Y0 - T / 2, H / 2), wall))
shell.append(v.box("WallLeft", (T, Y1 - Y0, H), (X0 - T / 2, (Y0 + Y1) / 2, H / 2), wall))
shell.append(v.box("WallRight", (T, Y1 - Y0, H), (X1 + T / 2, (Y0 + Y1) / 2, H / 2), wall))
# Wood slat feature wall behind the picture (vertical slats over black felt).
shell.append(v.box("SlatBacking", (4.8, 0.02, H), (0, Y1 - 0.01, H / 2), felt_dark))
for i in range(int(4.8 / 0.09)):
    x = -2.4 + 0.045 + i * 0.09
    shell.append(v.box(f"Slat{i}", (0.05, 0.03, H - 0.02), (x, Y1 - 0.035, H / 2), slats, bevel=.004))
    shell[-1].modifiers[0].segments = 1
# Irregular relief: different absorber depths under a folded felt edge.
for sign in (-1, 1):
    for bay in range(4):
        y = -1.36+bay*1.405
        shell.append(v.box("Baffle", (.04, 1.347, 1.964), (sign*2.976, y, 1.344), graphite, .01))
        for k in range(7):
            offset = k-3
            seam = 1.27+.24*math.sin(.72*(k+7*bay))+.11*math.cos(.31*(k+7*bay))
            for row, (bottom, top) in enumerate(((.396, seam), (seam+.024, 2.288))):
                depth = .035+.013*((offset**2+bay+row)%5)
                mat = felt_dark if row == bay%2 else felt
                panel = v.box("Flute", (depth, .175, top-bottom),
                              (sign*(2.958-depth/2), y+offset*.188, (top+bottom)/2), mat, .014)
                panel.modifiers[0].segments = 2
                shell.append(panel)
    shell.append(v.box("Reveal", (.071, Y1-Y0, .037), (sign*2.96, .85, .316), bronze, .006))
# LED coves: a recessed strip around the ceiling edge (cyan front and sides,
# magenta at the back), lighting the walls from above.
for name, size, loc, mat in [
    ("CoveFront", (X1 - X0 - 0.3, 0.03, 0.02), (0, Y1 - 0.12, H - 0.06), led_cyan),
    ("CoveLeft", (0.03, Y1 - Y0 - 0.3, 0.02), (X0 + 0.12, (Y0 + Y1) / 2, H - 0.06), led_cyan),
    ("CoveRight", (0.03, Y1 - Y0 - 0.3, 0.02), (X1 - 0.12, (Y0 + Y1) / 2, H - 0.06), led_cyan),
    ("CoveBack", (X1 - X0 - 0.3, 0.03, 0.02), (0, Y0 + 0.12, H - 0.06), led_magenta),
]:
    shell.append(v.box(name, size, loc, mat))
for name, size, loc in [("SoffitFront", (X1 - X0, 0.22, 0.1), (0, Y1 - 0.11, H - 0.05)),
                        ("SoffitBack", (X1 - X0, 0.22, 0.1), (0, Y0 + 0.11, H - 0.05)),
                        ("SoffitLeft", (0.22, Y1 - Y0, 0.1), (X0 + 0.11, (Y0 + Y1) / 2, H - 0.05)),
                        ("SoffitRight", (0.22, Y1 - Y0, 0.1), (X1 - 0.11, (Y0 + Y1) / 2, H - 0.05))]:
    shell.append(v.box(name, size, loc, ceiling_mat))
for name, size, loc in [("BaseBack", (X1 - X0, 0.02, 0.08), (0, Y0 + 0.01, 0.04)),
                        ("BaseLeft", (0.02, Y1 - Y0, 0.08), (X0 + 0.01, (Y0 + Y1) / 2, 0.04)),
                        ("BaseRight", (0.02, Y1 - Y0, 0.08), (X1 - 0.01, (Y0 + Y1) / 2, 0.04))]:
    shell.append(v.box(name, size, loc, black))

# ---------------------------------------------------------------- picture wall
SCREEN_W, SCREEN_H, SCREEN_Z = 3.4, 3.4 * 9 / 16, 1.5
# Bias light: a glow panel hidden behind the screen lights a soft halo on the
# slats (via BiasGlow); its own edge never shows past the bezel.
props.append(v.box("BiasPanel", (SCREEN_W - 0.3, 0.01, SCREEN_H - 0.3), (0, Y1 - 0.06, SCREEN_Z), bias))
props.append(v.box("Bezel", (SCREEN_W + 0.04, 0.04, SCREEN_H + 0.04), (0, Y1 - 0.09, SCREEN_Z), bezel))
screen_black = v.mat_plain("ScreenBlack", (0.0, 0.0, 0.0), roughness=0.2)
screen = v.plane("Screen", SCREEN_W, SCREEN_H, (0, Y1 - 0.115, SCREEN_Z), (0, 0, 0), screen_black)
# Move the unit and console to the side wall. A board-width shadow gap,
# vent grille and recessed foot keep the cabinet off the carpet.
cabinet = [v.box("Unit", (1.62, .413, .306), (0, 0, .221), oak, .017),
           v.box("Plinth", (1.48, .32, .075), (0, 0, .038), black, .007),
           v.box("Vents", (1.55, .016, .245), (0, -.21, .22), graphite, .007)]
for i in range(14):
    cabinet.append(v.box("Louvre", (.76, .026, .008), (-.389, -.228, .119+.0155*i), black))
cabinet.append(v.box("Door", (.737, .025, .232), (.39, -.224, .221), oak, .005))
cabinet.append(v.box("ConsoleBox", (.092, .301, .326), (.582, 0, .536), graphite, .014))
cabinet.append(v.box("Stripe", (.008, .006, .254), (.582, -.152, .536), bronze))
lodge.swing(cabinet, -2.651, 2.97, math.pi/2)
props += cabinet
# Recessed two-way speakers, with a rubber surround and satin mounting flange.
for x in (-2.18, 2.18):
    props.append(v.box("Baffle", (.317, .24, .594), (x, Y1-.18, 1.345), graphite, .023))
    props.append(v.box("Face", (.288, .028, .549), (x, Y1-.301, 1.345), black, .011))
    for z, r in ((1.246, .117), (1.487, .06)):
        for scale, material, offset in ((1, bronze, .319), (.95, black, .327), (.79, graphite, .335),
                                        (.69, grille, .342), (.36, black, .349)):
            props.append(v.cylinder("Driver", r*scale, .011, (x, Y1-offset, z), material,
                                    vertices=24, rotation=(math.pi/2, 0, 0)))
    for z in (1.107, 1.574):
        for side in (-1, 1):
            props.append(v.cylinder("Bolt", .006, .013, (x+side*.116, Y1-.316, z), bronze,
                                    vertices=8, rotation=(math.pi/2, 0, 0)))
# Surround speakers mounted on the side walls, angled toward the seat.
for side, x, turn in (("L", X0 + 0.16, 90), ("R", X1 - 0.16, -90)):
    for j, y in enumerate((-0.4, 1.9)):
        angle = math.radians(turn + (-20 if j == 1 else 15) * (1 if side == "L" else -1))
        props.append(v.box(f"Side{side}{j}", (0.24, 0.2, 0.36), (x, y, 1.75), black, bevel=0.01,
                           rotation=(0, 0, angle)))
        props.append(v.box(f"Side{side}{j}Bracket", (0.14, 0.06, 0.06), (x - 0.1 if side == "L" else x + 0.1, y, 1.75), steel))
# A subwoofer in the front corner.
props.append(v.box("Subwoofer", (0.42, 0.42, 0.42), (2.55, Y1 - 0.4, 0.21), black, bevel=0.012))
props.append(v.cylinder("SubCone", 0.15, 0.02, (2.55, Y1 - 0.62, 0.21), grille, rotation=(math.radians(90), 0, 0)))

# ---------------------------------------------------------------- seating
props += v.sofa("Sofa", (0, -0.45, 0), 2.6, sofa_fabric, black, depth=1.0, seat_h=0.42)
props.append(v.box("Pillow0", (0.44, 0.14, 0.4), (-0.95, -0.68, 0.7), cushion, bevel=0.06,
                   rotation=(math.radians(-12), 0, math.radians(8))))
props.append(v.box("Pillow1", (0.44, 0.14, 0.4), (0.95, -0.68, 0.7), cushion, bevel=0.06,
                   rotation=(math.radians(-12), 0, math.radians(-9))))
props.append(v.box("Rug", (3.47, 3.27, .014), (0, 1.18, .008), felt_dark, .006))
for inset in (.032, .108):
    props.append(v.box("Binding", (3.46-2*inset, .013, .002), (0, 2.814-inset, .016), rug))
    for side in (-1, 1):
        props.append(v.box("Binding", (.013, 3.25-2*inset, .002), (side*(1.73-inset), 1.18, .016), rug))
# Small rectangular coffee table: oak top on black legs, low enough to see past.
props.append(v.box("CoffeeTop", (1.1, 0.5, 0.035), (0, 0.85, 0.36), oak, bevel=0.006))
props.append(v.box("CoffeeShelf", (1.0, 0.42, 0.02), (0, 0.85, 0.1), black))
for sx in (-1, 1):
    for sy in (-1, 1):
        props.append(v.box(f"CoffeeLeg{sx}{sy}", (0.035, 0.035, 0.34), (sx * 0.5, 0.85 + sy * 0.2, 0.17), black))
# A game controller: body, grips and sticks.
CX, CY, CZ = 0.18, 0.82, 0.395
props.append(v.box("PadBody", (0.16, 0.07, 0.035), (CX, CY, CZ), controller_mat, bevel=0.015))
for sx in (-1, 1):
    props.append(v.box(f"PadGrip{sx}", (0.045, 0.08, 0.035), (CX + sx * 0.065, CY - 0.04, CZ - 0.003), controller_mat, bevel=0.016,
                       rotation=(0, 0, math.radians(sx * -12))))
    props.append(v.cylinder(f"PadStick{sx}", 0.011, 0.014, (CX + sx * 0.03, CY - 0.012, CZ + 0.022), black))
props.append(v.box("PadLight", (0.05, 0.006, 0.004), (CX, CY + 0.036, CZ + 0.01), led_cyan))
props.append(v.box("Remote", (0.05, 0.17, 0.018), (-0.25, 0.88, 0.387), black, bevel=0.006, rotation=(0, 0, math.radians(12))))
props.append(v.cylinder("Can", 0.033, 0.12, (-0.42, 0.78, 0.438), v.mat_plain("Can", (0.6, 0.12, 0.1), 0.3, metallic=0.6)))
props.append(v.box("SideTable", (0.4, 0.4, 0.48), (1.65, -0.45, 0.24), black, bevel=0.01))
props += v.table_lamp("SideLamp", (1.65, -0.45, 0.48), ceramic, v.mat_plain("Shade", (0.9, 0.86, 0.78), 0.9), v.kelvin(2700), energy=9)

# ---------------------------------------------------------------- back corner and shelves
# A floating shelf of game cases and a small figure on the right wall, behind the seat.
props.append(v.box("ShelfBoard", (0.24, 1.4, 0.03), (X1 - 0.13, -1.35, 1.25), oak))
props.append(v.box("ShelfStrip", (0.02, 1.36, 0.01), (X1 - 0.03, -1.35, 1.23), warm))
x = -1.95
while x < -0.8:
    w = rng.uniform(0.014, 0.02)
    hue = rng.choice([(0.6, 0.1, 0.1), (0.1, 0.25, 0.6), (0.85, 0.85, 0.85), (0.1, 0.45, 0.2), (0.05, 0.05, 0.05)])
    props.append(v.box(f"Case{len(props)}", (0.14, w, 0.19), (X1 - 0.12, x, 1.36), v.mat_plain(f"CaseMat{len(props)}", hue, 0.5)))
    x += w + 0.003
props.append(v.cylinder("FigureBase", 0.04, 0.02, (X1 - 0.13, -0.75, 1.275), black))
props.append(v.sphere("FigureHead", 0.035, (X1 - 0.13, -0.75, 1.42), console_mat))
props.append(v.cylinder("FigureBody", 0.03, 0.1, (X1 - 0.13, -0.75, 1.34), cushion))
props += v.plant("Plant", (X0 + 0.45, Y0 + 0.5, 0), ceramic, leaf, rng, height=1.2, mat_stem=stem)

# ---------------------------------------------------------------- lights
# Soft, warm floor-level return against the cool ceiling wash.
for side in (-1, 1):
    v.area_light("Return", 1.15, (side*2.45, 2.64, .141), (math.pi, 0, 0),
                 10, (1, .404, .137), size_y=.33)
    v.area_light("Key", 1.65, (side*2.19, 2.513, 1.37), (math.pi/2, 0, 0),
                 14, (.86, .676, .56), size_y=1.22)
# Cove washes point straight down along each wall: a soft gradient from the
# ceiling, not hard diagonal beams.
v.area_light("CoveWashFront", 5.6, (0, Y1 - 0.3, H - 0.12), (0, 0, 0), 45, (0.15, 0.55, 1.0), size_y=0.3)
v.area_light("CoveWashLeft", 6.0, (X0 + 0.3, 0.85, H - 0.12), (0, 0, math.radians(90)), 35, (0.15, 0.55, 1.0), size_y=0.3)
v.area_light("CoveWashRight", 6.0, (X1 - 0.3, 0.85, H - 0.12), (0, 0, math.radians(90)), 35, (0.15, 0.55, 1.0), size_y=0.3)
v.area_light("CoveWashBack", 5.6, (0, Y0 + 0.3, H - 0.12), (0, 0, 0), 35, (0.85, 0.15, 0.75), size_y=0.3)
v.area_light("BiasGlow", 3.0, (0, Y1 - 0.075, SCREEN_Z), (math.radians(90), 0, 0), 30, (0.35, 0.3, 1.0), size_y=1.6)
v.area_light("PictureGlow", 2.6, (0, Y1 - 0.5, SCREEN_Z), (math.radians(-90), 0, 0), 10, (0.75, 0.82, 1.0), size_y=1.4)
v.area_light("Downlight", 1.2, (0, 0.6, H - 0.05), (0, 0, 0), 18, v.kelvin(3000), size_y=1.2)

# ---------------------------------------------------------------- look check (no bake)
if os.environ.get("VPENV_LOOK"):
    scene.view_settings.view_transform = "AgX"
    scene.view_settings.look = "AgX - Medium High Contrast"
    scene.view_settings.exposure = float(os.environ.get("VPENV_EXPOSURE", str(EXPOSURE)))
    v.preview(os.path.join(OUT, "look_front.png"), samples=128, size=(1280, 720))
    v.preview(os.path.join(OUT, "look_left.png"), target=(-3.0, 1.6, 1.25), samples=128, size=(1280, 720))
    v.preview(os.path.join(OUT, "look_right.png"), target=(3.0, -0.6, 1.2), samples=128, size=(1280, 720))
    sys.exit(0)

# ---------------------------------------------------------------- bake
def named(objs, *prefixes):
    return [o for o in objs if o.name.startswith(prefixes)]

floor_objs = named(shell, "Floor")
ceiling_objs = named(shell, "Ceiling", "Soffit", "Cove")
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

v.export_usdz(os.path.join(OUT, "GameRoom.usdz"))
scene.cycles.max_bounces = 0
v.preview(os.path.join(OUT, "GameRoomPreview.png"), target=(0, 4, 1.32), lens=15, samples=8)
scene.render.image_settings.file_format = "JPEG"
scene.render.image_settings.quality = 93
bpy.data.images["Render Result"].save_render(os.path.join(OUT, "GameRoomPreview.jpg"), scene=scene)
bpy.ops.wm.save_as_mainfile(filepath=os.path.join(OUT, "GameRoom.blend"))
print("DONE", OUT)

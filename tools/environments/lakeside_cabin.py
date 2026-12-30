"""Lakeside Cabin: timber, stone and a lake in the last light of the day.

blender -b -P lakeside_cabin.py -- <out_dir> [bake_samples] [bake_size]
The blue-hour reflection is painted for the seated viewpoint, not ray traced
at runtime. For the procedural ridge, shore and ripple field see vpoutlook.
"""
import math
import os
import random
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import bpy
import vpenv as v
import vplodge as lodge
import vpoutlook


def throw(mat):
    """A woven throw rippling over the front of the window seat."""
    mesh = bpy.data.meshes.new("Throw")
    verts, faces = [], []
    for i in range(51):
        t = i/50
        fold = .017*math.sin(t*31) + .009*math.sin(t*47) + .005*math.sin(t*73)
        for j in range(31):
            d = j/30
            a = min(math.pi/2, max(0, (d-.42)*11))
            x = -3.71 - .62*max(0, .42-d) + (.078+fold)*math.sin(a)
            y = 1.70 + t*.72 + .061*math.sin(3*d+t) + .027*math.cos(t*7)
            z = .438 + (.078+fold)*math.cos(a) - (.81+.042*math.sin(9*t))*max(0, d-.563)
            verts.append((x, y, z))
            if i and j:
                k = len(verts)-1
                faces.append((k-32, k-31, k, k-1))
    mesh.from_pydata(verts, [], faces)
    for face in mesh.polygons:
        face.use_smooth = True
    obj = bpy.data.objects.new("Throw", mesh)
    bpy.context.scene.collection.objects.link(obj)
    mesh.materials.append(mat)
    return obj


args = sys.argv[sys.argv.index("--")+1:]
OUT = os.path.abspath(args[0])
SAMPLES = int(args[1]) if len(args) > 1 else 48
SIZE = min(4096, int(args[2])) if len(args) > 2 else 3584
os.makedirs(OUT, exist_ok=True)
rng = random.Random(7)
v.reset()
v.world_color((.012, .016, .03))

X0, X1, Y0, Y1, H = -4.26, 4.72, -2.3, 4.1, 3.08
W, D = X1-X0, Y1-Y0
floor_wood = lodge.timber("WhiteOak", (.40, .207, .102), "Y", "X", .182)
accent = lodge.timber("OiledWalnut", (.171, .072, .034), "Z", "X", .148)
beam = lodge.timber("OldDouglasFir", (.25, .115, .052), "XY", width=.27)
pine = lodge.timber("Shiplap", (.54, .341, .177), "XY", width=.153)
ceiling_mat = lodge.timber("CeilingBoards", (.42, .249, .119), "Y", "X", .11)
sofa_fabric = v.mat_fabric("Boucle", (.34, .27, .22), weave=87)
cushion = v.mat_fabric("Rust", (.39, .103, .044), weave=74)
linen = v.mat_fabric("Linen", (.53, .483, .36), weave=112)
iron = v.mat_plain("BlackenedSteel", (.023, .023, .021), noise=.53, noise_scale=21)
bronze = v.mat_plain("Patina", (.293, .166, .065), noise=.78)
ceramic = v.mat_plain("Ceramic", (.46, .38, .26), noise=.8, noise_scale=39)
bezel = v.mat_plain("Velvet", (.007, .007, .007))

# Wrapped glazing opens the corner towards the water without a plant or a
# post in the middle of the sunset. Narrow steel returns inside timber jambs.
floor = [v.box("Boards", (W, D, .1), (.23, .9, -.05), floor_wood)]
ceiling = [v.box("Roof", (W, D, .1), (.23, .9, H+.05), ceiling_mat)]
walls = [
    v.box("Rear", (W, .15, H), (.23, Y0-.075, H/2), pine),
    v.box("East", (.15, D, H), (X1+.075, .9, H/2), pine),
    v.box("Front", (X1+2.195, .15, H), ((X1-2.195)/2, Y1+.075, H/2), pine),
    v.box("West", (.15, 1.32, H), (X0-.075, Y0+.66, H/2), pine),
    v.box("Accent", (4.36, .038, H), (0, Y1-.019, H/2), accent),
]
for y in [-1.66, -.27, 1.12, 2.51, 3.86]:
    ceiling.append(v.box("Tie", (W, .175, .224), (.23, y, H-.112), beam, .011))
    for x in (X0+.099, X1-.099):
        ceiling.append(v.box("Tenon", (.215, .21, .091), (x, y, H-.265), beam, .008))
        ceiling.append(v.cylinder("Peg", .017, .218, (x, y, H-.16), iron, 10, (math.pi/2, 0, 0)))
for width, x, y, rot, panes in ((Y1+.98, X0, (Y1-.98)/2, math.pi/2, 3), (-2.195-X0, (X0-2.195)/2, Y1, 0, 1)):
    frame = []
    for z, height in ((.258, .516), (H-.183, .366)):
        frame.append(v.box("Spandrel", (width, .15, height), (0, .075, z), pine))
    for z, depth, height in ((.52, .288, .058), (.45, .095, .073), (2.69, .217, .142)):
        frame.append(v.box("Reveal", (width, depth, height), (0, -.02, z), beam, .007))
    for z in (.568, 2.586, 2.184):
        frame.append(v.box("GlazingBar", (width, .088, .034), (0, .01, z), iron, .004))
    for i in range(panes+1):
        px = width*(i/panes-.5)
        frame.append(v.box("Mullion", (.067, .17, 2.14), (px, .015, 1.59), iron, .004))
        if i in (0, panes):
            frame.append(v.box("Jamb", (.142, .172, 2.74), (px, -.049, 1.37), beam, .009))
    lodge.swing(frame, x, y, rot)
    walls += frame
for s in (-1, 1):
    walls.append(v.box("Edge", (.068, .064, 2.81), (s*2.117, Y1-.069, 1.405), beam, .005))
for y in (Y0+.027, Y1-.061):
    walls.append(v.box("Skirting", (W, .047, .113), (.23, y, .056), beam, .005))
for x in (X0+.024, X1-.024):
    walls.append(v.box("Skirting", (.046, D, .113), (x, .9, .056), beam, .005))

# Clear to the floor in the centre bay, including the control-bar volume.
width, z = 3.84, 1.666
walls.append(v.box("Bezel", (width+.061, .051, width*9/16+.061), (0, Y1-.069, z), bezel, .007))
v.plane("Screen", width, width*9/16, (0, Y1-.1, z), (0, 0, 0), bezel)

props = v.sofa("Sofa", (0, -.09, 0), 2.62, sofa_fabric, iron)
for s in (-1, 1):
    props.append(v.box("Pillow", (.43, .19, .43), (s*.93, -.21, .696), cushion, .082, (-.29, s*.23, -.24*s)))
props.append(v.box("WindowSeat", (.564, 3.92, .373), (X0+.304, 1.48, .187), beam, .012))
for y in (.19, 1.48, 2.77):
    props.append(v.box("BenchCushion", (.545, 1.275, .111), (X0+.324, y, .427), sofa_fabric, .042))
    props.append(v.box("Panel", (.028, 1.223, .251), (X0+.595, y, .188), accent, .009))
    props.append(v.box("Pull", (.042, .158, .021), (X0+.621, y, .256), bronze, .005))
props.append(throw(linen))
props.append(v.box("Bolster", (.376, .266, .382), (X0+.334, 3.26, .661), cushion, .088, (.23, -.07, .19)))
props.append(v.box("SideTable", (.49, .49, .54), (1.71, -.18, .27), beam, .017))
shade = v.mat_emit("LinenShade", (1, .506, .178), .53)
props += v.table_lamp("Reading", (1.71, -.18, .54), ceramic, shade, (1, .41, .119), energy=12)
v.point_light("ShadeBounce", (1.71, -.18, 1.246), 14, (1, .42, .144), radius=.22)
props.append(v.cylinder("Foot", .17, .026, (-1.68, -.63, .013), iron))
props.append(v.cylinder("Stem", .015, 1.51, (-1.68, -.63, .776), bronze))
props.append(v.cone("Shade", .249, .183, .293, (-1.68, -.63, 1.57), shade))
v.point_light("ReadingPool", (-1.68, -.63, 1.345), 21, (1, .47, .166), radius=.18)
v.point_light("Uplight", (-1.68, -.63, 1.836), 15, (1, .49, .226), radius=.22)

hearth = lodge.hearth(OUT, H, beam, False)
# A recessed niche full of cut ends, well outside the projection cone.
hearth.append(v.box("Niche", (.646, .397, 1.063), (4.257, 3.9, .534), iron, .008))
for row in range(8):
    for col in range(4):
        x = 4.047+col*.13+.041*(row%2)
        log_z = .076+row*.117
        end = 3.577+rng.uniform(-.03, .03)
        r = rng.uniform(.052, .067)
        hearth.append(v.cylinder("Bark", r, .331, (x, end+.165, log_z), beam, 9, (math.pi/2, 0, 0)))
        hearth.append(v.cylinder("Endgrain", r*.84, .008, (x, end, log_z), pine, 9, (math.pi/2, 0, 0)))
shelves = v.bookshelf("Shelf", (0, 0, 0), 1.7, 2.08, beam, rng, shelves=5)
lodge.swing(shelves, X1-.19, -.88, -math.pi/2)
props += shelves

vpoutlook.windows(OUT)
v.area_light("WestLight", 4.3, (X0-.28, 1.37, 1.66), (0, -math.pi/2, 0), 126, (.44, .61, 1), size_y=2.18)
v.area_light("Sundown", 1.91, (-3.26, 4.38, 1.72), (-math.pi/2, 0, 0), 42, (1, .491, .29), size_y=1.7)
v.area_light("Bounce", 3.7, (0, .71, H-.31), (0, 0, 0), 38, (1, .648, .384), size_y=3.1)
v.area_light("Wash", 3.48, (.31, 2.01, 1.45), (math.pi/2, 0, 0), 18, (1, .65, .39), size_y=1.5)
v.area_light("PictureGlow", 3.1, (0, Y1-.33, z), (-math.pi/2, 0, 0), 12, (.63, .773, 1), size_y=1.49)
v.point_light("HearthBounce", (3.765, 3.003, 1.72), 7, (1, .487, .175), radius=.44)
groups = {"Floor": (floor, SIZE*3//4), "Walls": (walls, SIZE), "Ceiling": (ceiling, SIZE*3//4),
          "Hearth": (hearth, SIZE*3//4), "Furnishings": (props, SIZE*3//4), "Rug": ([lodge.kilim(OUT, False)], SIZE//2)}
lodge.finish("LakesideCabin", OUT, groups, SAMPLES, -1.01, ((X0, Y0, 0), (X1, Y1, H)))

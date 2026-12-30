"""Christmas Room: a fir by the snowy bay, limestone hearth and forest-green millwork.

Blender 4.5: blender -b -P christmas_room.py -- <out_dir> [bake_samples] [bake_size]
All geometry, textile motifs and landscape are generated here and in the lodge helpers.
"""
import math
import os
import random
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import bpy
import numpy as np
from mathutils import Vector

import vpenv as v
import vplodge as lodge
import vpoutlook
import vpsky


def evergreen(out, rng):
    """Compact branch mesh. Paint the warm spill onto the needle tips in a shared
    atlas rather than packing thousands of tiny UV islands or exporting lights."""
    verts, faces, uvs = [], [], []
    origin = Vector((-2.95, 3.38, 0))
    bulbs = []
    up = Vector((0, 0, 1))

    def radial(angle):
        return Vector((math.cos(angle), math.sin(angle), 0))

    def radius(z):
        return .74*max(.02, (2.69-z)/2.29)**.77

    def bauble(p, r, row, segments=8, rings=5):
        start = len(verts)
        for j in range(rings+1):
            a = math.pi*(j/rings-.5)
            for i in range(segments):
                d = radial(math.tau*i/segments)*math.cos(a)+up*math.sin(a)
                verts.append(p+d*r)
                shine = max(0, d.dot(Vector((.32, -.52, .79))))**9
                value = min(.98, .33+.20*d.z+.18*d.x-.12*d.y+shine*.68)
                uvs.append((max(.02, value), (row+.5)/8))
        for j in range(rings):
            for i in range(segments):
                a = start+j*segments+i
                b = start+j*segments+(i+1)%segments
                if j:
                    faces.append((a, b, a+segments))
                if j < rings-1:
                    faces.append((b, b+segments, a+segments))

    # Spiral strand with loose dips between branch tips.
    for i in range(183):
        a = i*.286
        z = .43+2.18*i/183 + .053*math.cos(3*a)
        p = origin + radial(a)*(radius(z)+rng.uniform(-.037, .022)) + up*z
        bulbs.append(p)
        bauble(p, rng.uniform(.011, .019), 5, 5, 3)
    for i in range(68):
        a = i*2.397
        z = .51+2*i/68
        p = origin+radial(a)*(radius(z)-.015)+up*z
        r = rng.uniform(.030, .049)
        bauble(p, r, rng.choice((2, 2, 3, 4)))
        bauble(p+up*r, .011, 3, 4, 2)
    bauble(origin+up*2.69, .067, 3, 10, 7)

    def spray(p, d, length, width, shade):
        across = Vector((-d.y, d.x, 0))*width
        first = len(verts)
        for i, t in enumerate((0, .28, .53, .69, .87, 1)):
            mid = p+d*(length*t)
            side = (0, .92, .45, .73, .28, 0)[i]
            for s in ((0,) if not side else (-1, 1)):
                verts.append(mid + across*s*side + up*(.015*abs(s)+.04*t*t))
                uvs.append((.04+.91*t, (shade+.5)/8))
        faces.append((first, first+1, first+2))
        for i in (1, 3, 5):
            a = first+i
            faces.append((a, a+2, a+3, a+1))
        faces.append((first+7, first+9, first+8))

    # Uneven whorls; side shoots, not solid stacked cones. The nearest fairy
    # bulb determines the warm end of each sprig's baked colour ramp.
    for j in range(21):
        h = .47+j*.106
        count = max(6, int(22-j*.65))
        for i in range(count):
            a = math.tau*(i/count+j*.38)+rng.uniform(-.11, .11)
            p = origin+up*(h+rng.uniform(-.053, .053))
            length = radius(h)*rng.uniform(.96, 1.13)
            d = radial(a)-up*rng.uniform(.07, .31)
            nearby = min((p+d*length-b).length for b in bulbs)
            shade = 1 if nearby < .081 else rng.choice((0, 0, 6, 7))
            spray(p, d, length, .116, shade)
            for side in (-1, 1):
                for k in range(4):
                    t = .26+k*.172
                    twig = radial(a+side*rng.uniform(.29, .92))+up*rng.uniform(-.6, .31)
                    spray(p+d*length*t, twig, length*(.43-.063*k), .071,
                          shade if k > 1 else rng.choice((0, 6, 7)))
    # Mantel swag with a few widely spaced pin lights.
    for i in range(156):
        x = i/155*1.86-.93
        z = 1.232-.115*math.sin((x+.93)/1.86*math.tau)**2
        p = Vector((x, -.325, z))
        p = Vector((3.24+(p.x+p.y)*.7071, 3.27+(p.y-p.x)*.7071, z))
        spray(p, radial(rng.uniform(1.8, 4.9))-up*rng.uniform(-.28, .65), .118, .05, rng.choice((1, 6, 7)))
        if i%9 == 1:
            bauble(p+Vector((-.05, -.05, .02)), .014, 5, 5, 3)
    mesh = bpy.data.meshes.new("Evergreen")
    mesh.from_pydata(verts, [], faces)
    uv = mesh.uv_layers.new(name="Bake")
    for loop in mesh.loops:
        uv.data[loop.index].uv = uvs[loop.vertex_index]
    obj = bpy.data.objects.new("Evergreen", mesh)
    bpy.context.scene.collection.objects.link(obj)
    # Leave headroom below a mid-grey frame, including the gold specular tips.
    palette = np.array([[24, 43, 32], [96, 68, 23], [143, 28, 14], [152, 99, 39],
                        [135, 106, 79], [151, 93, 37], [34, 56, 39], [28, 47, 45]])
    ramps = palette[:, None, :]*np.linspace(.19, 1., 256)[None, :, None]
    ramps[5] = palette[5]
    path = os.path.join(out, "Fir.jpg")
    vpsky.save_display_image(np.repeat(ramps/255, 32, axis=0), path, quality=98)
    v.use_baked(obj, path, "FirBaked")
    for i in range(6):
        z = .55+.31*i
        p = origin+radial(i*2.39)*radius(z)+up*z
        v.point_light("String", p, 3.7, (1, .38, .083), .22)


def packages(rng):
    ribbon = v.mat_plain("Satin", (.76, .48, .16))
    wrapping = [v.mat_plain("Paper", c, noise=.46, noise_scale=57) for c in
                ((.32, .021, .009), (.48, .32, .19), (.037, .155, .086))]
    parts = []
    for i, (x, y, w, d, h) in enumerate([(-3.61, 2.76, .35, .41, .32), (-3.15, 2.50, .49, .37, .235),
                                          (-2.63, 2.76, .26, .34, .42), (-2.41, 2.52, .37, .25, .15),
                                          (-3.53, 2.35, .23, .2, .18)]):
        parcel = [v.box("Parcel", (w, d, h), (0, 0, h/2), wrapping[i%3], .006),
                  v.box("Tie", (w+.005, .031, h+.005), (0, 0, h/2), ribbon, .002),
                  v.box("Tie", (.031, d+.006, h+.007), (0, 0, h/2), ribbon, .002)]
        for s in (-1, 1):
            bow = v.box("Bow", (.092, .03, .009), (.039*s, 0, h+.024), ribbon, .004,
                        rotation=(0, -.42*s, .35))
            parcel.append(bow)
        lodge.swing(parcel, x, y, rng.uniform(-.53, .42))
        parts += parcel
    return parts


def build(out, samples, size):
    os.makedirs(out, exist_ok=True)
    rng = random.Random(2512)
    v.reset()
    v.world_color((.006, .011, .025))
    x, y, rear, h = 4.32, 4.26, -2.26, 3.17
    oak = lodge.timber("Walnut", (.28, .105, .041), "XY", width=.29)
    boards = lodge.timber("Chestnut", (.36, .168, .073), "Y", "X", .185)
    green = v.mat_plain("Malachite", (.048, .111, .085), noise=.64, noise_scale=19)
    plaster = v.mat_plain("Plaster", (.31, .245, .172), noise=.41, noise_scale=12)
    trim = v.mat_plain("Rails", (.091, .139, .11), noise=.33, noise_scale=23)
    black = v.mat_plain("Velvet", (.007, .007, .006))
    iron = v.mat_plain("Blackened", (.043, .033, .027))
    brass = v.mat_plain("Antique", (.41, .232, .088))
    floor = [v.box("Boards", (2*x, y-rear, .1), (0, 1, -.05), boards)]
    ceiling = [v.box("Plaster", (2*x, y-rear, .1), (0, 1, h+.05), plaster)]
    walls = [v.box("Gallery", (2*x, .14, h), (0, rear-.07, h/2), green),
             v.box("East", (.14, y-rear, h), (x+.07, 1, h/2), green),
             v.box("Front", (x+2.41, .14, h), ((x-2.41)/2, y+.07, h/2), green)]
    # Fenestration wraps around the corner, behind the tree. Deep stepped
    # reveals, toe boards and cap mouldings catch the indirect light.
    for width, cx, cy, turn in ((x-2.41, -(2.41+x)/2, y, 0), (y-rear, -x, 1, math.pi/2)):
        frame = []
        for height, z in ((.53, .265), (.40, h-.20)):
            frame.append(v.box("Apron", (width, .13, height), (0, .065, z), green))
        for z, dep, thick in ((.53, .29, .069), (.45, .156, .041), (2.77, .18, .09), (2.21, .09, .038)):
            frame.append(v.box("Casing", (width, dep, thick), (0, -.018, z), oak, .006))
        panes = round(width/.89)
        for i in range(panes+1):
            offset = width*(i/panes-.5)
            frame.append(v.box("Stile", (.073, .19, 2.24), (offset, .02, 1.65), oak, .006))
            frame.append(v.box("Bead", (.094, .043, 2.23), (offset, -.066, 1.65), iron, .003))
        lodge.swing(frame, cx, cy, turn)
        walls += frame
    for width, cx, cy, angle in ((2*x, 0, y, 0), (2*x, 0, rear, math.pi),
                                  (y-rear, x, 1, -math.pi/2), (y-rear, -x, 1, math.pi/2)):
        edge = []
        for z, depth, height, mat in [(.067, .06, .134, oak), (.149, .052, .031, trim),
                                      (h-.16, .073, .048, trim), (h-.094, .114, .091, oak),
                                      (h-.024, .207, .048, oak)]:
            edge.append(v.box("Moulding", (width, depth, height), (0, -depth/2, z), mat, .005))
        lodge.swing(edge, cx, cy, angle)
        walls += edge
    # Quiet panel around the 3.90 m picture. No console, decorations or
    # lighting in the centre bay, even at floor level.
    for s in (-1, 1):
        for offset, w, mat in [(2.065, .034, trim), (2.26, .122, oak), (2.34, .033, brass)]:
            walls.append(v.box("Pilaster", (w, .055, h-.18), (s*offset, y-.029, (h-.18)/2), mat, .005))
    for z, thick in ((.365, .035), (2.896, .035)):
        walls.append(v.box("Rail", (4.124, .047, thick), (0, y-.026, z), trim, .005))
    walls.append(v.box("Bezel", (3.962, .08, 2.256), (0, 4.19, 1.674), black, .009))
    v.plane("Screen", 3.9, 3.9*9/16, (0, 4.142, 1.674), (0, 0, 0), black)
    hearth = lodge.hearth(out, h, oak, True)
    evergreen(out, rng)
    vpoutlook.windows(out, winter=True)
    rug = lodge.kilim(out, True)
    wool = v.mat_fabric("Tweed", (.171, .115, .088), weave=74)
    fabric = v.mat_fabric("Velour", (.245, .041, .02), weave=92)
    props = v.sofa("Settee", (0, -.1, 0), 2.76, wool, oak)
    props += packages(rng)
    props.append(v.cone("TreeSkirt", .49, .23, .35, (-2.95, 3.38, .175), fabric))
    for s in (-1, 1):
        props.append(v.box("Pillow", (.48, .21, .45), (s*.98, -.19, .686), fabric, .093,
                           rotation=(-.26, s*.25, -.28*s)))
    shelves = v.bookshelf("Library", (0, 0, 0), 1.73, 2.46, oak, rng, shelves=6)
    lodge.swing(shelves, x-.19, 1.116, -math.pi/2)
    props += shelves
    wax = v.mat_plain("Wax", (.63, .51, .33), noise=.18)
    candles = []
    for offset, height in [(-.56, .246), (-.44, .157), (.35, .13), (.48, .223), (.585, .18)]:
        candles.append(v.cylinder("Cup", .051, .025, (offset, -.155, 1.253), brass, 16))
        candles.append(v.cylinder("Pillar", .042, height, (offset, -.155, 1.265+height/2), wax, 16))
        candles.append(v.cylinder("Wick", .003, .012, (offset, -.155, 1.27+height), black, 5))
    lodge.swing(candles, 3.24, 3.27, -math.pi/4)
    hearth += candles
    v.area_light("WallBounce", 4.5, (0, 2.89, 1.45), (math.pi/2, 0, 0), 22, (1, .72, .46), size_y=1.8)
    v.point_light("Garland", (3.02, 3.01, 1.55), 7, (1, .41, .122), .42)
    v.area_light("Moon", 3.8, (-4.43, 1.6, 1.74), (0, -math.pi/2, 0), 63, (.27, .47, 1), size_y=2.2)
    v.area_light("Bounce", 3.8, (0, .76, h-.11), (0, 0, 0), 54, (1, .573, .312), size_y=2.7)
    v.area_light("Reading", 1.15, (3.13, -.83, 1.73), (math.pi/2, 0, 0), 28, (1, .452, .17))
    v.area_light("PictureFill", 3.05, (0, 3.96, 1.62), (-math.pi/2, 0, 0), 11, (.71, .83, 1), size_y=1.8)
    groups = {"Floor": (floor, size*3//4), "Walls": (walls, size), "Ceiling": (ceiling, size//2),
              "Hearth": (hearth, size*3//4), "Furnishings": (props, size*3//4), "Rug": ([rug], size//2)}
    lodge.finish("ChristmasRoom", out, groups, samples, -1.12, ((-x, rear, 0), (x, y, h)))


args = sys.argv[sys.argv.index("--")+1:]
build(os.path.abspath(args[0]), int(args[1]) if len(args) > 1 else 48, min(4096, int(args[2])) if len(args) > 2 else 3584)

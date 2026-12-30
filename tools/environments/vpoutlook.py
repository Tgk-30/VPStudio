"""Original, static landscapes for the lodge and loft windows. No stock panoramas.

The cylinder is concentric with the seat. Its columns are azimuths; each row
is a height on the cylinder. The water is a seated-view illusion, not a live
mirror. Each distorted sample comes from the actual shore painted above it.
"""
import math
import os

import bpy
import numpy as np

import vpenv as v
import vpsky


def _forest(rgb, rng, ground, heights, count, colour, snow=False):
    """Draw irregular firs, branch shelves carrying a little snow on the up side."""
    rows, cols = rgb.shape[:2]
    for x in rng.integers(0, cols, count):
        height = rng.integers(*heights)
        radius = max(1, int(height * rng.uniform(.105, .22)))
        base = int(ground[x])
        lo, hi = max(x-radius, 0), min(x+radius+1, cols)
        top = min(base+height, rows)
        if top <= base:
            continue
        t = np.arange(top-base)[:, None] / height
        dx = (np.arange(lo, hi) - x) / radius + rng.uniform(-.09, .09)*t
        spread = np.abs(dx)
        layer = t*rng.uniform(10, 20) + spread*1.55
        layer += rng.uniform(0, .35, layer.shape) + (dx > 0)*.34
        reach = (1-t)**.74 * (.71 + .24*np.cos(layer*math.tau))
        reach *= rng.uniform(.6, 1.13, reach.shape)
        inside = (spread < reach) | (spread < .025)
        block = rgb[base:top, lo:hi]
        shade = np.asarray(colour) * rng.uniform(.78, 1.15)
        block[inside] = shade
        if snow:
            cap = inside & (np.mod(layer, 1) < .18) & (spread > .04)
            block[cap] = shade + [26, 30, 38]


def _paint(winter):
    w, h = 4096, 1664
    horizon = 719
    rng = np.random.default_rng(234 if winter else 571)
    x = np.arange(w)
    z = np.arange(h)[:, None] - horizon

    def noise(width, height):
        grid = rng.uniform(-1, 1, (height, width)).astype(np.float32)
        return vpsky.upsample(grid, w, h)

    def contour(scale):
        knots = np.arange(0, w+scale, scale)
        return np.interp(x, knots, rng.uniform(-1, 1, len(knots)))

    sky = np.array([[75, 99, 128], [37, 57, 90], [11, 19, 41]] if winter else
                   [[184, 115, 79], [117, 85, 105], [28, 48, 83]])
    rgb = np.empty((h, w, 3), np.float32)
    for i in range(3):
        rgb[:, :, i] = np.interp(z, (0, 220, 770), sky[:, i])
    cloud = noise(14, 25) + .57*noise(34, 77) + .28*noise(93, 196) + .13*noise(285, 480)
    rgb += (cloud*np.exp(-((z-270)/390)**2))[:, :, None] * [13, 12, 10]
    if not winter:
        # Blue hour with a last patch of apricot behind the saddle.
        flare = np.exp(-((x-2720)/630)**2 - ((z-100)/215)**2)
        rgb += flare[:, :, None] * [26, 16, 5]
    for layer, (base, amp) in enumerate([(217, 119), (133, 76), (55, 43)]):
        ridge = sum(contour(560//2**k)*amp*.56**k for k in range(9))
        line = base + ridge
        if not winter:
            line -= (base*.63)*np.exp(-((x-2720)/290)**2)
        line = np.maximum(9, line)
        colour = ([45, 62, 86], [30, 45, 67], [18, 32, 49])[layer] if winter else (
            [93, 77, 94], [61, 60, 80], [26, 38, 53])[layer]
        mask = z < line
        rgb[mask] = colour
        rgb += (mask*np.exp(-np.maximum(z, 0)/68))[:, :, None]*[12, 10, 12]
        if layer == 2:
            _forest(rgb, rng, horizon+line-6, (9, 51), 2000, colour)
    if winter:
        # Banks step up from a shallow hollow. No transparent floating snow.
        for i, y in enumerate((16, -60, -225, -396)):
            bank = y + 39*np.sin(x/260+i) + contour(170)*9
            rgb[z < bank] = [55+5*i, 74+5*i, 101+4*i]
            _forest(rgb, rng, horizon+bank, (80+65*i, 270+145*i), (148, 54, 19, 7)[i],
                    (10, 22, 37), snow=True)
        rgb += (cloud*3)[:, :, None]
        for _ in range(1900):
            col, row = rng.integers(1, w-1), rng.integers(1, h-1)
            r = rng.choice([0, 0, 0, 1])
            rgb[row-r:row+r+1, col-r:col+r+1] += rng.uniform(15, 63)
    else:
        # Tiny warm openings among the trees; keep their reflected trails.
        for col in (1287, 1294, 1304, 1701, 2240, 2245, 2253, 2960, 2967, 3264):
            row = horizon + rng.integers(5, 14)
            rgb[row:row+3, col:col+4] = (190, 128, 61)
        depth = -z[:horizon]
        chop = noise(175, 1290)[:horizon] + .55*noise(60, 795)[:horizon] + .35*noise(456, 1542)[:horizon]
        across = noise(248, 956)[:horizon]
        displacement = (depth/700)**.67
        row = horizon + np.abs(depth + chop*(3+89*displacement))
        col = x + across*(1+12*displacement)
        water = rgb[np.minimum(h-1, row.astype(int)), np.clip(col.astype(int), 0, w-1)]
        rgb[:horizon] = water * (.84-.49*displacement[:, :, None]) + [3, 7, 12]
        rgb[:horizon] += (chop*7+across*3)[:, :, None]
        # Narrow, broken glints along the distant waterline.
        rgb[horizon-2:horizon] *= rng.uniform(.81, 1.32, (2, w, 1))
        # Keep the sunset and the shoreline windows below mid-grey without
        # crushing detail in the water. Roll off all channels together.
        value = .213*rgb[..., 0] + .715*rgb[..., 1] + .072*rgb[..., 2]
        bright = value > 89
        shoulder = 89 + 17*(1 - np.exp((89-value[bright])/17))
        rgb[bright] *= (shoulder/value[bright])[:, None]
    return np.clip(rgb/255, 0, .78)


def windows(out, winter=False):
    path = os.path.join(out, "Snowfall.jpg" if winter else "BlueHour.jpg")
    vpsky.save_display_image(_paint(winter), path, quality=96)
    return wrap(path)


def wrap(path):
    """Wrap a bottom-up panorama across the left and front glazing."""
    mesh = bpy.data.meshes.new("Outlook")
    verts, faces, coords = [], [], []
    steps = 128
    for i in range(steps+1):
        a = math.radians(-146 + 154*i/steps)
        for h in (-12, 17):
            verts.append((26*math.sin(a), 26*math.cos(a), h))
        if i:
            n = 2*i
            faces.append((n-2, n, n+1, n-1))
            coords.extend([((i-1)/steps, 0), (i/steps, 0), (i/steps, 1), ((i-1)/steps, 1)])
    mesh.from_pydata(verts, [], faces)
    uv = mesh.uv_layers.new(name="Bake")
    for loop, point in zip(uv.data, coords):
        loop.uv = point
    obj = bpy.data.objects.new("Outlook", mesh)
    bpy.context.scene.collection.objects.link(obj)
    v.use_baked(obj, path, "OutlookBaked")
    return obj

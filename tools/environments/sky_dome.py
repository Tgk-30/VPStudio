"""Sky Dome: a round stone terrace above a sea of clouds at dusk.

The sun has just set ahead and to the left: the horizon there glows gold and
rose under bands of lit cloud, the sky deepens to blue overhead, the pink Belt
of Venus rises opposite, and the first bright stars are out. A low parapet with
small lamps rings the terrace; a sofa faces the screen.

The sky is painted with numpy onto an inward-facing UV sphere (see vpsky.py).
The terrace is light-baked with that same sky as its world light, so the two
agree.

blender -b -P sky_dome.py -- <out_dir> [bake_samples] [bake_size] [sky_width]
VPENV_LOOK=1 renders three quick look checks instead of baking.
"""
import math
import os
import random
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import bpy  # noqa: E402
import numpy as np  # noqa: E402
import vpenv as v  # noqa: E402
import vpsky as s  # noqa: E402

args = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
OUT = os.path.abspath(args[0] if args else "out")
SAMPLES = int(args[1]) if len(args) > 1 else 48
SIZE = min(4096, int(args[2])) if len(args) > 2 else 4096
SKY_W = min(4096, int(args[3])) if len(args) > 3 else 4096
LOOK = bool(os.environ.get("VPENV_LOOK"))
os.makedirs(OUT, exist_ok=True)
EXPOSURE = 0.0
rng = random.Random(5)

SUN_AZ, SUN_EL = -55.0, -2.5
SKY_RADIUS = 90.0


def ramp(x, stops):
    """Piecewise-linear colour ramp: stops = [(x, (r, g, b)), ...] with x ascending."""
    xs = np.array([p for p, _ in stops], dtype=np.float32)
    out = np.empty(x.shape + (3,), dtype=np.float32)
    for c in range(3):
        out[..., c] = np.interp(x, xs, np.array([col[c] for _, col in stops], dtype=np.float32))
    return out


def paint_sky(width, path):
    t0 = time.time()
    height = width // 2
    # Soft things (gradient, clouds) at half resolution, then upsampled.
    cw, ch = width // 2, height // 2
    lon, lat = s.lonlat_grid(cw, ch)
    d = s.dirs_for(lon, lat)
    el = np.degrees(np.arcsin(np.clip(d[..., 2], -1, 1)))
    sun = s.direction(SUN_AZ, SUN_EL).astype(np.float32)
    sun_h = sun[:2] / np.linalg.norm(sun[:2])
    horiz = d[..., :2] / (np.linalg.norm(d[..., :2], axis=-1, keepdims=True) + 1e-6)
    toward = (np.sum(horiz*sun_h, axis=-1) + 1) / 2             # 1 toward the sunset, 0 opposite
    gamma = np.arccos(np.clip(np.sum(d*sun, axis=-1), -1, 1))   # angle from the sun

    elev = np.clip(el, 0, 90)
    sunward = ramp(elev, [(0, (2.1, 0.8, 0.26)), (2.5, (1.6, 0.68, 0.3)), (7, (0.9, 0.52, 0.42)), (15, (0.42, 0.36, 0.5)),
                          (28, (0.17, 0.2, 0.42)), (55, (0.06, 0.09, 0.24)), (90, (0.03, 0.045, 0.13))])
    antisun = ramp(elev, [(0, (0.16, 0.16, 0.27)), (3, (0.24, 0.2, 0.33)), (9, (0.4, 0.27, 0.38)), (16, (0.3, 0.24, 0.4)),
                          (28, (0.14, 0.16, 0.36)), (55, (0.06, 0.09, 0.24)), (90, (0.03, 0.045, 0.13))])
    w = (toward ** 1.6)[..., None]
    sky = antisun * (1 - w) + sunward * w
    sky += (np.exp(-gamma / 0.16) * 2.2)[..., None] * np.array([1.0, 0.5, 0.18], np.float32)
    sky += (np.exp(-gamma / 0.5) * 0.35)[..., None] * np.array([1.0, 0.6, 0.35], np.float32)

    # High cloud: a broken layer of altocumulus seen in perspective, streaked by wind.
    noise_a, noise_b, noise_c = s.Noise3(31), s.Noise3(32), s.Noise3(33)
    up = np.clip(d[..., 2], 0.035, None)
    px, py = d[..., 0] / up, d[..., 1] / up
    p = np.stack([px * 0.55 + py * 0.25, py * 1.3 - px * 0.2, np.zeros_like(px)], axis=-1)
    shift = np.array([sun_h[0], sun_h[1], 0], np.float32) * 0.09
    dens = noise_a.fbm(p * 0.9, 7)
    cover = s.smoothstep(0.44, 0.64, dens)
    lit = np.clip((dens - noise_a.fbm(p * 0.9 + shift, 7)) * 9 + 0.5, 0, 1)
    fade = s.smoothstep(0.04, 0.16, d[..., 2]) * s.smoothstep(0.8, 0.45, d[..., 2])
    hi_lit = ramp(toward, [(0, (0.42, 0.3, 0.42)), (0.5, (0.75, 0.42, 0.42)), (1, (1.6, 0.75, 0.38))])
    hi_shadow = ramp(toward, [(0, (0.08, 0.08, 0.15)), (1, (0.26, 0.15, 0.2))])
    hi_lit *= (0.45 + 0.55 * np.exp(-np.clip(el, 0, 90) / 25.0))[..., None]
    cloud = hi_shadow + (hi_lit - hi_shadow) * lit[..., None]
    a = (cover * fade * 0.92)[..., None]
    sky = sky * (1 - a) + cloud * a
    del px, py, p, dens, cover, lit, fade, cloud, a
    print(f"sky: high cloud {time.time() - t0:.1f}s", flush=True)

    # The sea of cloud below: thick tops, a few deep gaps, haze toward the horizon.
    down = np.clip(-d[..., 2], 0.012, None)
    qx, qy = d[..., 0] / down, d[..., 1] / down
    q = np.stack([qx * 0.35, qy * 0.35, np.full_like(qx, 3.0)], axis=-1)
    tops = noise_b.fbm(q, 7)
    sea_cover = s.smoothstep(0.32, 0.46, tops)
    shade = np.clip((tops - noise_b.fbm(q + shift * 0.6, 7)) * 10 + 0.55, 0, 1)
    sea_lit = ramp(toward, [(0, (0.3, 0.28, 0.4)), (0.6, (0.55, 0.4, 0.45)), (1, (1.25, 0.66, 0.4))])
    sea_shadow = ramp(toward, [(0, (0.06, 0.07, 0.13)), (1, (0.2, 0.12, 0.15))])
    sea = sea_shadow + (sea_lit - sea_shadow) * shade[..., None]
    sea = sea * sea_cover[..., None] + np.array([0.02, 0.028, 0.05], np.float32) * (1 - sea_cover[..., None])
    haze = np.exp(-down / 0.06)[..., None]
    horizon = ramp(toward, [(0, (0.2, 0.18, 0.3)), (1, (1.3, 0.62, 0.3))])
    sea = sea * (1 - haze) + horizon * haze
    below = (d[..., 2] < 0)[..., None]
    sky = np.where(below, sea, sky)
    del qx, qy, q, tops, sea_cover, shade, sea
    print(f"sky: cloud sea {time.time() - t0:.1f}s", flush=True)

    # Alpenglow on a broken ridge, above the lower cloud deck. Work in a
    # narrow strip, at full longitude resolution, wrapping every octave.
    sky = s.upsample(sky.astype(np.float32), width, height)
    gen = np.random.default_rng(714)
    lo, hi = int(height*.43), int(height*.61)
    xx = np.arange(width)/width
    altitude = ((np.arange(lo, hi)[:, None]+.5)/height-.5)*180
    strip = sky[lo:hi]
    sunset = (1+np.cos(2*np.pi*(xx-(270-SUN_AZ)/360)))/2

    def crags(steps):
        heights = gen.uniform(-1, 1, steps)
        return np.interp(xx, np.arange(steps+1)/steps, np.append(heights, heights[0]))

    for i in range(3):
        ridge = sum(crags(18*2**j)*.61**j for j in range(8))
        top = 3.6-2.45*i + ridge*(2.38-.37*i)
        slopes = (np.roll(top, -5)-np.roll(top, 5))*.10
        depth = np.maximum(0, top-altitude)
        # Run the folds diagonally down the faces instead of extruding
        # identical columns of light from the skyline.
        rocks = s.upsample(gen.random((47, 442)).astype(np.float32), width, hi-lo)
        folds = (np.arange(width) + (depth*6+rocks*8).astype(int)) % width
        reflected = np.clip(.42-slopes[folds]*4, .06, 1)*np.exp(-depth/2.4)
        tint = np.array([.12, .113, .19])*(1.25-.43*i)
        faces = tint + reflected[:, :, None]*np.array([.29, .128, .087])*sunset[None, :, None]
        fog = s.smoothstep(-3-i, .4-i, altitude)*s.smoothstep(top+.08, top-.08, altitude)
        strip[:] = strip*(1-fog[:, :, None]) + fog[:, :, None]*faces
    # Wind-sheared banks at several distances hide the straight horizon.
    for i in range(3):
        wisps = sum(s.upsample(gen.random((17*2**j, 65*2**j)).astype(np.float32),
                               width, hi-lo)*.56**j for j in range(5))
        bank = -.92-i*2.43+crags(25)*1.6+2.54*(wisps-1)
        crest = s.smoothstep(bank+1.2, bank-.5, altitude)*s.smoothstep(-12.5, -7, altitude)
        shade = np.clip(wisps*.52+.32*(altitude-bank+1), .02, 1)
        glow = (shade*sunset)[..., None]*[.7, .318, .153]+[.088, .097, .17]
        strip[:] = strip*(1-crest[..., None])+glow*crest[..., None]

    # The first stars: only the brightest, high in the darker east-facing sky.
    gen = np.random.default_rng(3)
    count = 900
    z = gen.uniform(0.25, 1, count); phi = gen.uniform(0, 2 * np.pi, count)
    sd = np.stack([np.sqrt(1 - z * z) * np.cos(phi), np.sqrt(1 - z * z) * np.sin(phi), z], axis=-1).astype(np.float32)
    sh = sd[:, :2] / (np.linalg.norm(sd[:, :2], axis=1, keepdims=True) + 1e-6)
    darkness = (1 - (np.sum(sh*sun_h, axis=-1) + 1) / 2) * np.clip(sd[:, 2] * 1.4, 0, 1)
    mag = s.random_magnitudes(gen, count, 0.0, 4.5)
    energy = (3.0 * 10 ** (-0.4 * mag) * darkness ** 1.5).astype(np.float32)
    colors = (0.5 + 0.5 * s.kelvin_rgb(s.star_temperatures(gen, count))).astype(np.float32)
    # Venus, low in the afterglow above the sunset.
    sd = np.concatenate([sd, s.direction(SUN_AZ + 9, 13)[None].astype(np.float32)])
    energy = np.concatenate([energy, np.array([5.0], np.float32)])
    colors = np.concatenate([colors, np.array([[1.0, 0.97, 0.9]], np.float32)])
    s.splat_stars(sky, sd, energy, colors, sigma=0.6)

    assert np.isfinite(sky).all()
    s.save_display_image(s.srgb_encode(.197*s.soft_clip(sky * 1.18)), path, quality=96)
    print(f"sky: saved {path} {time.time() - t0:.1f}s", flush=True)


SKY_PATH = os.path.join(OUT, "DuskSky.jpg")
paint_sky(SKY_W, SKY_PATH)
if os.environ.get("VPENV_SKY_ONLY"):
    sys.exit(0)

# ---------------------------------------------------------------- terrace
scene = v.reset()
# World light from the painted sky itself. Blender's equirectangular lookup runs
# longitude the other way round from the sphere's UVs, so mirror Y.
world = bpy.data.worlds.new("World"); scene.world = world; world.use_nodes = True
wn, wl = world.node_tree.nodes, world.node_tree.links
coord = wn.new("ShaderNodeTexCoord")
mirror = wn.new("ShaderNodeMapping"); mirror.inputs["Scale"].default_value = (1, -1, 1)
wl.new(coord.outputs["Generated"], mirror.inputs["Vector"])
env = wn.new("ShaderNodeTexEnvironment"); env.image = bpy.data.images.load(SKY_PATH)
wl.new(mirror.outputs[0], env.inputs["Vector"])
wl.new(env.outputs["Color"], wn["Background"].inputs[0])
wn["Background"].inputs[1].default_value = 4.4

CX, CY, R = 0.0, 1.0, 5.6        # terrace centre and parapet radius
stone = v.mat_plain("Basalt", (0.075, 0.075, 0.082), roughness=0.25, noise=.85, noise_scale=12)
paving = v.mat_plain("Paving", (0.2, 0.2, 0.21), roughness=0.35, noise=.95, noise_scale=14)
inlay = v.mat_plain("Inlay", (0.55, 0.52, 0.46), roughness=0.3, metallic=0.8)
cap = v.mat_plain("Coping", (0.36, 0.35, 0.33), roughness=0.55, noise=.78, noise_scale=15)
bezel = v.mat_plain("Bezel", (0.012, 0.012, 0.012), roughness=0.3)
sofa_fabric = v.mat_fabric("SofaFabric", (0.55, 0.52, 0.47), weave=200)
cushion = v.mat_fabric("Cushion", (0.45, 0.22, 0.14), weave=180)
teak = v.mat_wood("Teak", base=(0.36, 0.22, 0.12), dark=(0.18, 0.1, 0.05), plank_axis="X", plank_width=0.12)
ceramic = v.mat_plain("Ceramic", (0.25, 0.24, 0.23), roughness=0.6)
lamp_glow = v.mat_emit("LampGlow", (1, .51, .16), .42)
lantern_glass = v.mat_emit("Lantern", (1, .53, .19), .48)

# A dry-laid pavement with alternating radial joints and a bronze datum.
# One bevel segment gives a real edge highlight without dense rounded boxes.
floor, parapet, props = [], [], []
floor.append(v.cylinder("Substrate", R+.06, .132, (CX, CY, -.066), stone, vertices=128))
floor.append(v.cylinder("Centre", .705, .017, (CX, CY, .0085), stone, vertices=64))
slates = [v.mat_plain("Slate", (t*.88, t*.90, t), noise=.97, noise_scale=11)
          for t in (.13, .164, .147, .185, .18)]


def course(target, name, inner, outer, bottom, top, count, phase, materials, bevel):
    for k in range(count):
        start = math.tau*(k+phase)/count
        end = start+math.tau/count
        gap = .004/inner if target is floor else 0
        verts = [(CX+r*math.cos(a), CY+r*math.sin(a), z)
                 for z in (bottom, top) for r, a in
                 ((inner, start+gap), (outer, start+gap), (outer, end-gap), (inner, end-gap))]
        mesh = bpy.data.meshes.new(name)
        mesh.from_pydata(verts, [], [(3, 2, 1, 0), (4, 5, 6, 7), (0, 1, 5, 4),
                                     (1, 2, 6, 5), (2, 3, 7, 6), (3, 0, 4, 7)])
        obj = bpy.data.objects.new(name, mesh)
        scene.collection.objects.link(obj)
        mesh.materials.append(rng.choice(materials))
        edge = obj.modifiers.new("Eased", "BEVEL")
        edge.width = bevel
        edge.segments = 1
        target.append(obj)


for i in range(7):
    r = .704+.7*i
    course(floor, "Slate", r+.006, r+.698, -.009, .017, (12, 24, 24, 36, 36, 48, 48)[i],
           (i%2)*.5, slates, .004)
course(floor, "Inlay", 3.485, 3.519, .014, .019, 48, 0, [inlay], .001)
course(parapet, "Foot", R-.11, R+.22, -.01, .093, 56, .5, [stone], .008)
course(parapet, "Wall", R, R+.20, .091, .57, 56, 0, [paving], .007)
course(parapet, "Cap", R-.053, R+.27, .57, .639, 56, .5, [cap], .011)
# Hooded amber floor washers. None face the viewer through the picture.
for k in range(14):
    a = math.tau*(k+.5)/14
    if math.sin(a) > .73:
        continue
    for r, z, size, mat in [(R-.039, .26, (.083, .31, .146), stone),
                             (R-.085, .24, (.016, .239, .029), lamp_glow),
                             (R-.093, .296, (.076, .33, .04), inlay)]:
        parapet.append(v.box("Sconce", size, (CX+r*math.cos(a), CY+r*math.sin(a), z),
                              mat, bevel=.005, rotation=(0, 0, a)))
    v.point_light("Wash", (CX+(R-.22)*math.cos(a), CY+(R-.22)*math.sin(a), .205),
                  1.6, (1, .452, .162), radius=.14)

# ---------------------------------------------------------------- picture
SCREEN_W, SCREEN_H, SCREEN_Z, SCREEN_Y = 3.76, 3.76 * 9 / 16, 1.62, 4.0
props.append(v.box("Bezel", (SCREEN_W + 0.05, 0.05, SCREEN_H + 0.05), (0, SCREEN_Y + 0.03, SCREEN_Z), bezel, bevel=0.01))
screen_black = v.mat_plain("ScreenBlack", (0.0, 0.0, 0.0), roughness=0.2)
screen = v.plane("Screen", SCREEN_W, SCREEN_H, (0, SCREEN_Y - 0.002, SCREEN_Z), (0, 0, 0), screen_black)

# ---------------------------------------------------------------- seating
props += v.sofa("Sofa", (0, -0.45, 0), 2.5, sofa_fabric, teak, depth=0.98, seat_h=0.42)
props.append(v.box("Pillow0", (0.44, 0.14, 0.4), (-0.9, -0.68, 0.7), cushion, bevel=0.06,
                   rotation=(math.radians(-12), 0, math.radians(8))))
props.append(v.box("Pillow1", (0.44, 0.14, 0.4), (0.9, -0.68, 0.7), cushion, bevel=0.06,
                   rotation=(math.radians(-12), 0, math.radians(-9))))
props.append(v.box("SideTable", (0.42, 0.42, 0.45), (1.6, -0.45, 0.225), teak, bevel=0.01))
props.append(v.cylinder("LanternBase", 0.09, 0.02, (1.6, -0.45, 0.46), bezel))
props.append(v.cylinder("LanternGlass", 0.07, 0.18, (1.6, -0.45, 0.56), lantern_glass))
props.append(v.cylinder("LanternTop", 0.09, 0.02, (1.6, -0.45, 0.66), bezel))
v.point_light("LanternLight", (1.6, -0.45, 0.56), 6.0, v.kelvin(2400), radius=0.06)
# Two potted olive-like shrubs at the back corners.
leaf = v.mat_plain("Leaf", (0.06, 0.09, 0.05), roughness=0.6, noise=0.3, noise_scale=14)
stem = v.mat_plain("Stem", (0.08, 0.06, 0.04), roughness=0.8)
for k, (x, y) in enumerate(((-2.7, -2.4), (2.7, -2.4))):
    props += v.plant(f"Plant{k}", (x, y, 0), ceramic, leaf, rng, height=1.2, mat_stem=stem)

v.area_light("PictureGlow", 2.8, (0, SCREEN_Y - 0.5, SCREEN_Z), (math.radians(-90), 0, 0), 12, (0.75, 0.82, 1.0), size_y=1.5)

# ---------------------------------------------------------------- look check (no bake)
if LOOK:
    s.sky_sphere("Sky", SKY_RADIUS, SKY_PATH)
    scene.view_settings.view_transform = "AgX"
    scene.view_settings.look = "AgX - Medium High Contrast"
    scene.view_settings.exposure = float(os.environ.get("VPENV_EXPOSURE", str(EXPOSURE)))
    v.preview(os.path.join(OUT, "look_front.png"), samples=128, size=(1280, 720))
    v.preview(os.path.join(OUT, "look_left.png"), target=(-3.0, 1.6, 1.25), samples=128, size=(1280, 720))
    v.preview(os.path.join(OUT, "look_back.png"), target=(1.0, -3.5, 1.4), samples=128, size=(1280, 720))
    sys.exit(0)

# ---------------------------------------------------------------- bake
groups = {"Floor": (floor, SIZE), "Parapet": (parapet, SIZE*3//4), "Furnishings": (props, SIZE*3//4)}
scene.cycles.max_bounces = 4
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
wn["Background"].inputs[1].default_value = 0.0

sky = s.sky_sphere("Sky", SKY_RADIUS, SKY_PATH)
print(f"sky sphere faces inward: {s.check_inward(sky):.3f}")
v.export_usdz(os.path.join(OUT, "SkyDome.usdz"))
scene.cycles.max_bounces = 0
v.preview(os.path.join(OUT, "SkyDomePreview.png"), target=(0, 4, 1.32), lens=14, samples=8)
bpy.ops.wm.save_as_mainfile(filepath=os.path.join(OUT, "SkyDome.blend"))
print("DONE", OUT)

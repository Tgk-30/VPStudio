#!/usr/bin/env python3
"""Makes the soft light map that the cinema's movie reflections use: how much light a screen throws on a floor.

usage: light_spill.py <out.exr>     (needs numpy)

A picture of width 1 and height 1/2.39 stands on the leading edge of a floor and shines evenly. Each texel holds
the light arriving at that spot, as the configuration factor from a small horizontal surface to an upright
rectangle. It is exposed by 1.4, the level the room's reflections were tuned at, and stops at 1, the most the floor
right at the picture could get. Behind the picture it is dark.
The scales are the ones AsterBounce uses: one picture width is 0.15 across and 0.19 down, and the leading edge
lies 0.097 from the top.
"""
import struct, sys, zlib
import numpy as np

N, ACROSS, DOWN, EDGE, HEIGHT, EXPOSURE = 512, 0.15, 0.19, 0.097, 1 / 2.39, 1.4
SUB = 4                                                     # samples per texel each way, for a clean edge
t = (np.arange(N * SUB) + 0.5) / (N * SUB)
x, z = np.meshgrid((t - 0.5) / ACROSS, (t - EDGE) / DOWN)
c = np.maximum(z, 1e-6)


def corner(b):                                              # rectangle from the spot's foot to b sideways
    r = np.hypot(c, HEIGHT)
    return (np.arctan(b / c) - c / r * np.arctan(b / r)) / (2 * np.pi)


light = np.where(z > 0, corner(0.5 - x) + corner(0.5 + x), 0) * 2
light = (light * EXPOSURE).clip(0, 1).reshape(N, SUB, N, SUB).mean((1, 3)).astype("<f4")
border = np.minimum(np.arange(N), np.arange(N)[::-1]) / 24.0  # nothing is left at the border, which is repeated outwards
fade = np.clip(border, 0, 1)
light *= fade[None, :] * np.where(np.arange(N) > N / 2, fade, 1)[:, None]

# OpenEXR, half floats, one zip block per line. Apple's asset compiler silently leaves out the EXR files ffmpeg writes.
def attribute(name, kind, value): return f"{name}\0{kind}\0".encode() + struct.pack("<i", len(value)) + value


window = struct.pack("<4i", 0, 0, N - 1, N - 1)
channels = b"".join(c + b"\0" + struct.pack("<iB3xii", 1, 0, 1, 1) for c in (b"B", b"G", b"R")) + b"\0"
head = struct.pack("<ii", 20000630, 2) + b"".join((
    attribute("channels", "chlist", channels), attribute("compression", "compression", b"\2"),
    attribute("dataWindow", "box2i", window), attribute("displayWindow", "box2i", window),
    attribute("lineOrder", "lineOrder", b"\0"), attribute("pixelAspectRatio", "float", struct.pack("<f", 1)),
    attribute("screenWindowCenter", "v2f", struct.pack("<2f", 0, 0)),
    attribute("screenWindowWidth", "float", struct.pack("<f", 1)))) + b"\0"
lines = []
for y, row in enumerate(light.astype("<f2")):
    raw = np.frombuffer(row.tobytes() * 3, np.uint8)
    split = np.concatenate((raw[::2], raw[1::2])).astype(np.int16)
    split[1:] = (np.diff(split) + 128) & 255
    data = zlib.compress(split.astype(np.uint8).tobytes(), 9)
    if len(data) >= len(raw): data = raw.tobytes()
    lines.append(struct.pack("<ii", y, len(data)) + data)
offsets = np.cumsum([len(head) + 8 * N] + [len(l) for l in lines[:-1]]).astype("<u8").tobytes()
open(sys.argv[1], "wb").write(head + offsets + b"".join(lines))

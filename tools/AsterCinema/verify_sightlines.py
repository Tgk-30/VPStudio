"""Check AsterCaptionLayoutTests' sightlines.json against the actual auditorium in Blender."""
import json
from pathlib import Path
import sys

import numpy as np
from pxr import Usd, UsdGeom


def obstructed(vertices, faces, rect):
    # Clip the mesh against the whole volume between the eye and the
    # rectangle. Even an interior obstruction can miss all four corner rays.
    x, y, z = vertices.T
    width, top, bottom, depth = rect
    assert np.isfinite(rect).all() and depth > 0 and width > 0 and top > bottom
    planes = np.stack([z, depth - z, width / 2 * z + depth * x, width / 2 * z - depth * x,
                       top * z - depth * y, depth * y - bottom * z], axis=1)
    outside = np.zeros(len(vertices), np.uint8)
    for i, distance in enumerate(planes.T):
        outside |= (distance < 0).astype(np.uint8) << i
    a, b, c = faces.T
    candidates = faces[(outside[a] & outside[b] & outside[c]) == 0]
    for triangle in candidates:
        polygon = list(planes[triangle])
        for i in range(6):
            if not polygon:
                break
            result = []
            previous = polygon[-1]
            for point in polygon:
                if (previous[i] < 0) != (point[i] < 0):
                    fraction = previous[i] / (previous[i] - point[i])
                    result.append(previous + (point - previous) * fraction)
                if point[i] >= 0:
                    result.append(point)
                previous = point
            polygon = result
        if polygon:
            return True
    return False


def geometry(stage, row):
    cache = UsdGeom.XformCache()
    for prim in stage.Traverse():
        if not prim.IsA(UsdGeom.Mesh):
            continue
        mesh = UsdGeom.Mesh(prim)
        local = np.asarray(mesh.GetPointsAttr().Get(), dtype=float)
        matrix = np.asarray(cache.GetLocalToWorldTransform(prim))
        # The Unreal reference layer has centimetres, +Z up and +X forward.
        world = (np.einsum("ij,jk->ik", local, matrix[:3, :3]) + matrix[3, :3]) / 100
        assert np.isfinite(world).all()
        world -= [-1.6 * row, 0, 0.34 * row]
        assert np.all(np.asarray(mesh.GetFaceVertexCountsAttr().Get()) == 3)
        faces = np.asarray(mesh.GetFaceVertexIndicesAttr().Get()).reshape(-1, 3)
        yield prim.GetName(), np.stack([-world[:, 1], world[:, 2], world[:, 0]], axis=1), faces


def run(inputs):
    records = json.loads(inputs.read_text())
    rows = {"Balanced": 2, "Front": 0, "Close": 1, "Back": 4}
    assert len(records) == 32 and {s["row"] for s in records} == set(rows.values())
    stage = Usd.Stage.Open(str(Path(__file__).with_name("AsterCinema.usda")))
    stage.SetEditTarget(stage.GetSessionLayer())
    seats = stage.GetDefaultPrim().GetVariantSet("Seat")
    assert set(seats.GetVariantNames()) == set(rows)
    failures, comparison = [], []
    checks = 0
    for name, row in rows.items():
        assert seats.SetVariantSelection(name)
        meshes = list(geometry(stage, row))
        counts = {part: len(faces) for part, _, faces in meshes}
        assert len(counts) == 25 and counts["Apron"] == 4
        assert sum(counts.values()) == 230148
        samples = [s for s in records if s["row"] == row]
        assert len({s["ratio"] for s in samples}) == 8
        for s in samples:
            assert abs(s["pictureDepth"] - (5.2 + row * 1.6)) < 1e-4
            center, half = s["pictureCenter"], s["pictureHeight"] / 2
            assert abs(center - (2.8 - row * 0.34)) < 1e-4
            frame = (s["pictureWidth"], center + half, center - half, s["pictureDepth"])
            ribbon = (s["captionWidth"], s["captionTop"], s["captionBottom"], s["captionDepth"])
            assert abs(ribbon[1] * frame[3] / ribbon[3] - frame[2] + 0.15) < 1e-4
            assert abs((ribbon[1] - ribbon[2]) / ribbon[3] - 0.16) < 1e-4
            for label, rect in [("picture", frame), ("ribbon", ribbon)]:
                checks += 1
                for part, vertices, faces in meshes:
                    if obstructed(vertices, faces, rect):
                        failures.append((name, s["ratio"], label, part))
            # Negative control: same apparent size as the new band, but
            # mounted on the wall regardless of intervening geometry.
            wall = [x * frame[3] / ribbon[3] for x in ribbon]
            hits = [part for part, v, f in meshes if obstructed(v, f, wall)]
            if hits:
                comparison.append((name, s["ratio"], hits))
    print(json.dumps(dict(views=checks, obstructed=failures, wallControl=comparison)))
    assert not failures
    assert any("Row" in part for _, _, parts in comparison for part in parts)


if __name__ == "__main__":
    with np.errstate(all="raise"):
        run(Path(sys.argv[sys.argv.index("--") + 1]))

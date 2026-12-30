"""Check the Unreal reference layer and seat transforms with OpenUSD, without launching UE."""
import ast
import json
from pathlib import Path

import numpy as np
from pxr import Gf, Usd, UsdGeom


def check_aisles(meshes, cache):
    # Test the assembled triangles, not just the tier pivots. In the Unreal
    # layer the front is +X and the door thresholds are at X = -839 cm.
    surfaces = []
    for mesh in meshes:
        name = mesh.GetPrim().GetName()
        if name not in ("Apron", "Landings", "Aisles"):
            continue
        transform = np.asarray(cache.GetLocalToWorldTransform(mesh.GetPrim()))
        local = np.asarray(mesh.GetPointsAttr().Get(), dtype=float)
        vertices = np.einsum("ij,jk->ik", local, transform[:3, :3]) + transform[3, :3]
        assert np.isfinite(vertices).all()
        indices = np.asarray(mesh.GetFaceVertexIndicesAttr().Get()).reshape(-1, 3)
        faces = vertices[indices]
        surfaces.extend(faces[np.ptp(faces[:, :, 2], axis=1) < 0.001])
    a, b, c = np.asarray(surfaces).transpose(1, 0, 2)

    def height(x, y):
        def edge(p, q):
            return (q[:, 0]-p[:, 0])*(y-p[:, 1]) - (q[:, 1]-p[:, 1])*(x-p[:, 0])
        top = (edge(a, b) >= -1e-5) & (edge(b, c) >= -1e-5) & (edge(c, a) >= -1e-5)
        return max(a[top, 2], default=-np.inf)

    # Check the carpet separately from the two raised surfaces at its edge.
    spans = [(-830, -720, 0)]
    spans += [(-720+i*80, -640+i*80, -17*i) for i in range(10)]
    spans += [(80+i*42, 122+i*42, -153-(i+1)*17.75) for i in range(3)]
    spans.append((206, 280, -224))
    for side in (-1, 1):
        # The shield sits on the platform, not on the lower half-step.
        # It must neither follow the vacant chair nor protrude into the path.
        for row in range(5):
            x = -160*row-38.8
            platform = -136+34*row
            assert abs(height(x, side*502)-platform-59.9) < 0.01
            assert abs(height(x, side*518)-platform) < 0.01
        for y in (548, 602, 660):
            for index, (start, end, expected) in enumerate(spans):
                for x in (start+2, (start+end)/2, end-9):
                    actual = height(x, side*y)
                    assert abs(actual-expected) < 0.15, (x, side*y, expected, actual)
                if 1 <= index <= 13:
                    for x in (end-5, end-1.5):
                        actual = height(x, side*y)
                        assert abs(actual-expected-0.75) < 0.01, (x, side*y, expected, actual)


folder = Path(__file__).resolve().parent
config = json.loads((folder / "AsterCinema.uproject").read_text())
assert all(p["Enabled"] for p in config["Plugins"])
build = ast.parse((folder / "Content/Python/build_cinema.py").read_text())
rows = next(ast.literal_eval(stmt.value) for stmt in build.body
            if isinstance(stmt, ast.Assign) and stmt.targets[0].id == "SEATS")
stage = Usd.Stage.Open(str(folder / "AsterCinema.usda"))
assert UsdGeom.GetStageMetersPerUnit(stage) == 0.01
assert UsdGeom.GetStageUpAxis(stage) == UsdGeom.Tokens.z
stage.SetEditTarget(stage.GetSessionLayer())
seats = stage.GetDefaultPrim().GetVariantSet("Seat")
assert set(seats.GetVariantNames()) == set(rows)
maps = [p.GetAttribute("inputs:file").Get() for p in stage.Traverse() if p.HasAttribute("inputs:file")]
assert len(maps) == 11 and all(m.resolvedPath for m in maps)
assert {"Booth.png", "Landings.png", "Bay.png", "Aisles.png", "Wings.png", "Graphite.png"} <= {m.path for m in maps}
meshes = [UsdGeom.Mesh(p) for p in stage.Traverse() if p.IsA(UsdGeom.Mesh)]
count = sum(len(m.GetFaceVertexCountsAttr().Get()) for m in meshes)
assert len(meshes) == 25 and count < 250000
print(f"{count} faces, {len(meshes)} meshes, {len(maps)} resolved lightmaps")
for seat, row in rows.items():
    assert seats.SetVariantSelection(seat)
    cache = UsdGeom.XformCache()
    root = cache.GetLocalToWorldTransform(stage.GetDefaultPrim())

    def origin(name):
        node = stage.GetPrimAtPath("/Cinema/" + name)
        return cache.GetLocalToWorldTransform(node).ExtractTranslation()

    eye = Gf.Vec3d(-160 * row, 0, 34 * row)
    assert (origin("Row2") + Gf.Vec3d(0, 0, 136) - eye).GetLength() < 0.001
    assert (root.Transform(Gf.Vec3d(0, 2.8, -5.2)) - Gf.Vec3d(520, 0, 280)).GetLength() < 0.001
    for i in range(5):
        assert origin(f"Row{i}") == origin(f"Tread{i}")
    assert sorted(round(origin(f"Row{i}")[0]) for i in range(5)) == [-640, -480, -320, -160, 0]
    assert origin("Landings") == Gf.Vec3d(0, 0, 0)
    assert origin("Aisles") == Gf.Vec3d(0, 0, 0)
    # UV orientation matters: a flipped floor puts the blue wall wash
    # under the chairs. Check every corner of both quads after conversion.
    floor = UsdGeom.Mesh(stage.GetPrimAtPath("/Cinema/Apron"))
    xf = cache.GetLocalToWorldTransform(floor.GetPrim())
    pts = floor.GetPointsAttr().Get()
    indices = floor.GetFaceVertexIndicesAttr().Get()
    st = UsdGeom.PrimvarsAPI(floor).GetPrimvar("st").Get()
    assert len(st) == len(indices) == 12
    for vertex, (u, v) in zip(indices, st):
        x, y, z = xf.Transform(Gf.Vec3d(pts[vertex]))
        assert abs(z+224) < 0.001 and abs(abs(y)-720) < 0.001
        # Before the importer changes handedness, room right is -Y.
        assert abs(u-(0.5-y/1440)) < 0.00001
        assert abs(v-(0.25+(x-40)/(720 if x >= 40 else 3600))) < 0.00001
    assert (origin("Rear") - Gf.Vec3d(-860, 0, 0)).GetLength() < 0.001
    # A front-first fade on a backwards or overlapping bay can look fine
    # at both endpoints. Check the actual three banks in stage coordinates.
    for bank, center in [("Front", 340), ("Middle", -140), ("Back", -620)]:
        for prefix in ("Left", "Right", "Vault"):
            node = stage.GetPrimAtPath("/Cinema/" + prefix + bank)
            depth = [cache.GetLocalToWorldTransform(node).Transform(Gf.Vec3d(p))[0]
                     for p in UsdGeom.Mesh(node).GetPointsAttr().Get()]
            assert abs(min(depth) - (center - 240)) < 0.01
            assert abs(max(depth) - (center + 240)) < 0.01
    wings = stage.GetPrimAtPath("/Cinema/Wings")
    transform = cache.GetLocalToWorldTransform(wings)
    for point in UsdGeom.Mesh(wings).GetPointsAttr().Get():
        x, y, z = transform.Transform(Gf.Vec3d(point))
        assert 520 < x < 580 and 545 < abs(y) < 690 and -224 < z < 700
    check_aisles(meshes, cache)
    print(seat, "eye cm:", eye, "gap center:", origin("Row2"), "aisle heights verified")

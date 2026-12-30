"""Assemble a single Y-up, meter-scale asset shared by RealityKit and Unreal."""
from pathlib import Path
import sys
from math import cos, sin, pi

import numpy as np
from pxr import Usd, UsdGeom, UsdShade, Sdf, Vt

folder = Path(sys.argv[sys.argv.index('--')+1]).resolve()
name = "AsterCinema"
stage = Usd.Stage.CreateNew(str(folder/(name+".usdc")))
UsdGeom.SetStageUpAxis(stage, UsdGeom.Tokens.y)
UsdGeom.SetStageMetersPerUnit(stage, 1.0)
root = UsdGeom.Xform.Define(stage, "/Aster")
stage.SetDefaultPrim(root.GetPrim())
looks = UsdGeom.Scope.Define(stage, "/Aster/Looks")
types = Sdf.ValueTypeNames
surfaces = {}


def material(key):
    if key in surfaces:
        return surfaces[key]
    base = "/Aster/Looks/"+key
    mat = UsdShade.Material.Define(stage, base)
    surface = UsdShade.Shader.Define(stage, base+"/Surface")
    surface.CreateIdAttr("UsdPreviewSurface")
    surface.CreateInput("roughness", types.Float).Set(1)
    st = UsdShade.Shader.Define(stage, base+"/UV")
    st.CreateIdAttr("UsdPrimvarReader_float2")
    st.CreateInput("varname", types.String).Set("st")
    tex = UsdShade.Shader.Define(stage, base+"/Lightmap")
    tex.CreateIdAttr("UsdUVTexture")
    tex.CreateInput("file", types.Asset).Set(Sdf.AssetPath(key+".png"))
    tex.CreateInput("sourceColorSpace", types.Token).Set("sRGB")
    tex.CreateInput("st", types.Float2).ConnectToSource(st.CreateOutput("result", types.Float2))
    rgb = tex.CreateOutput("rgb", types.Float3)
    # The Unreal stage uses the emission channel. RealityKit takes the same
    # texture from base color and applies the live, dimmable unlit material.
    for channel in ["diffuseColor", "emissiveColor"]:
        surface.CreateInput(channel, types.Color3f).ConnectToSource(rgb)
    mat.CreateSurfaceOutput().ConnectToSource(surface.CreateOutput("surface", types.Token))
    surfaces[key] = mat
    return mat


triangle_budget = 0


def write(part, key, pts, indices, st, offset):
    global triangle_budget
    geo = UsdGeom.Mesh.Define(stage, "/Aster/"+part)
    count = len(indices)//3
    triangle_budget += count
    points = Vt.Vec3fArray.FromNumpy(np.ascontiguousarray(pts[:, [0, 2, 1]] * (1, 1, -1), dtype=np.float32))
    geo.CreatePointsAttr(points)
    geo.CreateExtentAttr(UsdGeom.PointBased.ComputeExtent(points))
    geo.CreateFaceVertexCountsAttr(Vt.IntArray(count, 3))
    geo.CreateFaceVertexIndicesAttr(Vt.IntArray.FromNumpy(np.ascontiguousarray(indices, dtype=np.int32)))
    geo.CreateSubdivisionSchemeAttr(UsdGeom.Tokens.none)
    if st is not None:
        uv = UsdGeom.PrimvarsAPI(geo).CreatePrimvar("st", types.TexCoord2fArray, UsdGeom.Tokens.faceVarying)
        uv.Set(Vt.Vec2fArray.FromNumpy(np.ascontiguousarray(st, dtype=np.float32)))
    UsdShade.MaterialBindingAPI.Apply(geo.GetPrim()).Bind(material(key))
    geo.AddTranslateOp().Set(offset)


def section(part, key, origins, offset, yaw=0):
    with np.load(folder/(key+".npz")) as data:
        points, indices, st = data["vertex"], data["index"], data["st"]
    rotation = np.array([(cos(yaw), sin(yaw), 0), (-sin(yaw), cos(yaw), 0), (0, 0, 1)])
    # Concatenate bays by visible section to avoid a draw per individual chair.
    rotated = np.einsum("ij,jk->ik", points, rotation)
    combined = np.concatenate([rotated + xyz for xyz in origins])
    if not np.isfinite(combined).all() or np.abs(combined).max() > 10:
        raise ValueError("Invalid auditorium bounds")
    triangles = np.concatenate([indices+i*len(points) for i in range(len(origins))])
    if key in ("Stage", "Ceiling"):
        combined[:, 2] *= 9.24 / 5.5
    write(part, key, combined, triangles, np.tile(st, (len(origins), 1)), offset)


# Origin: front-row eye, looking along -Z. The camera and the occupied
# row move; the screen wall and all other tiers stay fixed in the theater.
base = (0, -2.24, 1.4)
xs = [2.4*(i-2.5) for i in range(6)]
section("Proscenium", "Stage", [(x, 7.2, 0) for x in xs], base)
section("Wings", "Wings", [(0, 7.2, 0)], base)
section("Rear", "Booth", [(0, 0, 0)], (0, 0, 8.6), pi)
section("Landings", "Landings", [(0, 0, 0)], (0, 0, 0))
section("Aisles", "Aisles", [(0, -1.6*i, -1.36+0.34*i) for i in range(5)], (0, 0, 0))
# Separately dimmable circuits. Keep shared lightmaps and the original
# vertex coordinates. +Y is the screen end before conversion to Y-up.
for bank, y in [("Front", 4.8), ("Middle", 0), ("Back", -4.8)]:
    section("Left"+bank, "Bay", [(-7.2, y, 0)], base, pi/2)
    section("Right"+bank, "Bay", [(7.2, y, 0)], base, -pi/2)
    section("Vault"+bank, "Ceiling", [(x, y+dy, 5.5) for x in xs for dy in (-1.2, 1.2)], base)
# Collapse the coplanar bake tiles into two quads, keeping the UV break
# below the front row. The room and video reflection share these four faces.
write("Apron", "Graphite", np.array([(x, y, 0) for y in (-8.6, 0.4, 5.8) for x in (-7.2, 7.2)]),
      [0, 1, 3, 0, 3, 2, 2, 3, 5, 2, 5, 4],
      [(0, 0), (1, 0), (1, 0.25), (0, 0), (1, 0.25), (0, 0.25),
       (0, 0.25), (1, 0.25), (1, 1), (0, 0.25), (1, 1), (0, 1)], (0, -2.24, 0))
for i in range(5):
    at = (0, -1.36+0.34*i, 1.6*i)
    section("Row"+str(i), "Chaise", [(j*1.07, 0, 0) for j in range(-4, 5) if j or i != 2], at)
    section("Tread"+str(i), "Loge" if i == 2 else "Tread", [(0, 0, 0)], at)
assert triangle_budget < 250_000
stage.GetRootLayer().Save()
package = folder/(name+".usdz")
with Usd.ZipFileWriter.CreateNew(str(package)) as writer:
    for entry in [name+".usdc"]+[key+".png" for key in surfaces]:
        if writer.AddFile(str(folder/entry), entry) != entry:
            raise RuntimeError("Failed to package "+entry)
print("AsterCinema:", triangle_budget, "triangles;", len(surfaces), "materials;", package.stat().st_size, "bytes")

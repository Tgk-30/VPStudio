"""Execute once inside the AsterCinema Unreal editor project, not at app startup."""
from math import atan2, degrees
from pathlib import Path

import unreal

PROJECT = Path(__file__).resolve().parents[2]
MAP = "/Game/AsterCinema"
SEATS = {"Front": 0, "Close": 1, "Balanced": 2, "Back": 4}


def create_level():
    project_file = Path(unreal.Paths.convert_relative_path_to_full(unreal.Paths.get_project_file_path()))
    if project_file.resolve() != PROJECT / "AsterCinema.uproject":
        raise RuntimeError("Open the AsterCinema project first.")
    layer = PROJECT / "AsterCinema.usda"
    package = PROJECT.parents[1] / "VPStudio/Resources/Environments/AsterCinema.usdz"
    if not layer.is_file() or not package.is_file():
        raise FileNotFoundError("Keep the stage and the VPStudio package together in this checkout.")
    if (PROJECT / "Content/AsterCinema.umap").exists() or unreal.EditorAssetLibrary.does_asset_exist(MAP):
        raise FileExistsError("Open the existing AsterCinema level. This script will not replace it.")
    if unreal.EditorLoadingAndSavingUtils.get_dirty_map_packages():
        raise RuntimeError("Save your open maps first.")

    levels = unreal.get_editor_subsystem(unreal.LevelEditorSubsystem)
    actors = unreal.get_editor_subsystem(unreal.EditorActorSubsystem)
    if not hasattr(unreal.UsdStageActor, "set_root_layer"):
        raise RuntimeError("Enable the USD Importer plugin with USD Stage support.")
    if not levels.new_level(MAP):
        raise RuntimeError("Could not create " + MAP)
    stage = actors.spawn_actor_from_class(unreal.UsdStageActor, unreal.Vector())
    stage.set_actor_label("Aster | VPStudio auditorium")
    stage.set_root_layer(layer.as_posix())

    # No movie quad in the asset. The datum marks the optical center only.
    center = unreal.Vector(520, 0, 280)
    marker = actors.spawn_actor_from_class(unreal.TargetPoint, center)
    marker.set_actor_label("Picture center | VPStudio supplies the picture")
    for name, tier in SEATS.items():
        eye = unreal.Vector(-160 * tier, 0, 34 * tier)
        pitch = degrees(atan2(center.z - eye.z, center.x - eye.x))
        facing = unreal.Rotator(pitch=pitch, yaw=0, roll=0)
        camera = actors.spawn_actor_from_class(unreal.CameraActor, eye, facing)
        camera.set_actor_label("Seat | " + name)
        lens = camera.get_component_by_class(unreal.CameraComponent)
        lens.set_editor_property("constrain_aspect_ratio", False)
        lens.set_editor_property("field_of_view", 115.0 if tier == 0 else 98.0)
        if name == "Balanced":
            unreal.get_editor_subsystem(unreal.UnrealEditorSubsystem).set_level_viewport_camera_info(eye, facing)
    if not levels.save_current_level():
        raise RuntimeError("Could not save " + MAP)
    unreal.log("Aster Cinema: pilot a Seat camera and select the matching Seat variant on /Cinema.")


if __name__ == "__main__":
    create_level()

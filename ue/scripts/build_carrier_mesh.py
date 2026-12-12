"""Duplicate the already imported, material-bound mesh for the wardrobe slot.
The carrier shares the exact skeleton, material instances and morphs with SK_Korinsna.
Its post-process blueprint brings in the retargeter and both IK rigs when equipped.
"""
import json
import os
import sys

import unreal

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from build_context import DEFAULT_CARRIER_PATH as DEFAULT_CARRIER, load_context

EAL = unreal.EditorAssetLibrary

CTX = load_context(__file__)
ROOT = CTX["ref_root"]
RESULT = os.path.join(ROOT, "extract", "ue-carrier-result.txt")

# carrier_path: ship the mesh as a different game part or a path of our own (e.g. /Game/Korinsna/Outfit/SK_PBZ_Yae_Band).
CARRIER = CTX["carrier_path"]
# every carrier path a build has used; the ones that are not this build's are deleted before importing
LEGACY_CARRIERS = (
    DEFAULT_CARRIER,
    "/HuaShira/Characters/Hero/Hero_Hun_FengXueDaoke/Cloth/Hun_FengXueDaoKe_Hair_Band",
)
ASSET_ROOT = CTX["asset_root"]
DEST, NAME = CARRIER.rsplit("/", 1)
SKELETON = ASSET_ROOT + "/SK_Korinsna_Skeleton"
ANIM_BP = ASSET_ROOT + "/ABP_Korinsna_Retarget"
TARGET_MESH = ASSET_ROOT + "/SK_Korinsna"

lines = []


def log(msg):
    lines.append(str(msg))


def main():
    skeleton = EAL.load_asset(SKELETON)
    if skeleton is None:
        raise SystemExit("missing " + SKELETON + " (run import_korinsna_sk.py first)")
    anim_bp = EAL.load_asset(ANIM_BP)
    if anim_bp is None:
        raise SystemExit("missing " + ANIM_BP + " (run build_retarget_assets.py first)")

    # a carrier an earlier build left at another path would ship too and replace that game part
    for stale_path in [p for p in LEGACY_CARRIERS if p != CARRIER and EAL.does_asset_exist(p)]:
        stale = EAL.load_asset(stale_path)
        if stale is not None:
            EAL.delete_loaded_asset(stale)
            unreal.SystemLibrary.collect_garbage()
        if EAL.does_asset_exist(stale_path):
            raise SystemExit("could not delete the stale carrier " + stale_path)
        log("removed the stale carrier at %s" % stale_path)
    if not EAL.does_directory_exist(DEST):
        EAL.make_directory(DEST)

    path = DEST + "/" + NAME
    if EAL.does_asset_exist(path):
        existing = EAL.load_asset(path)
        if existing is not None:
            EAL.delete_loaded_asset(existing)
            unreal.SystemLibrary.collect_garbage()
    if EAL.does_asset_exist(path):
        raise SystemExit("could not clear " + path)

    mesh = EAL.duplicate_asset(TARGET_MESH, path)
    if mesh is None:
        raise SystemExit("carrier duplication failed: " + path)
    log("duplicated " + TARGET_MESH + " to " + path)

    current = mesh.get_editor_property("skeleton")
    log("skeleton = %s" % (current.get_path_name() if current else "None"))
    if current is None or current.get_path_name() != skeleton.get_path_name():
        raise SystemExit("carrier mesh did not pick up %s" % skeleton.get_path_name())

    slot_materials = mesh.get_editor_property("materials")
    if not slot_materials or any(m.get_editor_property("material_interface") is None for m in slot_materials):
        raise SystemExit("carrier is missing material bindings")

    generated = anim_bp.generated_class()
    if generated is None:
        raise SystemExit("anim blueprint has no generated class")
    mesh.set_editor_property("post_process_anim_blueprint", generated)
    log("post process anim blueprint = %s" % generated.get_path_name())

    EAL.save_loaded_asset(mesh, False)

    result = {
        "asset": path,
        "mesh": mesh.get_path_name(),
        "skeleton": skeleton.get_path_name(),
        "anim_blueprint": generated.get_path_name(),
        "slots": len(slot_materials),
        "bones": None,
    }
    subsystem = unreal.get_editor_subsystem(unreal.EditorActorSubsystem)
    actor = subsystem.spawn_actor_from_class(unreal.SkeletalMeshActor, unreal.Vector(0, 0, 0))
    comp = actor.skeletal_mesh_component
    comp.set_skeletal_mesh_asset(mesh)
    result["bones"] = comp.get_num_bones()
    if CTX["morphs"]:
        result["morphs"] = list(mesh.get_all_morph_target_names())
        if not set(CTX["morphs"]).issubset(result["morphs"]):
            raise RuntimeError("Carrier morph mismatch: " + repr(result["morphs"]))
    subsystem.destroy_actor(actor)
    log("bones = %s" % result["bones"])

    with open(RESULT.replace(".txt", ".json"), "w", encoding="utf-8") as fh:
        json.dump(result, fh, indent=1)


try:
    main()
finally:
    with open(RESULT, "w", encoding="utf-8") as fh:
        fh.write("\n".join(lines))

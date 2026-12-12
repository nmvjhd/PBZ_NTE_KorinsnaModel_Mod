"""Import the character's textures and build its material instances, bound at cook time.

The host game only ships shaders for its own materials, so the mod never creates materials: each slot gets
an instance of one of the game's material instances (`<asset root>/Own/MI_Own_NN`) carrying our textures.
Nothing of the game's is overwritten.

Every parameter on the hero's master materials (`MA_Character`, `MAI_*`) is sampled through a **virtual
texture**. A plain texture bound to a VT sampler silently falls back to the placeholder map (black face,
muddy cloth), so every texture is imported as a VT.

The layout (build.json "materials" -> the skill's layouts/<name>.json) lists one entry per slot:
  "parent"          the game's material instance
  "layers"          that instance's material layer count (see layered_stand_in)
  "textures"        {"BC", "ARM", "N"} -> tga, imported as Own/T_Own_NN_<key>
  "extra_textures"  optional {parameter: {"tga", "kind"}}
Mesh sections are matched to slots by the NN in the material name they were imported with
("<Prefix>_NN_<name>").
"""
import json
import os
import re
import sys
import time

import unreal

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from build_context import load_context

STARTED_AT = time.time()

AT = unreal.AssetToolsHelpers.get_asset_tools()
EAL = unreal.EditorAssetLibrary
MEL = unreal.MaterialEditingLibrary

CTX = load_context(__file__)
TEX_DIR = os.path.join(CTX["ref_root"], "KorinsnaModel", "textures").replace("\\", "/")
ASSET_ROOT = CTX["asset_root"]
OWN_DIR = ASSET_ROOT + "/Own"
RESULT = os.path.join(CTX["ref_root"], "extract", "ue-buildassets-result.txt")
PARAMETERS = {"BC": "Albedo", "ARM": "Mix", "N": "Normal"}
KIND = {"BC": "albedo", "ARM": "mask", "N": "normal"}
LAYER_PARAMETER = unreal.MaterialParameterAssociation.LAYER_PARAMETER
GLOBAL_PARAMETER = unreal.MaterialParameterAssociation.GLOBAL_PARAMETER


def load_layout(path):
    if not path:
        raise SystemExit("no material layout: set build.json \"materials\"")
    with open(path, encoding="utf-8") as handle:
        slots = json.load(handle)["slots"]
    for index, slot in enumerate(slots):
        if sorted(slot.get("textures", {})) != ["ARM", "BC", "N"] or not slot.get("parent"):
            raise SystemExit("material layout %s: slot %d needs a parent and BC/ARM/N textures" % (path, index))
        if not isinstance(slot.get("layers"), int) or not 1 <= slot["layers"] <= 8:
            raise SystemExit("material layout %s: slot %d layers must be 1..8" % (path, index))
        for name, spec in slot.get("extra_textures", {}).items():
            if "tga" not in spec or spec.get("kind") not in KIND.values():
                raise SystemExit("material layout %s: slot %d extra_textures[%s] needs tga and kind"
                                 % (path, index, name))
    if not slots:
        raise SystemExit("material layout %s: no slots" % path)
    return slots


def log(msg):
    with open(RESULT, "a", encoding="utf-8") as fh:
        fh.write(str(msg) + "\n")


def ensure_dir(path):
    if not EAL.does_directory_exist(path):
        EAL.make_directory(path)


def delete_if_exists(path):
    if EAL.does_asset_exist(path):
        EAL.delete_asset(path)


def configure(tex, kind):
    """Match the way the host material samples this channel."""
    srgb, compression = {
        "albedo": (True, unreal.TextureCompressionSettings.TC_DEFAULT),
        "normal": (False, unreal.TextureCompressionSettings.TC_NORMALMAP),
        "mask": (False, unreal.TextureCompressionSettings.TC_DEFAULT),
    }[kind]
    tex.set_editor_property("srgb", srgb)
    tex.set_editor_property("compression_settings", compression)
    tex.set_editor_property("virtual_texture_streaming", True)
    tex.set_editor_property("mip_gen_settings", unreal.TextureMipGenSettings.TMGS_SIMPLE_AVERAGE)


def import_texture(name, tga, kind):
    ensure_dir(OWN_DIR)
    dest = "%s/%s" % (OWN_DIR, name)
    if CTX["changed_textures"] is not None and tga + ".tga" not in CTX["changed_textures"]:
        tex = EAL.load_asset(dest)
        if tex is None:
            raise SystemExit("Missing snapshot texture: " + dest)
        return tex
    delete_if_exists(dest)
    task = unreal.AssetImportTask()
    task.set_editor_property("filename", "%s/%s.tga" % (TEX_DIR, tga))
    task.set_editor_property("destination_path", OWN_DIR)
    task.set_editor_property("destination_name", name)
    task.set_editor_property("automated", True)
    task.set_editor_property("replace_existing", True)
    task.set_editor_property("save", False)
    AT.import_asset_tasks([task])
    tex = EAL.load_asset(dest)
    if tex is None:
        raise SystemExit("texture import failed: %s <- %s" % (dest, tga))
    configure(tex, kind)
    EAL.save_loaded_asset(tex, False)
    log("texture %-7s %s <- %s" % (kind, dest, tga))
    return tex


STAND_INS = {}   # game instance path -> (layers, stand-in) built this run; several slots may share one parent


def stand_in(path, layers):
    """The stand-in at `path`, built once; slots sharing a parent must agree on its layer count."""
    if path not in STAND_INS:
        STAND_INS[path] = (layers, layered_stand_in(path, layers))
    if STAND_INS[path][0] != layers:
        raise SystemExit("slots sharing %s must agree on its layers" % path)
    return STAND_INS[path][1]


def layered_stand_in(path, count):
    """A material at a game instance's path that only carries `count` empty material layers.

    Staging drops it, so in game the child's parent is the game's own instance and its shader is used.
    A cooked child looks a layer parameter up in itself and then, through its cached ParentLayerIndexRemap,
    in its parent. The remap has one entry per layer of the parent the child was authored against; against a
    parent without layers it is empty, and every layer parameter the child does not override falls back to
    the shader's default instead of the game instance's value."""
    folder, name = path.rsplit("/", 1)
    ensure_dir(folder)
    delete_if_exists(path)
    material = AT.create_asset(name, folder, unreal.Material, unreal.MaterialFactoryNew())
    if material is None:
        raise SystemExit("could not create the stand-in at %s" % path)
    material.set_editor_property("use_material_attributes", True)
    node = MEL.create_material_expression(material, unreal.MaterialExpressionMaterialAttributeLayers, -420, 0)
    guids = ["00000002000000000000000000000000"] + ["50425A000000000000000000%08X" % i for i in range(1, count)]
    layers = node.get_editor_property("default_layers")
    layers.import_text(
        "(EditorOnly=(LayerStates=(%s),LayerNames=(%s),RestrictToLayerRelatives=(%s),RestrictToBlendRelatives=(%s),"
        "LayerGuids=(%s),LayerLinkStates=(%s)),Layers=(%s),Blends=(%s))" % (
            ",".join(["True"] * count), ",".join('"Layer%d"' % i for i in range(count)),
            ",".join(["False"] * count), ",".join(["False"] * (count - 1)), ",".join(guids),
            ",".join(["NotFromParent"] * count), ",".join(["None"] * count), ",".join(["None"] * (count - 1))))
    node.set_editor_property("default_layers", layers)
    MEL.connect_material_property(node, "", unreal.MaterialProperty.MP_MATERIAL_ATTRIBUTES)
    MEL.recompile_material(material)
    stored = node.get_editor_property("default_layers")
    log("layered stand-in %s: %s" % (path, stored.export_text()))
    if len(stored.get_editor_property("layers")) != count:
        raise SystemExit("layered stand-in %s does not hold %d layers" % (path, count))
    EAL.save_loaded_asset(material, False)
    return material


def build_instance(index, slot, scalars):
    """Own/MI_Own_NN: our textures as layer parameters of the game's instance. Returns its path."""
    textures = {PARAMETERS[key]: import_texture("T_Own_%02d_%s" % (index, key), slot["textures"][key], KIND[key])
                for key in ("BC", "ARM", "N")}
    for name, spec in slot.get("extra_textures", {}).items():
        textures[name] = import_texture("T_Own_%02d_%s" % (index, name), spec["tga"], spec["kind"])

    name = "MI_Own_%02d" % index
    path = "%s/%s" % (OWN_DIR, name)
    delete_if_exists(path)
    child = AT.create_asset(name, OWN_DIR, unreal.MaterialInstanceConstant,
                            unreal.MaterialInstanceConstantFactoryNew())
    MEL.set_material_instance_parent(child, stand_in(slot["parent"], slot["layers"]))
    # the setters' return values are not success flags, so what was stored is read back below
    for parameter, texture in textures.items():
        MEL.set_material_instance_texture_parameter_value(child, parameter, texture, LAYER_PARAMETER)
    # written under both associations: the parents mix layer and global scalars, and a name the shader does
    # not use is ignored
    for parameter, number in scalars.items():
        for association in (LAYER_PARAMETER, GLOBAL_PARAMETER):
            MEL.set_material_instance_scalar_parameter_value(child, parameter, number, association)
    MEL.update_material_instance(child)

    def stored(prop):
        return {str(v.get_editor_property("parameter_info").get_editor_property("name")):
                v.get_editor_property("parameter_value") for v in child.get_editor_property(prop)}

    have = stored("texture_parameter_values")
    for parameter, texture in textures.items():
        if have.get(parameter) is None or have[parameter].get_path_name() != texture.get_path_name():
            raise SystemExit("own slot %d: parameter %s was not stored" % (index, parameter))
    lost = set(scalars) - set(stored("scalar_parameter_values"))
    if lost:
        raise SystemExit("own slot %d: scalars were not stored: %s" % (index, sorted(lost)))
    EAL.save_loaded_asset(child, False)
    log("own instance %s (parent stand-in %s)" % (path, slot["parent"]))
    return path


open(RESULT, "w").close()
slots = load_layout(CTX["material_layout"])
unknown = [key for key in CTX["material_scalars"] if int(key) >= len(slots)]
if unknown:
    raise SystemExit("material_scalars name slots the layout does not have: %s" % unknown)
instances = [build_instance(index, slot, CTX["material_scalars"].get(str(index), {}))
             for index, slot in enumerate(slots)]

# The body is a standalone asset with its own skeleton (built by import_korinsna_sk.py). Its sections keep
# the order the FBX import gave them, so each one is matched to its slot by number, not by position.
MESH = ASSET_ROOT + "/SK_Korinsna"
mesh = EAL.load_asset(MESH)
if mesh is None:
    raise SystemExit("missing %s - run import_korinsna_sk.py first" % MESH)
materials = []
for entry in mesh.get_editor_property("materials"):
    imported = str(entry.get_editor_property("imported_material_slot_name"))
    match = re.search(r"^[A-Za-z][A-Za-z0-9]*_(\d\d)_", imported)
    if match is None or int(match.group(1)) >= len(instances):
        raise SystemExit("unexpected material slot on the mesh: %s" % imported)
    path = instances[int(match.group(1))]
    entry.set_editor_property("material_interface", EAL.load_asset(path))
    materials.append(entry)
    log("slot %s -> %s" % (imported, path))
mesh.set_editor_property("materials", materials)
EAL.save_loaded_asset(mesh, False)

# The mesh the game renders is NOT this one: `build_carrier_mesh.py` imports the same FBX at the carrier
# path (PBZ_CARRIER_PATH) and carries its own copy of the slot list. A slot change here only reaches the
# game after that copy is rebuilt, and forgetting it is invisible in every log.
carrier_root, carrier_rest = CTX["carrier_path"].strip("/").split("/", 1)
carrier = os.path.join(unreal.Paths.project_dir(),
                       *(["Content"] if carrier_root == "Game" else ["Plugins", carrier_root, "Content"]),
                       *(carrier_rest + ".uasset").split("/"))
if os.path.exists(carrier) and os.path.getmtime(carrier) < STARTED_AT:
    log("WARNING carrier %s is older than this run - run build_carrier_mesh.py before cooking, "
        "otherwise the game keeps the previous slot assignment" % carrier)
    print("WARNING: rebuild the carrier mesh (build_carrier_mesh.py) before cooking")
log("done")

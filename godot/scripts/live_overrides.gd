class_name LiveOverrides
extends RefCounted
## Everything the F8 window replaces is stored in res://overrides (= FNVGodot\godot\overrides) and is
## applied to every model as it is instanced (also models from the cache), and to the live scene
## right after a change. Deleting the file reverts it.
##   overrides/textures/<game path>.png              texture replacement
##   overrides/materials/<diffuse path>.tres         material replacement
##   overrides/meshes/<model path>.scn|.tscn         model replacement (bypasses the model cache)
##   overrides/shaders/<file>                        replacement for a renderer shader
##   overrides/shaders/custom/<Class>.gdshader       Godot port of a game shader class we don't port
##   overrides/shader_catalog.json                   every game shader class seen so far

const OV := "res://overrides/"
const TEX_EXTS := ["png", "jpg", "jpeg", "webp", "tga", "dds"]

static var _tex := {}   # game texture key -> override Texture2D (or null)
static var _mat := {}   # diffuse key -> override Material (or null)


static func rel(key: String) -> String:
	return key.replace("\\", "/")


static func texture_file(key: String) -> String:
	var stem := OV + rel(key).get_basename()
	for e in TEX_EXTS:
		if FileAccess.file_exists(stem + "." + e): return stem + "." + e
	return ""


static func material_file(diffuse_key: String) -> String:
	return OV + "materials/" + rel(diffuse_key).get_basename() + ".tres"


static func mesh_files(model_path: String) -> PackedStringArray:
	var k := FNVFileSystem.normalize(model_path)
	if not k.begins_with("meshes\\"): k = "meshes\\" + k
	var stem := OV + rel(k).get_basename()
	return PackedStringArray([stem + ".scn", stem + ".tscn"])


static func override_texture(key: String) -> Texture2D:
	if not _tex.has(key):
		var f := texture_file(key)
		var t: Texture2D = null
		if f != "":
			var img := Image.load_from_file(ProjectSettings.globalize_path(f))
			if img:
				img.generate_mipmaps()
				t = ImageTexture.create_from_image(img)
				t.set_meta("fnv_key", key)
		_tex[key] = t
	return _tex[key]


static func override_material(diffuse_key: String) -> Material:
	if not _mat.has(diffuse_key):
		var f := material_file(diffuse_key)
		_mat[diffuse_key] = load(f) as Material if FileAccess.file_exists(f) else null
	return _mat[diffuse_key]


static func forget(key: String) -> void:
	_tex.erase(key); _mat.erase(key)


## Texture slots of a material: [[property or uniform name, Texture2D], ...]
static func texture_slots(m: Material) -> Array:
	var out := []
	if m is BaseMaterial3D:
		for p in ["albedo_texture", "normal_texture", "emission_texture", "roughness_texture", "metallic_texture"]:
			var t = m.get(p)
			if t: out.append([p, t])
	elif m is ShaderMaterial and (m as ShaderMaterial).shader:
		for u in (m as ShaderMaterial).shader.get_shader_uniform_list():
			var t = (m as ShaderMaterial).get_shader_parameter(u.name)
			if t is Texture2D: out.append([u.name, t])
	return out


static func _set_slot(m: Material, slot: String, t: Texture2D) -> void:
	if m is BaseMaterial3D: m.set(slot, t)
	else: (m as ShaderMaterial).set_shader_parameter(slot, t)


## Applies every saved override below `n` (materials, textures, custom shader ports).
static func apply_all(n: Node) -> void:
	for mi: MeshInstance3D in n.find_children("*", "MeshInstance3D", true, false):
		if mi.mesh == null: continue
		for si in mi.mesh.get_surface_count():
			var m := mi.get_active_material(si)
			if m == null: continue
			var dk := String(m.get_meta("fnv_diffuse", ""))
			if dk != "":
				var om := override_material(dk)
				if om and m != om:
					if not om.has_meta("fnv_diffuse"): om.set_meta("fnv_diffuse", dk)
					mi.set_surface_override_material(si, om)
					m = om
			for slot in texture_slots(m):
				var t: Texture2D = slot[1]
				var k := String(t.get_meta("fnv_key", ""))
				if k == "": continue
				var ot := override_texture(k)
				if ot and ot != t:
					if not m.has_meta("fnv_orig_" + slot[0]): m.set_meta("fnv_orig_" + slot[0], t)
					_set_slot(m, slot[0], ot)
	ShaderEditorWindow.apply_custom(n)

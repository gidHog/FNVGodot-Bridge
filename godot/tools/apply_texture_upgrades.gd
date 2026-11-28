extends SceneTree
## Applies the material upgrade (tools/material_upgrade.py output in godot/overrides/textures) to
## the model cache: every cached texture that now has an override is re-saved from it (mipmapped,
## VRAM-compressed), so already-converted models show the upgraded textures without a rebuild.
## Height (_p) and roughness (_r) maps need no step here: they are attached when models load.
##   Godot --resolution 320x180 --path godot -s res://tools/apply_texture_upgrades.gd -- [--revert]
## --revert: re-saves those cache entries from the game's original textures (after removing overrides).

const DATA := "C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"
const IMG_EXT := ["png", "jpg", "jpeg", "webp", "tga", "dds"]


func _init() -> void:
	await process_frame
	var revert := "--revert" in OS.get_cmdline_user_args()
	var vfs := FNVFileSystem.new(DATA)
	if revert: vfs.override_dir = "res://__none__"   # read the game's originals
	var nif := NifLoader.new(vfs)
	var keys := PackedStringArray()
	_scan("res://overrides/textures", "textures", keys)
	var done := 0; var skipped := 0
	var t0 := Time.get_ticks_msec()
	for key in keys:
		var base := key.get_basename()
		if base.ends_with("_p"): continue   # generated height maps: not used (parallax smeared them)
		# builds the GPU-ready version (mipmaps + BC1/BC3/BC4) once - the renderer then never decodes
		# or compresses an upgraded PNG while you play
		var tex := nif.get_texture(key)
		if tex == null: continue
		if base.ends_with("_r") or base.ends_with("_metal"): continue   # roughness/metalness: loaded by renderer from prebuilt BC4 file
		var fp := ModelCache.ROOT + "/tex/" + key.sha1_text() + ".res"
		if not FileAccess.file_exists(fp): skipped += 1; continue   # never used by a cached model
		tex.set_meta("fnv_key", key)
		ResourceSaver.save(tex, fp, ResourceSaver.FLAG_COMPRESS)
		done += 1
		if done % 500 == 0: print("[apply] %d/%d  (%.1f min)" % [done, keys.size(), (Time.get_ticks_msec() - t0) / 60000.0])
	print("[apply] %d cached textures %s, %d not used by cached models" % [done, "restored" if revert else "upgraded", skipped])
	quit()


## Override images as cache keys: res://overrides/textures/a/b.png -> "textures\a\b.dds"
static func _scan(dir: String, key: String, out: PackedStringArray) -> void:
	var d := DirAccess.open(dir)
	if d == null: return
	for f in d.get_files():
		if f.get_extension().to_lower() in IMG_EXT:
			out.append((key + char(92) + f.get_basename() + ".dds").to_lower())
	for sub in d.get_directories():
		_scan(dir + "/" + sub, key + char(92) + sub, out)

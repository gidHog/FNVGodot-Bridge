class_name SaveShot
extends Node
## Save-game screenshots. FNV stores a small RGB picture in every .fos (shown in the Load/Save
## menus). With Godot as the renderer the game's own capture is wrong (its offscreen render has
## the hidden world), so when the game saves, Godot writes its own frame (without UI) into the
## file's screenshot slot. The menus show the picture of the selected save ("fos:<path>").
## .fos header: "FO3SAVEGAME", u32 headerSize @0B, ..., u32 width @55, u32 height @5A;
## the picture (width*height*3 RGB) follows the header at 0x0F + headerSize.

static var _tex_cache := {}   # path -> [modified time, Texture2D]


static func saves_dir() -> String:
	var docs := OS.get_environment("USERPROFILE") + "/Documents/My Games/FalloutNV/"
	var sub := "Saves/"
	var ini := docs + "Fallout.ini"
	if FileAccess.file_exists(ini):
		for line in FileAccess.get_file_as_string(ini).split("\n"):
			var l := line.strip_edges()
			if l.to_lower().begins_with("slocalsavepath="):
				sub = l.substr(15).strip_edges().replace("\\", "/")
				if not sub.ends_with("/"): sub += "/"
	return docs + sub


static func resolve(path: String) -> String:
	var p := path.replace("\\", "/")
	if not p.to_lower().ends_with(".fos"): p += ".fos"
	if p.is_absolute_path() or p.substr(1, 1) == ":": return p
	return saves_dir() + p.get_file()


static func _header(f: FileAccess) -> Vector3i:   # (width, height, picture offset) or zero
	if f.get_length() < 0x60: return Vector3i.ZERO
	f.seek(0)
	if f.get_buffer(11).get_string_from_ascii() != "FO3SAVEGAME": return Vector3i.ZERO
	f.seek(0x0B); var hs := f.get_32()
	f.seek(0x55); var w := f.get_32()
	f.seek(0x5A); var h := f.get_32()
	if w == 0 or h == 0 or w > 4096 or h > 4096: return Vector3i.ZERO
	var off := 0x0F + hs
	if f.get_length() < off + w * h * 3: return Vector3i.ZERO
	return Vector3i(w, h, off)


## The menu picture of a save (cached until the file changes).
static func texture_for(path: String) -> Texture2D:
	var p := resolve(path)
	if not FileAccess.file_exists(p): return null
	var mt := FileAccess.get_modified_time(p)
	if _tex_cache.has(p) and _tex_cache[p][0] == mt: return _tex_cache[p][1]
	var f := FileAccess.open(p, FileAccess.READ)
	if f == null: return null
	var hd := _header(f)
	if hd == Vector3i.ZERO: return null
	f.seek(hd.z)
	var img := Image.create_from_data(hd.x, hd.y, false, Image.FORMAT_RGB8, f.get_buffer(hd.x * hd.y * 3))
	var t := ImageTexture.create_from_image(img)
	_tex_cache[p] = [mt, t]
	return t


## Called when the game saved: capture the world without UI and write it into the save.
func on_game_saved(path: String) -> void:
	var p := resolve(path)
	var img := await _capture_world()
	if img == null: return
	# the game may still be writing: wait until the file exists and its size is stable
	var last := -1
	for attempt in 40:
		await get_tree().create_timer(0.5).timeout
		if not FileAccess.file_exists(p): continue
		var f := FileAccess.open(p, FileAccess.READ)
		if f == null: continue
		var size := f.get_length()
		f = null
		if size != last: last = size; continue
		if _write(p, img): print("[save] screenshot written: ", p)
		return
	push_warning("[save] could not write screenshot into " + p)


func _capture_world() -> Image:
	var hidden: Array[CanvasLayer] = []
	for c in get_tree().root.find_children("*", "CanvasLayer", true, false):
		var cl := c as CanvasLayer
		if cl.layer >= 10 and cl.visible:   # UI (TileUI, HUD, overlays); first person (5) stays
			cl.visible = false
			hidden.append(cl)
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	for cl in hidden: cl.visible = true
	return img


func _write(p: String, img: Image) -> bool:
	var f := FileAccess.open(p, FileAccess.READ_WRITE)
	if f == null: return false
	var hd := _header(f)
	if hd == Vector3i.ZERO: return false
	# crop to the picture's aspect (centered), then scale
	var aspect := float(hd.x) / float(hd.y)
	var sz := img.get_size()
	var cw := mini(sz.x, int(round(sz.y * aspect)))
	var ch := mini(sz.y, int(round(cw / aspect)))
	var shot := img.get_region(Rect2i((sz.x - cw) / 2, (sz.y - ch) / 2, cw, ch))
	shot.convert(Image.FORMAT_RGB8)
	shot.resize(hd.x, hd.y, Image.INTERPOLATE_LANCZOS)
	var data := shot.get_data()
	if data.size() != hd.x * hd.y * 3: return false
	f.seek(hd.z)
	f.store_buffer(data)
	f.close()
	_tex_cache.erase(p)
	return true

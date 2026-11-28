extends SceneTree
## Scene cacher: converts game models into Godot's model cache ahead of time, so nothing has to be
## converted while playing (first-time conversions are what makes objects pop/flicker in).
##
##   Godot --resolution 320x180 --path godot -s res://tools/scene_cache.gd -- [--placed-only] [--limit N]
## Not --headless: textures are compressed on the GPU; headless falls back to the CPU (~25x slower).
##
## Order: models of placed world objects first (statics, trees, collections from the ESM/ESPs),
## then every other mesh: archives (vanilla + DLC + mod BSAs) and loose Data\meshes (mods).
## Resumable: models already in the cache are skipped, so an interrupted run continues where it
## stopped and later runs only convert what is new (e.g. after installing mods).
## Output: %APPDATA%\Godot\app_userdata\FNV Godot Renderer\fnv_cache (models + textures).

const DATA := "C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"
# folders that are never drawn as models (LOD is baked separately, markers are editor-only)
const SKIP := ["\\lod\\", "\\markers\\", "skeleton", "\\animations\\", "\\_1stperson\\idleanims"]


func _init() -> void:
	var a := OS.get_cmdline_user_args()
	var placed_only := "--placed-only" in a
	var limit := int(a[a.find("--limit") + 1]) if "--limit" in a else 0
	var t0 := Time.get_ticks_msec()
	var vfs := FNVFileSystem.new(DATA)
	var nif := NifLoader.new(vfs)
	var mc := ModelCache.new(DATA, nif)
	root.add_child(mc)   # starts the cache's converter thread

	# 1. models of placed objects (what the world is made of)
	var esm := EsmIndex.new(vfs); esm._build()
	var order: Array[String] = []
	var seen := {}
	for base in esm._bases.keys():
		var m: String = esm.base_model(base)[0]
		if m != "": _add(ModelCache.key_of(m), order, seen)
	var placed := order.size()
	# 2. everything else: archive meshes, then loose mod meshes
	if not placed_only:
		var rest := PackedStringArray()
		for arc in vfs.archives:
			for k in arc.entries:
				if k.begins_with("meshes\\") and k.ends_with(".nif"): rest.append(k)
		_loose(DATA + "/meshes", "meshes", rest)
		rest.sort()
		for k in rest: _add(k, order, seen)
	if limit > 0 and order.size() > limit: order.resize(limit)

	# skip what is already cached (and models replaced by Godot overrides - never cached)
	var todo: Array[String] = []
	var cached := 0; var missing := 0
	for k in order:
		if mc._done.has(k.sha1_text()): cached += 1
		elif not vfs.exists(k): missing += 1   # unused records pointing at meshes that were never shipped
		elif vfs.find_override_variant(k, PackedStringArray(["tscn", "scn"])) == "": todo.append(k)
	print("[cache] %d models (%d placed in the world), %d already cached, %d missing from the data, %d to convert" % [
		order.size(), placed, cached, missing, todo.size()])
	if todo.is_empty():
		print("[cache] nothing to do - the cache is complete")
		quit(); return

	# queue in slices so the progress stays readable and memory flat
	var t1 := Time.get_ticks_msec()
	var next := 0
	var last_print := 0
	while true:
		var done := 0
		for k in todo:
			if mc._done.has(k.sha1_text()): done += 1
		while next < todo.size() and next - done < 256:
			mc.instance(todo[next]); next += 1
		var now := Time.get_ticks_msec()
		if now - last_print > 3000 or done == todo.size():
			last_print = now
			var rate := float(now - t1) / maxf(1.0, done)   # ms per model
			print("[cache] %d/%d converted  (%.0f%%, ~%.1f min left)" % [done, todo.size(), 100.0 * done / todo.size(), rate * (todo.size() - done) / 60000.0])
		if done == todo.size(): break
		await process_frame
		mc.forget_loaded()   # the script never draws them: don't keep converted scenes in memory

	var failed := 0
	for k in todo:
		var f := FileAccess.open(ModelCache.file_of(k), FileAccess.READ)
		if f == null or f.get_length() == 0: failed += 1
	print("[cache] done in %.1f min: %d converted, %d without drawable geometry (effects, helpers - expected)" % [
		(Time.get_ticks_msec() - t0) / 60000.0, todo.size() - failed, failed])
	quit()


static func _add(k: String, order: Array[String], seen: Dictionary) -> void:
	k = FNVFileSystem.normalize(k)
	if seen.has(k): return
	for s in SKIP:
		if k.contains(s): return
	seen[k] = true
	order.append(k)


## Loose meshes under Data\meshes (mods), as archive-style keys ("meshes\\folder\\file.nif").
static func _loose(dir: String, key: String, out: PackedStringArray) -> void:
	var d := DirAccess.open(dir)
	if d == null: return
	for f in d.get_files():
		if f.to_lower().ends_with(".nif"): out.append((key + char(92) + f).to_lower())
	for sub in d.get_directories():
		_loose(dir + "/" + sub, key + char(92) + sub.to_lower(), out)

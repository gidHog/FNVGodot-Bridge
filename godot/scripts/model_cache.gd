class_name ModelCache
extends Node
## Persistent, background-built model cache.
##   user://fnv_cache/models/<sha1>.scn   converted NIF (PackedScene, binary, compressed)
##   user://fnv_cache/tex/<sha1>.res      textures, stored once and shared by reference
## A dedicated thread (own archive handles, own NifLoader) converts models: first the ones the game
## needs right now, then it "explores" — models in the same folders, then every mesh in the load
## order — so later visits never parse a NIF on the main thread. Overrides bypass the cache.

const VERSION := 26   # 26: NIF vertex colours enabled when present (sRGB->linear), SF_Own_Emit fixed, no destructive per-NIF LOD collapse, waterwaves normal map
const ROOT := "user://fnv_cache"
const PnRemesh := preload("res://scripts/pn_remesher.gd")

var data_dir: String
var main_nif: NifLoader     # main-thread loader: material registries (emittance, uv scroll)
var _thread := Thread.new()
var _mutex := Mutex.new()
var _sem := Semaphore.new()
var _quit := false
var _urgent: Array[String] = []          # needed now
var _explore_dirs: Array[String] = []    # folders to explore next
var _explore_all: PackedStringArray       # every mesh (filled by the thread)
var _explore_pos := 0
var _done := {}                           # key -> true (on disk)
var _loaded := {}                         # key -> PackedScene
var _loading := {}                        # key -> file path (threaded load in flight)
var _seen_dirs := {}
var built := 0
var _worker_nif: NifLoader
var explored_total := 0


func _init(p_data_dir: String, p_main_nif: NifLoader) -> void:
	data_dir = p_data_dir
	main_nif = p_main_nif
	main_nif.async_upgrades = true   # main thread: upgrade maps load in the background
	name = "ModelCache"
	DirAccess.make_dir_recursive_absolute(ROOT + "/models")
	DirAccess.make_dir_recursive_absolute(ROOT + "/tex")
	var vf := ROOT + "/version.txt"
	if not FileAccess.file_exists(vf) or FileAccess.get_file_as_string(vf).strip_edges() != str(VERSION):
		for d in ["/models", "/tex"]:
			for f in DirAccess.get_files_at(ROOT + d): DirAccess.remove_absolute(ROOT + d + "/" + f)
		var fw := FileAccess.open(vf, FileAccess.WRITE); fw.store_string(str(VERSION)); fw.close()
	for f in DirAccess.get_files_at(ROOT + "/models"): _done[f.get_basename()] = true


func _ready() -> void:
	_thread.start(_worker)


func _exit_tree() -> void:
	# Signal only: the worker may be inside a RenderingServer call that syncs with this (main)
	# thread, so joining here would deadlock. The process exit ends the thread; files are
	# written atomically enough (a half-written .scn just fails to load and is rebuilt).
	_quit = true
	if _worker_nif: _worker_nif.texture_saver = Callable()   # the worker may outlive this node at exit
	_sem.post()


static func key_of(model_path: String) -> String:
	var k := FNVFileSystem.normalize(model_path)
	if not k.begins_with("meshes\\"): k = "meshes\\" + k
	return k


static func file_of(key: String) -> String:
	return ROOT + "/models/" + key.sha1_text() + ".scn"


## Returns a new instance if the model is ready, else null (and makes sure it gets built/loaded).
## Models with Godot overrides are built directly (never cached).
func instance(model_path: String) -> Node3D:
	var key := key_of(model_path)
	if main_nif.vfs.find_override_variant(key, PackedStringArray(["tscn", "scn"])) != "":
		return main_nif.instantiate_model(model_path)
	if _loaded.has(key):
		_last_use[key] = Time.get_ticks_msec()
		var ps: PackedScene = _loaded[key]
		return _register(ps.instantiate() as Node3D, key) if ps else null
	var h := key.sha1_text()
	if _done.has(h):
		var fp := file_of(key)
		var fz := FileAccess.open(fp, FileAccess.READ)
		if fz == null or fz.get_length() == 0:
			_loaded[key] = null   # 0-byte marker: the model failed to convert earlier
			return null
		fz = null
		if not _loading.has(key):
			_loading[key] = fp
			ResourceLoader.load_threaded_request(fp, "PackedScene", true)
		return null
	_mutex.lock()
	if not _urgent.has(key): _urgent.append(key)
	var dir := key.get_base_dir()
	if not _seen_dirs.has(dir):
		_seen_dirs[dir] = true
		_explore_dirs.append(dir)
	_mutex.unlock()
	_sem.post()
	return null


## Warm-up: starts loading a model before anything asks for it (cells around the player), so it is
## in memory when its object appears instead of popping in a few frames later. Models that aren't
## converted yet are queued for conversion. Returns true if work was started.
func prefetch(model_path: String) -> bool:
	var key := key_of(model_path)
	if _loaded.has(key) or _loading.has(key): return false
	var h := key.sha1_text()
	if not _done.has(h):
		if not main_nif.vfs.exists(key): return false
		_mutex.lock()
		if not _urgent.has(key): _urgent.append(key)
		_mutex.unlock()
		_sem.post()
		return true
	var fp := file_of(key)
	var fz := FileAccess.open(fp, FileAccess.READ)
	if fz == null or fz.get_length() == 0:
		_loaded[key] = null
		return false
	fz = null
	_loading[key] = fp
	ResourceLoader.load_threaded_request(fp, "PackedScene", true)
	return true


## True when the model was built/loaded and turned out empty or broken (don't wait for it).
func failed(model_path: String) -> bool:
	var key := key_of(model_path)
	return _loaded.has(key) and _loaded[key] == null


## Drops instanced templates so the next instance() reloads (after F8 replace/revert).
func forget_loaded(model_path := "") -> void:
	if model_path == "": _loaded.clear()
	else: _loaded.erase(key_of(model_path))


## Polls threaded loads; call every frame.
var _last_use := {}   # key -> msec of the last instance() (unused models are released)
var _next_evict := 0


func poll() -> void:
	main_nif.poll_upgrades()
	# release models not instanced for 90 s: live objects keep their meshes/textures themselves, so
	# only models of zones you have left are freed (before, every visited zone stayed in VRAM)
	var now := Time.get_ticks_msec()
	if now > _next_evict:
		_next_evict = now + 10000
		for key in _loaded.keys():
			if now - int(_last_use.get(key, 0)) > 90000:
				_loaded.erase(key); _last_use.erase(key)
	for key in _loading.keys():
		var fp: String = _loading[key]
		var st := ResourceLoader.load_threaded_get_status(fp)
		if st == ResourceLoader.THREAD_LOAD_LOADED:
			_loaded[key] = ResourceLoader.load_threaded_get(fp)
			_last_use[key] = Time.get_ticks_msec()
			_loading.erase(key)
		elif st == ResourceLoader.THREAD_LOAD_FAILED or st == ResourceLoader.THREAD_LOAD_INVALID_RESOURCE:
			_loaded[key] = null
			_loading.erase(key)


## Cached materials are separate instances: hook them into the live updaters (day/night, uv scroll).
func _register(n: Node3D, model_key: String = "") -> Node3D:
	if n == null: return null
	ShaderEditorWindow.apply_custom(n)   # Godot shaders written for classes we don't port (F8)
	for mi: MeshInstance3D in n.find_children("*", "MeshInstance3D", true, false):
		var m := mi.mesh.surface_get_material(0) if mi.mesh else null
		if m == null or m.has_meta("fnv_registered"): continue
		m.set_meta("fnv_registered", true)
		# fabric sheen for clothing/armor (added after these models were cached - no rebuild needed)
		if m is ShaderMaterial and m.get_shader_parameter("cloth_sheen") == null:
			var dpl := String(m.get_meta("fnv_diffuse", "")).to_lower()
			if (dpl.contains("armor" + char(92)) or dpl.contains("clothes") or dpl.contains("outfit")) and not (m.get_shader_parameter("env_strength") is float and float(m.get_shader_parameter("env_strength")) > 0.0):
				m.set_shader_parameter("cloth_sheen", 0.35)
		if m is ShaderMaterial:
			var sm := m as ShaderMaterial
			var sh_p := sm.shader.resource_path if sm.shader else ""
			var d_meta := String(sm.get_meta("fnv_diffuse", "")).to_lower()
			var dec_off = sm.get_shader_parameter("decal_offset")
			# Enforce wall-decal & sky-glow render_priority on already-cached .scn models so large
			# corner-building brick decals (AtomicWranglerExt_5) and Strip light-pollution domes
			# never sort in front of closer smoke/dust particles!
			if sh_p.contains("lit_blend") or sh_p.contains("lit_mul"):
				if (dec_off is float and float(dec_off) > 0.0) or d_meta.contains("dcl") or d_meta.contains("decal"):
					sm.render_priority = -10
			elif sh_p.contains("fnv_effect"):
				if d_meta.contains("fxsoftglow") or d_meta.contains("lightpollution") or String(n.name).to_lower().contains("lightpollution"):
					sm.render_priority = -15
			main_nif.apply_material_upgrade(sm)   # upgraded height/roughness/metal maps
		if m is ShaderMaterial and m.get_shader_parameter("use_emittance"):
			main_nif.emittance_materials.append([m])
			m.set_shader_parameter("emittance", main_nif.emittance)
		elif m is StandardMaterial3D:
			if m.has_meta("uv_scroll"): main_nif.scroll_materials.append([m, m.get_meta("uv_scroll")])
			if m.has_meta("emittance_base"):
				var eb: Array = m.get_meta("emittance_base")
				main_nif.emittance_materials.append([m, eb[0], eb[1]])
	EmissiveLights.attach_to_model(n, model_key)
	return n


func status() -> String:
	return "cache: %d built, %d urgent, exploring %d/%d" % [built, _urgent.size(), _explore_pos, explored_total]


# ------------------------------------------------------------------ worker thread
func _worker() -> void:
	var vfs := FNVFileSystem.new(data_dir)       # own archive handles
	var nif := NifLoader.new(vfs)
	_worker_nif = nif
	nif.texture_saver = ModelCache.save_texture   # static: safe even if this node is freed at exit
	var all := PackedStringArray()
	for a in vfs.archives:
		for k in a.entries:
			if k.begins_with("meshes\\") and k.ends_with(".nif") and not ("\\lod\\" in k or "\\markers\\" in k or k.contains("skeleton")):
				all.append(k)
	all.sort()
	_explore_all = all
	explored_total = all.size()
	while not _quit:
		var key := _next_job()
		if key == "":
			_sem.wait()
			continue
		var h := key.sha1_text()
		if _done.has(h) or _quit: continue
		var root := nif.instantiate_model(key)
		if root:
			PnRemesh.remesh_model(root, nif, key)
			add_mesh_lods(root)
			_own(root, root)
			var ps := PackedScene.new()
			if ps.pack(root) == OK:
				ResourceSaver.save(ps, file_of(key), ResourceSaver.FLAG_COMPRESS)
			root.free()
		else:
			# remember failures too, so they aren't retried every session
			var fw := FileAccess.open(file_of(key), FileAccess.WRITE); if fw: fw.close()
		_done[h] = true
		built += 1


func _next_job() -> String:
	_mutex.lock()
	var key := ""
	if not _urgent.is_empty():
		key = _urgent.pop_front()
	elif not _explore_dirs.is_empty() and OS.get_environment("FNV_CACHE_EXPLORE") != "":
		# explore the folder of something the player saw
		var dir: String = _explore_dirs[0]
		for k in _explore_all:
			if k.get_base_dir() == dir and not _done.has(k.sha1_text()):
				key = k; break
		if key == "": _explore_dirs.pop_front()
	_mutex.unlock()
	# Exploring the whole load order constantly uploaded meshes/textures and stalled frames:
	# only explore when explicitly enabled (FNV_CACHE_EXPLORE=1, e.g. for an offline pre-build).
	if key == "" and _explore_pos < _explore_all.size() and OS.get_environment("FNV_CACHE_EXPLORE") != "":
		while _explore_pos < _explore_all.size():
			var k := _explore_all[_explore_pos]; _explore_pos += 1
			if not _done.has(k.sha1_text()): return k
	if key == "" and _explore_dirs.size() > 0 and OS.get_environment("FNV_CACHE_EXPLORE") != "": return _next_job()
	return key


## Automatic detail levels (Godot mesh LOD): only generated on dense single-surface static meshes
## (>= 4500 verts, e.g. large cliff sculptures) and clamped to levels keeping >= 50% of triangles.
## Meshoptimizer's unconstrained collapse tore multi-part FNV vehicles, signs and satellite dishes
## into floating triangle shards at 60-350 m.
static func add_mesh_lods(root: Node) -> void:
	for mi: MeshInstance3D in root.find_children("*", "MeshInstance3D", true, false):
		var am := mi.mesh as ArrayMesh
		if am == null or mi.has_meta("fnv_skinned") or am.get_surface_count() != 1: continue
		var nv := am.surface_get_array_len(0)
		if nv < 4500: continue
		var im := ImporterMesh.new()
		im.add_surface(am.surface_get_primitive_type(0), am.surface_get_arrays(0), [], {},
			am.surface_get_material(0), am.surface_get_name(0), am.surface_get_format(0))
		im.generate_lods(45.0, 60.0, [])
		var lm := im.get_mesh()
		if lm == null: continue
		for k in am.get_meta_list(): lm.set_meta(k, am.get_meta(k))
		mi.mesh = lm


static func _own(n: Node, owner_node: Node) -> void:
	for c in n.get_children():
		c.owner = owner_node
		_own(c, owner_node)


## Textures are saved once and referenced by path from every scene that uses them.
static func save_texture(key: String, tex: Texture2D) -> Texture2D:
	var fp := ROOT + "/tex/" + key.sha1_text() + ".res"
	# no ResourceLoader calls on this thread (they can deadlock with the main thread at shutdown):
	# an existing file has identical content, so just claim its path for the scene references
	if not FileAccess.file_exists(fp):
		ResourceSaver.save(tex, fp, ResourceSaver.FLAG_COMPRESS)
	tex.take_over_path(fp)
	return tex

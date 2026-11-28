class_name LodManager
extends Node3D
## Distant land v2: a quadtree over the whole worldspace, built from the plugins' real LAND data
## (EsmIndex.land_grid: VHGT heights, VNML normals, VCLR colours, BTXT/ATXT/VTXT textures), so
## distant terrain has exactly the shape of the near terrain - no sunken LOD tiles, no seams.
##
## Nodes split by camera distance: 32x32 -> 16x16 -> 8x8 -> 4x4 cells -> single cells.
##   single cells (next to the game's loaded grid): full splatting, the same terrain material as
##     the loaded cells (LandBuilder), so the hand-over is invisible
##   4..32-cell chunks: 33x33 vertices, the game's LOD texture of that level as macro colour plus
##     the chunk's ground texture as tiled detail (fnv_terrain_far.gdshader), skirts against cracks
## Cells the game has loaded (bridge._lands) are skipped - the game's own land is drawn there.
## Built on a worker thread; old nodes stay until their replacements exist (no holes, no pop).
## Distant objects (props, buildings, trees) from the plugins' placed references (EsmIndex.cell_refs),
## per node, batched as one MultiMesh per model:
##   single cells: every static/tree    4-8 cell chunks: Visible-When-Distant objects + trees
##   16-32 cell chunks: Visible-When-Distant objects only (buildings, landmarks) - the game's own rule

const CELL := 4096.0                      # game units per cell
const GRID := 32                          # height-grid segments per cell (33 points)
const SPLIT := {32: 48, 16: 24, 8: 12, 4: 5}   # split 4x4 chunks out to 5 cells (~300 m) into full 8-layer splatted cells
const FAR_SHADER := preload("res://shaders/fnv_terrain_far.gdshader")

var nif: NifLoader
var esm: EsmIndex
var loaded_lands: Dictionary = {}         # bridge._lands (land id -> node): cells the game draws
var model_cache: ModelCache               # converted models (the same meshes the near objects use)
var water_material_fn: Callable           # bridge._water_material(watr_id) -> Material for distant lakes/rivers
var _templates := {}      # model path -> Array [[Mesh, Transform3D local, cast shadow]] ([] = nothing drawable)
var _obj_pending: Array = []   # [node, model, Array[Transform3D], shadows]

var _ws := 0          # worldspace the distant land comes from (the parent for Freeside/Strip)
var _cur_ws := 0      # worldspace the player is in
var _ws_name := ""
var _center := Vector2i(1 << 30, 0)
var _loaded_sig := -1
var _nodes := {}          # key -> MeshInstance3D (or Node3D for buildings)
var _want := {}           # key -> job (current target set)
var _lb: LandBuilder      # terrain materials for the single-cell tier

var _thread := Thread.new()
var _sem := Semaphore.new()
var _mutex := Mutex.new()
var _jobs: Array = []     # [key, size, x, y]
var _results: Array = []  # [key, data dict]
var _pending := {}        # keys queued or building
var _quit := false
var _check_t := 0.0


func _init(p_nif: NifLoader) -> void:
	nif = p_nif
	name = "LOD"


func _ready() -> void:
	_thread.start(_worker)


func _exit_tree() -> void:
	_quit = true
	_sem.post()
	if _thread.is_started():
		_thread.wait_to_finish()


func update(ws_id: int, interior: bool, cam_pos_m: Vector3) -> void:
	if OS.get_environment("FNV_NO_LOD") != "": return  # mock tests (fake terrain heights)
	visible = not interior
	if interior or esm == null or not esm.ready: return
	if ws_id != _cur_ws:
		# a child worldspace (Freeside, the Strip) shows its parent's distant land and objects
		_clear()
		_cur_ws = ws_id
		_ws = esm.lod_source_ws(ws_id)
		_ws_name = esm.worldspace_edid(_ws).to_lower()
		if _ws != ws_id: print("[lod] worldspace %08X uses the distant land of %08X (%s)" % [ws_id, _ws, _ws_name])
		_read_bake()
		if _lb == null: _lb = LandBuilder.new(nif, esm)
	var gx := cam_pos_m.x / FNVSpace.UNITS_TO_METERS
	var gy := -cam_pos_m.z / FNVSpace.UNITS_TO_METERS
	var c := Vector2i(floori(gx / CELL), floori(gy / CELL))
	_check_t -= get_process_delta_time()
	var sig := _loaded_signature() if _check_t <= 0.0 else _loaded_sig
	if _check_t <= 0.0: _check_t = 0.5
	if c != _center or sig != _loaded_sig:
		_center = c
		_loaded_sig = sig
		_refresh()
	_commit_some()


func _loaded_signature() -> int:
	var h := 0
	for k in loaded_lands:
		if loaded_lands[k] != null: h = h ^ (int(k) * 2654435761)
	return h + loaded_lands.size()


func _is_loaded(gx: int, gy: int) -> bool:
	if _cur_ws != _ws:   # child worldspace: its own loaded cells cover the parent's land there
		var cid := esm.land_at(_cur_ws, gx, gy)
		if cid != 0 and loaded_lands.get(cid) != null: return true
	var id := esm.land_at(_ws, gx, gy)
	return id != 0 and loaded_lands.get(id) != null


func _clear() -> void:
	for k in _nodes: if is_instance_valid(_nodes[k]): _nodes[k].queue_free()
	_nodes.clear(); _want.clear()
	_mutex.lock(); _jobs.clear(); _results.clear(); _mutex.unlock()
	_pending.clear()
	_center = Vector2i(1 << 30, 0)


# ------------------------------------------------------------------ quadtree
func _refresh() -> void:
	var b := esm.land_bounds(_ws)
	if b.size == Vector2i.ZERO: return
	_want.clear()
	var x0 := floori(float(b.position.x) / 32.0) * 32
	var y0 := floori(float(b.position.y) / 32.0) * 32
	for x in range(x0, b.end.x + 1, 32):
		for y in range(y0, b.end.y + 1, 32):
			_visit(32, x, y)
	var jobs := []
	for k in _want:
		if not _nodes.has(k) and not _pending.has(k):
			_pending[k] = true
			jobs.append([k] + _want[k])
	# nearest first
	jobs.sort_custom(func(a, c): return _dist(a[1], a[2], a[3]) < _dist(c[1], c[2], c[3]))
	_mutex.lock()
	var keep := []
	for j in _jobs:
		if _want.has(j[0]): keep.append(j)
		else: _pending.erase(j[0])   # dropped before building
	_jobs = jobs + keep
	_mutex.unlock()
	for i in jobs.size(): _sem.post()
	# cells the game has loaded now: drop our copy at once (its objects would double the game's)
	for k in _nodes.keys():
		if _want.has(k) or not String(k).begins_with("1:"): continue
		var p := String(k).split(":")
		if _is_loaded(int(p[1]), int(p[2])):
			if is_instance_valid(_nodes[k]): _nodes[k].queue_free()
			_nodes.erase(k)
	_retire()


func _dist(s: int, x: int, y: int) -> int:
	var dx := maxi(maxi(x - _center.x, _center.x - (x + s - 1)), 0)
	var dy := maxi(maxi(y - _center.y, _center.y - (y + s - 1)), 0)
	return maxi(dx, dy)


func _visit(s: int, x: int, y: int) -> void:
	var d := _dist(s, x, y)
	if s > 1 and d <= int(SPLIT[s]):
		var cs := 1 if s == 4 else s / 2
		for i in range(0, s, cs):
			for j in range(0, s, cs):
				_visit(cs, x + i, y + j)
		return
	if s == 1:
		if esm.land_at(_ws, x, y) == 0 or _is_loaded(x, y): return
	_want["%d:%d:%d" % [s, x, y]] = [s, x, y]


## Remove nodes that are no longer wanted - only once nothing is pending (no holes meanwhile).
func _retire() -> void:
	if not _pending.is_empty(): return
	for k in _nodes.keys():
		if not _want.has(k):
			if is_instance_valid(_nodes[k]): _nodes[k].queue_free()
			_nodes.erase(k)


# ------------------------------------------------------------------ worker (data)
func _worker() -> void:
	while true:
		_sem.wait()
		if _quit: return
		_mutex.lock()
		var job = _jobs.pop_front() if not _jobs.is_empty() else null
		_mutex.unlock()
		if job == null or esm == null or not is_instance_valid(esm): continue
		var data := {}
		var s: int = job[1]
		if s == 1: data = _build_cell(job[2], job[3])
		else: data = _build_chunk(s, job[2], job[3])
		var hl := _hlod_files(s, job[2], job[3]) if (s >= 4 and _baked_hlod) else PackedStringArray()
		# merged meshes where baked; individual objects elsewhere (partial bakes, new mod areas)
		data["objects"] = {} if not hl.is_empty() else _gather_objects(s, job[2], job[3])
		if not hl.is_empty(): data["blocks"] = hl
		elif s >= 4 and not _baked_models: data["blocks"] = _block_files(s, job[2], job[3])
		_mutex.lock(); _results.append([job[0], data]); _mutex.unlock()


func _gpos(ux: float, uy: float, h: float, sink_m: float) -> Vector3:
	return FNVSpace.point(Vector3(ux, uy, h)) - Vector3(0, sink_m, 0)


## Single cell at full resolution, 4 quads with their texture layers (like LandBuilder).
func _build_cell(cx: int, cy: int) -> Dictionary:
	var id := esm.land_at(_ws, cx, cy)
	var g := esm.land_grid(id)
	if g.is_empty(): return {}
	var h: PackedFloat32Array = g.h
	var nrm: PackedVector3Array = g.n
	var col: PackedColorArray = g.c
	var layers := esm.land_layers(id)
	var quads := []
	const Q := LandBuilder.QUAD
	for q in 4:
		var c0 := (q & 1) * 16; var r0 := (q >> 1) * 16
		var pv := PackedVector3Array(); var pn := PackedVector3Array(); var pc := PackedColorArray(); var uv := PackedVector2Array()
		for r in Q:
			for c in Q:
				var gi := (r0 + r) * 33 + (c0 + c)
				pv.append(_gpos(cx * CELL + (c0 + c) * 128.0, cy * CELL + (r0 + r) * 128.0, h[gi], 0.03))
				pn.append(FNVSpace.dir(nrm[gi]).normalized() if not nrm.is_empty() else Vector3.UP)
				pc.append(col[gi] if not col.is_empty() else Color.WHITE)
				uv.append(Vector2(float(c), float(r)) / float(Q - 1) * LandBuilder.TILES_PER_QUAD)
		var idx := PackedInt32Array()
		for r in Q - 1:
			for c in Q - 1:
				var a := r * Q + c
				idx.append_array([a, a + Q, a + 1, a + 1, a + Q, a + Q + 1])
		var t0 := (pv[idx[1]] - pv[idx[0]]).cross(pv[idx[2]] - pv[idx[0]])
		if t0.y > 0.0:
			for k in range(0, idx.size(), 3):
				var tmp := idx[k + 1]; idx[k + 1] = idx[k + 2]; idx[k + 2] = tmp
		var ql: Array = (layers[q] as Array).slice(0, 8)
		var cu0 := PackedFloat32Array(); cu0.resize(Q * Q * 4)
		var cu1 := PackedFloat32Array(); cu1.resize(Q * Q * 4)
		for li in ql.size():
			var al: PackedFloat32Array = ql[li].alpha
			for vi in Q * Q:
				if li < 4: cu0[vi * 4 + li] = al[vi]
				else: cu1[vi * 4 + li - 4] = al[vi]
		var base: String = g.base[q]
		if base == "": base = esm.ltex_texture(LandBuilder.DEFAULT_LTEX)
		quads.append({"pv": pv, "pn": pn, "pc": pc, "uv": uv, "idx": idx, "c0": cu0, "c1": cu1, "base": base, "layers": ql})
	var water_cells: Array = []
	var w := esm.cell_water(_ws, cx, cy)
	if not w.is_empty():
		var min_h := 1e9
		for hv in h: min_h = minf(min_h, hv)
		if min_h <= float(w.height) + 1.0:
			water_cells.append([cx, cy, float(w.height), int(w.type)])
	return {"kind": "cell", "quads": quads, "water": water_cells}


## Chunk of s x s cells, 33 x 33 vertices sampled from the cells' height grids, plus skirts.
func _build_chunk(s: int, x0: int, y0: int) -> Dictionary:
	var step := s * GRID / 32            # grid points per vertex
	const N := 33
	var sink := 0.06 * float(s)          # coarser chunks sit a little lower than finer ones
	var cells := {}
	var base_count := {}
	var water_cells: Array = []
	for cx in range(x0, x0 + s):
		for cy in range(y0, y0 + s):
			var id := esm.land_at(_ws, cx, cy)
			if id == 0: continue
			var g := esm.land_grid(id)
			if g.is_empty(): continue
			cells[Vector2i(cx, cy)] = g
			for b in g.base: if b != "": base_count[b] = int(base_count.get(b, 0)) + 1
			if not _is_loaded(cx, cy):
				var w := esm.cell_water(_ws, cx, cy)
				if not w.is_empty():
					var min_h := 1e9
					for hv in (g.h as PackedFloat32Array): min_h = minf(min_h, hv)
					if min_h <= float(w.height) + 1.0:
						water_cells.append([cx, cy, float(w.height), int(w.type)])
	if cells.is_empty(): return {}
	var baked := _baked_path(s, x0, y0)
	var pv := PackedVector3Array(); pv.resize(N * N)
	var pn := PackedVector3Array(); pn.resize(N * N)
	var pc := PackedColorArray(); pc.resize(N * N)
	var uv := PackedVector2Array(); uv.resize(N * N)
	var ok := PackedByteArray(); ok.resize(N * N)
	var span := float(s) * CELL
	for j in N:
		for i in N:
			var gpx := x0 * GRID + i * step; var gpy := y0 * GRID + j * step
			var cx := floori(float(gpx) / GRID); var cy := floori(float(gpy) / GRID)
			var lx := gpx - cx * GRID; var ly := gpy - cy * GRID
			var g = cells.get(Vector2i(cx, cy))
			if g == null and lx == 0:   # right/top edge of the world: use the neighbour's last column
				g = cells.get(Vector2i(cx - 1, cy)); lx = GRID; cx -= 1
			if g == null and ly == 0:
				g = cells.get(Vector2i(cx, cy - 1)); ly = GRID; cy -= 1
			var k := j * N + i
			var ux := float(gpx) * 128.0; var uy := float(gpy) * 128.0
			if g == null:
				ok[k] = 0
				pv[k] = _gpos(ux, uy, 0.0, sink); pn[k] = Vector3.UP; pc[k] = Color.WHITE
			else:
				ok[k] = 1
				var gi := ly * 33 + lx
				pv[k] = _gpos(ux, uy, (g.h as PackedFloat32Array)[gi], sink)
				var nn: PackedVector3Array = g.n
				pn[k] = FNVSpace.dir(nn[gi]).normalized() if not nn.is_empty() else Vector3.UP
				var cc: PackedColorArray = g.c
				pc[k] = cc[gi] if not cc.is_empty() else Color.WHITE
			# the game's LOD texture mapping (fitted from its LOD meshes): u mirrored along x
			if baked != "": uv[k] = Vector2((ux - x0 * CELL) / span, ((y0 + s) * CELL - uy) / span)   # baked: north up
			else: uv[k] = Vector2(((x0 + s) * CELL - ux) / span, (uy - y0 * CELL) / span)
	var idx := PackedInt32Array()
	for j in N - 1:
		for i in N - 1:
			var a := j * N + i
			if ok[a] and ok[a + 1] and ok[a + N] and ok[a + N + 1]:
				idx.append_array([a, a + N, a + 1, a + 1, a + N, a + N + 1])
	if idx.is_empty(): return {}
	var t0 := (pv[idx[1]] - pv[idx[0]]).cross(pv[idx[2]] - pv[idx[0]])
	var flip := t0.y > 0.0
	if flip:
		for k in range(0, idx.size(), 3):
			var tmp := idx[k + 1]; idx[k + 1] = idx[k + 2]; idx[k + 2] = tmp
	# skirts: border vertices dropped down, drawn from both sides (hide cracks to finer neighbours)
	var drop := 4.0 + 1.5 * float(s)    # meters
	var border := []
	for i in N: border.append(i)                               # south edge
	for j in range(1, N): border.append(j * N + N - 1)         # east
	for i in range(N - 2, -1, -1): border.append((N - 1) * N + i)   # north
	for j in range(N - 2, 0, -1): border.append(j * N)         # west
	border.append(0)
	for e in border.size() - 1:
		var a: int = border[e]; var b2: int = border[e + 1]
		if not (ok[a] and ok[b2]): continue
		# only towards neighbouring land (at the landscape's edge a skirt would show as a wall)
		var mi := (a + b2) / 2
		var ci := mi % N; var cj := mi / N
		var ox := x0 + mini(ci * s / (N - 1), s - 1); var oy := y0 + mini(cj * s / (N - 1), s - 1)
		if cj == 0: oy = y0 - 1
		elif cj == N - 1: oy = y0 + s
		elif ci == 0: ox = x0 - 1
		elif ci == N - 1: ox = x0 + s
		if esm.land_at(_ws, ox, oy) == 0: continue
		var na := pv.size()
		pv.append(pv[a] - Vector3(0, drop, 0)); pn.append(pn[a]); pc.append(pc[a]); uv.append(uv[a])
		pv.append(pv[b2] - Vector3(0, drop, 0)); pn.append(pn[b2]); pc.append(pc[b2]); uv.append(uv[b2])
		idx.append_array([a, b2, na, b2, na + 1, na, a, na, b2, b2, na, na + 1])
	var best := ""; var bn := 0
	for b in base_count: if base_count[b] > bn: bn = base_count[b]; best = b
	var lod_path := ""
	if _ws_name != "":
		lod_path = "textures\\landscape\\lod\\%s\\diffuse\\%s.n.level%d.x%d.y%d.dds" % [_ws_name, _ws_name, s, x0, y0]
		if not nif.vfs.exists(lod_path): lod_path = ""
	return {"kind": "chunk", "pv": pv, "pn": pn, "pc": pc, "uv": uv, "idx": idx, "lod": lod_path, "detail": best, "baked": baked, "water": water_cells}


## Placed objects of a node: model path -> Array[Transform3D] (Godot space).
func _gather_objects(s: int, x0: int, y0: int) -> Dictionary:
	var out := {}
	for cx in range(x0, x0 + s):
		for cy in range(y0, y0 + s):
			var c := esm.cell_refs(_ws, cx, cy)
			if c.is_empty(): continue
			var bases: PackedInt32Array = c[0]
			var xf: PackedFloat32Array = c[1]
			for i in bases.size():
				var bm := esm.base_model(bases[i])
				var model: String = bm[0]
				if model == "": continue
				var ml := model.to_lower()
				if ml.contains("marker") or ml.begins_with("fx") or ml.contains("\\fx") or ml.contains("effects\\"): continue
				var vwd := xf[i * 8 + 7] > 0.0
				var tree: bool = bm[1] == "TREE"
				# far: the game's pre-merged block LOD carries buildings/rocks/skyline (instant, no
				# per-model conversion); real objects only next to the loaded area, plus trees at 4
				if _baked_models:
					pass   # all models converted in advance: everything at every distance (size-based fade)
				else:
					if s >= 8 and not vwd: continue
					if s == 4 and not (tree or vwd): continue
				var k := i * 8
				var b := EsmIndex.placement_basis(xf[k + 3], xf[k + 4], xf[k + 5])
				var r9 := PackedFloat32Array([b.x.x, b.y.x, b.z.x, b.x.y, b.y.y, b.z.y, b.x.z, b.y.z, b.z.z])
				var t := FNVSpace.ni_to_godot(r9, Vector3(xf[k], xf[k + 1], xf[k + 2]), xf[k + 6])
				if not out.has(model): out[model] = []
				out[model].append(t)
	return out


## The game's pre-merged distant-object meshes covering a node (4x4-cell blocks; LOD mods may add
## '.high' versions, preferred).
func _block_files(s: int, x0: int, y0: int) -> PackedStringArray:
	var out := PackedStringArray()
	if _ws_name == "": return out
	for bx in range(x0, x0 + s, 4):
		for by in range(y0, y0 + s, 4):
			var hi := "meshes\\landscape\\lod\\%s\\blocks\\%s.level4.high.x%d.y%d.nif" % [_ws_name, _ws_name, bx, by]
			var lo := hi.replace(".level4.high.", ".level4.")
			if nif.vfs.exists(hi): out.append(hi)
			elif nif.vfs.exists(lo): out.append(lo)
	return out


var _block_pending: Array = []   # [node, path]


## Prebaked merged-object meshes of a node (4x4-cell areas).
func _hlod_files(s: int, x0: int, y0: int) -> PackedStringArray:
	var out := PackedStringArray()
	for bx in range(x0, x0 + s, 4):
		for by in range(y0, y0 + s, 4):
			var p := "%s/%s/objects/B_%d_%d.res" % [BAKE_DIR, _ws_name, bx, by]
			if FileAccess.file_exists(p): out.append(p)
	return out

## Prebaked distant land (tools/lod_bake.gd): high-res terrain textures + converted models.
const BAKE_DIR := "user://fnv_cache/lod_bake"
var _baked_terrain := false
var _baked_models := false
var _baked_hlod := false      # merged distant objects (one mesh per 4x4-cell area)


func _read_bake() -> void:
	_baked_terrain = false; _baked_models = false
	var mf := "%s/%s/manifest.json" % [BAKE_DIR, _ws_name]
	if not FileAccess.file_exists(mf): return
	var j = JSON.parse_string(FileAccess.get_file_as_string(mf))
	if not (j is Dictionary): return
	_baked_terrain = bool(j.get("terrain", false))
	_baked_models = int(j.get("models", -1)) == ModelCache.VERSION   # converted with this loader version
	_baked_hlod = int(j.get("hlod", 0)) >= 8   # < 8: lacked vertex colours, baked cyan waterplanes, or tore dishes/buildings apart
	print("[lod] prebake: terrain %s, models %s" % [_baked_terrain, _baked_models])


func _baked_path(s: int, x0: int, y0: int) -> String:
	if not _baked_terrain: return ""
	var p := "%s/%s/terrain/L%d_%d_%d" % [BAKE_DIR, _ws_name, s, x0, y0]
	return p if FileAccess.file_exists(p + ".dds") else ""


static func _load_dds(path: String) -> Texture2D:
	if not FileAccess.file_exists(path): return null
	var img := Image.new()
	if img.load_dds_from_buffer(FileAccess.get_file_as_bytes(path)) != OK: return null
	return ImageTexture.create_from_image(img)


# ------------------------------------------------------------------ main thread (nodes)
func _commit_some() -> void:
	var deadline := Time.get_ticks_usec() + 4000
	while Time.get_ticks_usec() < deadline:
		_mutex.lock()
		var r = _results.pop_front() if not _results.is_empty() else null
		_mutex.unlock()
		if r == null: break
		var key: String = r[0]
		_pending.erase(key)
		if not _want.has(key): continue
		var d: Dictionary = r[1]
		var node: Node3D = null
		match String(d.get("kind", "")):
			"cell": node = _make_cell(d)
			"chunk": node = _make_chunk(d)
		var objs: Dictionary = d.get("objects", {})
		var blocks: PackedStringArray = d.get("blocks", PackedStringArray())
		var wcells: Array = d.get("water", [])
		if node == null and (not objs.is_empty() or not blocks.is_empty() or not wcells.is_empty()): node = Node3D.new()
		if node and not wcells.is_empty():
			_attach_lod_water(node, wcells)
		if node:
			for bp in blocks: _block_pending.append([node, bp])
		if node and not objs.is_empty():
			var sz: int = _want[key][0]
			for model in objs: _obj_pending.append([node, model, objs[model], sz <= 1, sz])   # shadows only next to the loaded area
		if node:
			node.name = key.replace(":", "_")
			add_child(node)
			if _nodes.has(key) and is_instance_valid(_nodes[key]): _nodes[key].queue_free()
			_nodes[key] = node
		else:
			_nodes[key] = Node3D.new()   # nothing there (no land / no file): remember, don't retry
			add_child(_nodes[key])
	_place_objects()
	_retire()


## Batches placed objects into MultiMeshes once their model is converted (model cache).
func _place_objects() -> void:
	var bdl := Time.get_ticks_usec() + 4000
	var waiting := []
	while not _block_pending.is_empty() and Time.get_ticks_usec() < bdl:
		var e = _block_pending.pop_front()
		if not is_instance_valid(e[0]): continue
		if String(e[1]).ends_with(".res"):
			# merged distant objects of a 4x4-cell area: one mesh, one material. Loaded on a worker
			# thread (a synchronous load of these 5-15 MB meshes froze the frame at zone changes)
			var st := ResourceLoader.load_threaded_get_status(e[1])
			if st == ResourceLoader.THREAD_LOAD_INVALID_RESOURCE:
				ResourceLoader.load_threaded_request(e[1], "Mesh", true)
				waiting.append(e); continue
			if st == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
				waiting.append(e); continue
			var mesh := ResourceLoader.load_threaded_get(e[1]) as Mesh if st == ResourceLoader.THREAD_LOAD_LOADED else null
			if mesh:
				var parts := String(e[1]).get_file().get_basename().split("_")
				var mi := MeshInstance3D.new()
				mi.mesh = mesh
				mi.position = FNVSpace.point(Vector3(float(parts[1]) * CELL, float(parts[2]) * CELL, 0.0))
				mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				(e[0] as Node3D).add_child(mi)
			continue
		var bn := nif.instantiate_model(e[1], true)
		if bn:
			for mi: MeshInstance3D in bn.find_children("*", "MeshInstance3D", true, false):
				mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF   # far away: no shadow cost
			(e[0] as Node3D).add_child(bn)
	_block_pending.append_array(waiting)   # still loading: check again next frame
	if model_cache == null: return
	var deadline := Time.get_ticks_usec() + 3000
	var keep := []
	for e in _obj_pending:
		if not is_instance_valid(e[0]): continue   # node replaced meanwhile (check before typing it)
		var node: Node3D = e[0]
		if Time.get_ticks_usec() > deadline: keep.append(e); continue
		var tpl = _template(e[1])
		if tpl == null: keep.append(e); continue   # still converting
		# a node of size S is only used beyond SPLIT[S] cells: objects whose fade distance is shorter
		# can never be seen from it (they appear once the node splits) -> don't batch them
		var sz: int = e[4] if e.size() > 4 else 1
		var min_dist_m := 0.0 if sz <= 1 else float(int(SPLIT.get(sz, 0)) + 1) * CELL * FNVSpace.UNITS_TO_METERS
		# the whole object's size decides how far ALL its parts stay visible: per-part sizes
		# faded a model's small base early and left its tall top floating (the cross on the hill)
		var obj_box := AABB(); var first := true
		for part in tpl:
			var bb: AABB = (part[1] as Transform3D) * (part[0] as Mesh).get_aabb()
			obj_box = bb if first else obj_box.merge(bb); first = false
		var orad := obj_box.size.length() * 0.5
		if LodManager.fade_distance(orad) < min_dist_m: continue
		for part in tpl:
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.mesh = part[0]
			var xs: Array = e[2]
			mm.instance_count = xs.size()
			for i in xs.size(): mm.set_instance_transform(i, (xs[i] as Transform3D) * (part[1] as Transform3D))
			var mmi := MultiMeshInstance3D.new()
			mmi.multimesh = mm
			# fade by size like a modern HLOD: buildings for kilometres, rocks for hundreds of
			# metres, small clutter close by (auto mesh LODs reduce triangles in between)
			mmi.visibility_range_end = LodManager.fade_distance(orad)
			mmi.visibility_range_end_margin = mmi.visibility_range_end * 0.1
			mmi.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_SELF
			mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if (e[3] and part[2]) else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			node.add_child(mmi)
	_obj_pending = keep


## How far an object of this radius (m) stays visible: buildings for kilometres, rocks/bushes
## (up to 2.5 m) at most 150 m - beyond that they're a few pixels but cost a draw call each.
static func fade_distance(radius_m: float) -> float:
	var d := clampf(radius_m * 150.0, 60.0, 12000.0)
	return minf(d, 150.0) if radius_m < 2.5 else d


## Visible meshes of a model with their transforms relative to the model root; null while the
## model cache is still converting it, [] if the model has nothing drawable.
func _template(model: String):
	if _templates.has(model): return _templates[model]
	var inst := model_cache.instance(model)
	if inst == null:
		if model_cache.failed(model):
			_templates[model] = []
			return []
		return null
	var parts := []
	for mi: MeshInstance3D in inst.find_children("*", "MeshInstance3D", true, false):
		if mi.mesh == null or not mi.visible or mi.has_meta("fnv_skinned"): continue
		var t := Transform3D.IDENTITY
		var cur: Node = mi
		while cur != null and cur != inst:
			if cur is Node3D: t = (cur as Node3D).transform * t
			cur = cur.get_parent()
		var m := mi.mesh
		if mi.get_surface_override_material(0):
			m = m.duplicate()
			m.surface_set_material(0, mi.get_surface_override_material(0))
		parts.append([m, t, mi.cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF])
	inst.free()
	_templates[model] = parts
	return parts


func _make_cell(d: Dictionary) -> Node3D:
	var mesh := ArrayMesh.new()
	var fmt := (Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT) | (Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT)
	for q in d.quads:
		if (q.idx as PackedInt32Array).is_empty() or (q.c0 as PackedFloat32Array).size() != (q.pv as PackedVector3Array).size() * 4: continue
		var arrays := []; arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = q.pv; arrays[Mesh.ARRAY_NORMAL] = q.pn; arrays[Mesh.ARRAY_COLOR] = q.pc
		arrays[Mesh.ARRAY_TEX_UV] = q.uv; arrays[Mesh.ARRAY_INDEX] = q.idx
		arrays[Mesh.ARRAY_CUSTOM0] = q.c0; arrays[Mesh.ARRAY_CUSTOM1] = q.c1
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, fmt)
		var mat: Material = _lb._terrain_material(q.base, q.layers) if not (q.layers as Array).is_empty() else _lb._material(q.base)
		mesh.surface_set_material(mesh.get_surface_count() - 1, mat)
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	return mi


var _far_mats := {}


func _make_chunk(d: Dictionary) -> Node3D:
	var arrays := []; arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = d.pv; arrays[Mesh.ARRAY_NORMAL] = d.pn; arrays[Mesh.ARRAY_COLOR] = d.pc
	arrays[Mesh.ARRAY_TEX_UV] = d.uv; arrays[Mesh.ARRAY_INDEX] = d.idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var m := ShaderMaterial.new()
	m.shader = FAR_SHADER
	var lt: Texture2D = null
	if String(d.get("baked", "")) != "":
		lt = _load_dds(d.baked + ".dds")
		var ln := _load_dds(d.baked + "_n.dds")
		m.set_shader_parameter("has_lod_normal", ln != null)
		if ln: m.set_shader_parameter("lod_normal", ln)
	elif d.lod != "": lt = nif.get_texture(d.lod)
	m.set_shader_parameter("has_lod_tex", lt != null)
	if lt: m.set_shader_parameter("lod_tex", lt)
	var dt := nif.get_texture("textures\\" + String(d.detail)) if d.detail != "" else null
	if dt == null and d.detail != "": dt = nif.get_texture(d.detail)
	m.set_shader_parameter("has_detail", dt != null)
	if dt:
		m.set_shader_parameter("detail_tex", dt)
		var dn_path := ("textures\\" + String(d.detail)).get_basename() + "_n.dds"
		var dn := nif.get_texture(dn_path)
		if dn:
			m.set_shader_parameter("detail_nrm", dn)
			m.set_shader_parameter("has_detail_nrm", true)
	var ct := nif.get_texture("textures\\landscape\\nv_rocks\\nv_rockformations_01_d.dds")
	if ct == null: ct = nif.get_texture("textures\\landscape\\rockcanyonrubble01.dds")
	if ct:
		m.set_shader_parameter("cliff_tex", ct)
		m.set_shader_parameter("has_cliff", true)
		var cn := nif.get_texture("textures\\landscape\\nv_rocks\\nv_rockformations_01_n.dds")
		if cn:
			m.set_shader_parameter("cliff_nrm", cn)
			m.set_shader_parameter("has_cliff_nrm", true)
	mesh.surface_set_material(0, m)
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	return mi


## Builds merged distant water surfaces per water-type across submerged cells (Lake Mead, Colorado River).
func _attach_lod_water(parent: Node3D, wcells: Array) -> void:
	if not water_material_fn.is_valid() or wcells.is_empty():
		return
	var by_type := {}
	for wc in wcells:
		var wt := int(wc[3])
		if not by_type.has(wt): by_type[wt] = []
		by_type[wt].append(wc)
	for wt in by_type:
		var pv := PackedVector3Array()
		var pn := PackedVector3Array()
		var uv := PackedVector2Array()
		var idx := PackedInt32Array()
		for wc in by_type[wt]:
			var cx := float(wc[0]); var cy := float(wc[1]); var wh := float(wc[2])
			var p00 := FNVSpace.point(Vector3(cx * CELL, cy * CELL, wh))
			var p10 := FNVSpace.point(Vector3((cx + 1.0) * CELL, cy * CELL, wh))
			var p01 := FNVSpace.point(Vector3(cx * CELL, (cy + 1.0) * CELL, wh))
			var p11 := FNVSpace.point(Vector3((cx + 1.0) * CELL, (cy + 1.0) * CELL, wh))
			var b := pv.size()
			pv.append_array([p00, p10, p01, p11])
			pn.append_array([Vector3.UP, Vector3.UP, Vector3.UP, Vector3.UP])
			uv.append_array([Vector2(0, 0), Vector2(1, 0), Vector2(0, 1), Vector2(1, 1)])
			# FNVSpace maps +X east, +Y north -> -Z, so (p00, p10, p01) has upward +Y normal
			var nrm := (p10 - p00).cross(p01 - p00)
			if nrm.y < 0.0:
				idx.append_array([b, b + 1, b + 2, b + 2, b + 1, b + 3])
			else:
				idx.append_array([b, b + 2, b + 1, b + 1, b + 2, b + 3])
		var arrays := []; arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = pv
		arrays[Mesh.ARRAY_NORMAL] = pn
		arrays[Mesh.ARRAY_TEX_UV] = uv
		arrays[Mesh.ARRAY_INDEX] = idx
		var am := ArrayMesh.new()
		am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		var wm := MeshInstance3D.new()
		wm.name = "LodWater_%d" % int(wt)
		wm.mesh = am
		wm.material_override = water_material_fn.call(int(wt))
		wm.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		parent.add_child(wm)

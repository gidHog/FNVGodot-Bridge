extends SceneTree
## Distant-land prebake (run once; again after changing landscape mods). Output in
## user://fnv_cache/lod_bake/<worldspace>/ - used automatically by scripts/lod_manager.gd:
##   terrain/L<level>_<x>_<y>.dds     colour of the real texture splatting, rendered top-down at
##                                    --res pixels per tile (default 1024; the game's own LOD
##                                    textures have 256 per 4 cells)
##   terrain/L<level>_<x>_<y>_n.dds   world-space normal map from the full-resolution heights
##   models: every model the worldspace places is converted into the model cache, with automatic
##           detail levels - distant objects then appear instantly as real models
##   manifest.json                    what is baked (lod_manager reads it)
## Usage (windowed - needs the GPU):
##   Godot --path godot -s res://tools/lod_bake.gd -- [--res 1024] [--ws DA726] [--terrain-only|--models-only] [--force] [--area x0 y0 x1 y1]

const OUT := "user://fnv_cache/lod_bake"
const DATA := "C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"
const CELL := 4096.0

var res := 1024
var ws := 0xDA726
var do_terrain := true
var do_models := true
var force := false
var hlod_only := false   # only (re)build the merged distant objects
var area := Rect2i()   # --area x0 y0 x1 y1 (cells): bake only this part (tests)


func _init() -> void:
	var a := OS.get_cmdline_user_args()
	for i in a.size():
		match a[i]:
			"--res": res = int(a[i + 1])
			"--ws": ws = ("0x" + a[i + 1]).hex_to_int()
			"--terrain-only": do_models = false
			"--models-only": do_terrain = false
			"--hlod-only":
				do_terrain = false; hlod_only = true
			"--force": force = true
			"--area": area = Rect2i(int(a[i + 1]), int(a[i + 2]), int(a[i + 3]) - int(a[i + 1]), int(a[i + 4]) - int(a[i + 2]))
	_run.call_deferred()


func _run() -> void:
	var t0 := Time.get_ticks_msec()
	var vfs := FNVFileSystem.new(DATA)
	var nif := NifLoader.new(vfs)
	var esm := EsmIndex.new(vfs)
	esm._build(); esm.ready = true
	var edid := esm.worldspace_edid(ws).to_lower()
	if edid == "": print("[bake] unknown worldspace %X" % ws); quit(); return
	var dir := "%s/%s" % [OUT, edid]
	DirAccess.make_dir_recursive_absolute(dir + "/terrain")
	var b := esm.land_bounds(ws)
	if area.size != Vector2i.ZERO: b = area
	print("[bake] worldspace %s, cells %s, %d px per 4x4-cell tile" % [edid, b, res])
	var manifest := {}
	var mf := dir + "/manifest.json"
	if FileAccess.file_exists(mf):
		var j = JSON.parse_string(FileAccess.get_file_as_string(mf))
		if j is Dictionary: manifest = j
	if do_terrain:
		await _bake_terrain(nif, esm, edid, dir, b)
		manifest["terrain_res"] = res
		manifest["terrain"] = true
		_save_manifest(mf, manifest)
	if do_models:
		var mc := ModelCache.new(DATA, nif)
		root.add_child(mc)
		if not hlod_only: await _bake_models(esm, mc, b)
		manifest["models"] = ModelCache.VERSION
		_save_manifest(mf, manifest)
		await _bake_hlod(esm, mc, dir, b)
		manifest["hlod"] = HLOD_VERSION
		_save_manifest(mf, manifest)
		mc._quit = true; mc._sem.post()
	print("[bake] done in %.1f min" % ((Time.get_ticks_msec() - t0) / 60000.0))
	quit()


func _save_manifest(path: String, m: Dictionary) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(JSON.stringify(m, "  ")); f.close()


# ------------------------------------------------------------------ terrain
func _bake_terrain(nif: NifLoader, esm: EsmIndex, edid: String, dir: String, b: Rect2i) -> void:
	var lod := LodManager.new(nif)   # reuse its cell builder (not added to the tree: no worker)
	lod.esm = esm; lod._ws = ws; lod._ws_name = edid; lod._lb = LandBuilder.new(nif, esm)
	var vp := SubViewport.new()
	vp.size = Vector2i(res, res)
	vp.own_world_3d = true
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(vp)
	# neutral capture: white ambient, no lights, linear tonemap -> pure surface colour
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR; env.background_color = Color.BLACK
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR; env.ambient_light_color = Color.WHITE; env.ambient_light_energy = 1.0
	env.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	var we := WorldEnvironment.new(); we.environment = env; vp.add_child(we)
	var cam := Camera3D.new()
	cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	cam.size = 4.0 * CELL * FNVSpace.UNITS_TO_METERS
	cam.keep_aspect = Camera3D.KEEP_HEIGHT
	cam.near = 1.0; cam.far = 20000.0
	cam.rotation_degrees = Vector3(-90, 0, 0)   # looking down, north at the top
	vp.add_child(cam)
	var x0 := floori(float(b.position.x) / 4.0) * 4
	var y0 := floori(float(b.position.y) / 4.0) * 4
	var tiles := []
	for tx in range(x0, b.end.x + 1, 4):
		for ty in range(y0, b.end.y + 1, 4):
			tiles.append(Vector2i(tx, ty))
	var done := 0; var skipped := 0
	var t0 := Time.get_ticks_msec()
	for t: Vector2i in tiles:
		var path := "%s/terrain/L4_%d_%d" % [dir, t.x, t.y]
		var has_land := false
		for cx in range(t.x, t.x + 4):
			for cy in range(t.y, t.y + 4):
				if esm.land_at(ws, cx, cy) != 0: has_land = true
		if not has_land: continue
		if not force and FileAccess.file_exists(path + ".dds"): skipped += 1; continue
		var node := Node3D.new()
		for cx in range(t.x, t.x + 4):
			for cy in range(t.y, t.y + 4):
				var d := lod._build_cell(cx, cy)
				if d.is_empty(): continue
				node.add_child(lod._make_cell(d))
		vp.add_child(node)
		var c := FNVSpace.point(Vector3((t.x + 2) * CELL, (t.y + 2) * CELL, 60000.0))
		cam.position = c
		await RenderingServer.frame_post_draw
		await RenderingServer.frame_post_draw
		var img := vp.get_texture().get_image()
		img.convert(Image.FORMAT_RGB8)
		var half := img.duplicate() as Image   # source for the coarser levels (GPU textures can't be read back)
		half.resize(res / 2, res / 2, Image.INTERPOLATE_LANCZOS)
		half.save_png(path + "_m.png")
		_save_tex(img, path + ".res", false)
		_save_tex(_normal_map(esm, t.x, t.y, 4), path + "_n.res", true)
		node.free()
		done += 1
		if done % 25 == 0:
			var rate := float(Time.get_ticks_msec() - t0) / done
			print("[bake] terrain %d/%d tiles (%.0f ms each, ~%.1f min left)" % [done + skipped, tiles.size(), rate, rate * (tiles.size() - done - skipped) / 60000.0])
	print("[bake] terrain level 4: %d baked, %d already there" % [done, skipped])
	vp.queue_free()
	# coarser levels: mosaics of the level-4 tiles (and normals straight from the heights)
	for lvl: int in [8, 16, 32]:
		var n := 0
		var lx0 := floori(float(b.position.x) / lvl) * lvl
		var ly0 := floori(float(b.position.y) / lvl) * lvl
		for tx in range(lx0, b.end.x + 1, lvl):
			for ty in range(ly0, b.end.y + 1, lvl):
				var path := "%s/terrain/L%d_%d_%d" % [dir, lvl, tx, ty]
				if not force and FileAccess.file_exists(path + ".dds"): continue
				var canvas := Image.create(res, res, false, Image.FORMAT_RGB8)
				var sub := res * 4 / lvl
				var any := false
				for bx in range(tx, tx + lvl, 4):
					for by in range(ty, ty + lvl, 4):
						var sp := "%s/terrain/L4_%d_%d_m.png" % [dir, bx, by]
						if not FileAccess.file_exists(sp): continue
						var si := Image.load_from_file(ProjectSettings.globalize_path(sp))
						if si == null or si.is_empty(): continue
						si.convert(Image.FORMAT_RGB8)
						si.resize(sub, sub, Image.INTERPOLATE_CUBIC)
						# north at the top: higher y -> smaller row
						canvas.blit_rect(si, Rect2i(0, 0, sub, sub), Vector2i((bx - tx) / 4 * sub, (ty + lvl - 4 - by) / 4 * sub))
						any = true
				if not any: continue
				_save_tex(canvas, path + ".res", false)
				_save_tex(_normal_map(esm, tx, ty, lvl), path + "_n.res", true)
				n += 1
		print("[bake] terrain level %d: %d tiles" % [lvl, n])
	# the half-size copies were only needed for the coarser levels
	var td := ProjectSettings.globalize_path(dir + "/terrain")
	for fn in DirAccess.get_files_at(td):
		if fn.ends_with("_m.png"): DirAccess.remove_absolute(td + "/" + fn)


## World-space (Godot) normals of an s x s-cell tile from the full-resolution heights, north at the top.
func _normal_map(esm: EsmIndex, x0: int, y0: int, s: int) -> Image:
	var size := clampi(s * 32, 128, 512)
	var img := Image.create(size, size, false, Image.FORMAT_RGB8)
	var cells := {}
	var span := float(s) * CELL
	for py in size:
		for px in size:
			var gx := x0 * CELL + (px + 0.5) / size * span
			var gy := (y0 + s) * CELL - (py + 0.5) / size * span
			var step := span / size
			var hx1 := _height(esm, cells, gx + step, gy); var hx0 := _height(esm, cells, gx - step, gy)
			var hy1 := _height(esm, cells, gx, gy + step); var hy0 := _height(esm, cells, gx, gy - step)
			var n := Vector3.UP
			if not (is_nan(hx1) or is_nan(hx0) or is_nan(hy1) or is_nan(hy0)):
				n = FNVSpace.dir(Vector3(-(hx1 - hx0) / (2.0 * step), -(hy1 - hy0) / (2.0 * step), 1.0)).normalized()
			img.set_pixel(px, py, Color(n.x * 0.5 + 0.5, n.y * 0.5 + 0.5, n.z * 0.5 + 0.5))
	return img


func _height(esm: EsmIndex, cells: Dictionary, gx: float, gy: float) -> float:
	var cx := floori(gx / CELL); var cy := floori(gy / CELL)
	var k := Vector2i(cx, cy)
	if not cells.has(k):
		var id := esm.land_at(ws, cx, cy)
		cells[k] = esm.land_grid(id) if id != 0 else {}
	var g: Dictionary = cells[k]
	if g.is_empty(): return NAN
	var h: PackedFloat32Array = g.h
	var lx := clampf((gx - cx * CELL) / 128.0, 0.0, 32.0); var ly := clampf((gy - cy * CELL) / 128.0, 0.0, 32.0)
	var ix := mini(int(lx), 31); var iy := mini(int(ly), 31)
	var fx := lx - ix; var fy := ly - iy
	var h00 := h[iy * 33 + ix]; var h10 := h[iy * 33 + ix + 1]; var h01 := h[(iy + 1) * 33 + ix]; var h11 := h[(iy + 1) * 33 + ix + 1]
	return lerpf(lerpf(h00, h10, fx), lerpf(h01, h11, fx), fy)


## BC-compressed DDS with mipmaps (like the game's textures): small on disk and in video memory.
func _save_tex(img: Image, path: String, normal: bool) -> void:
	img.generate_mipmaps()
	img.compress(Image.COMPRESS_S3TC, Image.COMPRESS_SOURCE_GENERIC if normal else Image.COMPRESS_SOURCE_SRGB)
	img.save_dds(ProjectSettings.globalize_path(path.get_basename() + ".dds"))


# ------------------------------------------------------------------ models
func _bake_models(esm: EsmIndex, mc: ModelCache, b: Rect2i) -> void:
	var models := {}
	for cx in range(b.position.x, b.end.x + 1):
		for cy in range(b.position.y, b.end.y + 1):
			var c := esm.cell_refs(ws, cx, cy)
			if c.is_empty(): continue
			for base in (c[0] as PackedInt32Array):
				var m: String = esm.base_model(base)[0]
				var ml := m.to_lower()
				if m == "" or ml.contains("marker") or ml.contains("effects\\"): continue
				models[m] = true
	var keys := models.keys()
	print("[bake] models: %d distinct models placed in the worldspace" % keys.size())
	for m in keys: mc.instance(m)   # queue all (converted on the cache's worker thread)
	var t0 := Time.get_ticks_msec()
	while true:
		var left := 0
		for m in keys:
			if not mc._done.has(ModelCache.key_of(m).sha1_text()): left += 1
		if left == 0: break
		var done := keys.size() - left
		var rate := float(Time.get_ticks_msec() - t0) / maxf(1.0, done)
		print("[bake] models %d/%d converted (~%.1f min left)" % [done, keys.size(), rate * left / 60000.0])
		for k in 120: await process_frame
	print("[bake] models: all converted")


# ------------------------------------------------------------------ merged distant objects (HLOD)
## Per 4x4-cell area, every large object (radius >= 2.5 m: buildings, cliffs, big rocks, trees -
## smaller ones fade out before the distant tiers start) merged into ONE mesh with simplified
## geometry; all their colour textures in a shared texture array (128 px per layer, BC3) so the
## whole area is one draw call with one material. Output: objects/B_<x>_<y>.res + objects/albedo<n>.res
const HLOD_VERSION := 8   # 8: vertex colours preserved, translucent waterplanes excluded, whole-mesh threshold raised to 4000 tris & >=65% kept
const HLOD_MIN_RADIUS := 2.5
const HLOD_TEX := 128
const MAX_LAYERS := 2048

var _hl_layers := {}        # texture key -> [array index, layer]
var _hl_images := []        # per array: Array of Image
var _hl_parts := {}         # model -> Array of simplified parts [verts, normals, uvs, cols, idx, texture key, alpha test]


func _bake_hlod(esm: EsmIndex, mc: ModelCache, dir: String, b: Rect2i) -> void:
	var obj_dir := ProjectSettings.globalize_path(dir + "/objects")
	if area.size == Vector2i.ZERO and DirAccess.dir_exists_absolute(obj_dir):
		for f in DirAccess.get_files_at(obj_dir):
			if f.ends_with(".res"): DirAccess.remove_absolute(obj_dir + "/" + f)
	DirAccess.make_dir_recursive_absolute(obj_dir)
	var x0 := floori(float(b.position.x) / 4.0) * 4
	var y0 := floori(float(b.position.y) / 4.0) * 4
	var blocks := []
	for tx in range(x0, b.end.x + 1, 4):
		for ty in range(y0, b.end.y + 1, 4):
			blocks.append(Vector2i(tx, ty))
	var t0 := Time.get_ticks_msec()
	var meshes := {}
	var done := 0
	for bl: Vector2i in blocks:
		var per_array := {}   # array index -> [verts, normals, uv, uv2, colors, indices]
		var origin := FNVSpace.point(Vector3(bl.x * CELL, bl.y * CELL, 0.0))
		for cx in range(bl.x, bl.x + 4):
			for cy in range(bl.y, bl.y + 4):
				var c := esm.cell_refs(ws, cx, cy)
				if c.is_empty(): continue
				var bases: PackedInt32Array = c[0]
				var xf: PackedFloat32Array = c[1]
				for i in bases.size():
					var model: String = esm.base_model(bases[i])[0]
					var ml := model.to_lower()
					if model == "" or ml.contains("marker") or ml.contains("effects\\"): continue
					var vwd := xf[i * 8 + 7] > 0.0
					var parts: Array = await _hl_model_parts(mc, model, vwd)
					if parts.is_empty(): continue
					var k := i * 8
					var bb := EsmIndex.placement_basis(xf[k + 3], xf[k + 4], xf[k + 5])
					var r9 := PackedFloat32Array([bb.x.x, bb.y.x, bb.z.x, bb.x.y, bb.y.y, bb.z.y, bb.x.z, bb.y.z, bb.z.z])
					var t := FNVSpace.ni_to_godot(r9, Vector3(xf[k], xf[k + 1], xf[k + 2]), xf[k + 6])
					t.origin -= origin
					var nb := t.basis.inverse().transposed()
					for p in parts:
						var lay: Array = _hl_layers[p[5]]
						if not per_array.has(lay[0]):
							per_array[lay[0]] = [PackedVector3Array(), PackedVector3Array(), PackedVector2Array(), PackedVector2Array(), PackedColorArray(), PackedInt32Array()]
						var acc: Array = per_array[lay[0]]
						var av: PackedVector3Array = acc[0]
						var an: PackedVector3Array = acc[1]
						var au: PackedVector2Array = acc[2]
						var au2: PackedVector2Array = acc[3]
						var ac: PackedColorArray = acc[4]
						var ai: PackedInt32Array = acc[5]
						var base := av.size()
						var pv: PackedVector3Array = p[0]
						var pn: PackedVector3Array = p[1]
						var pu: PackedVector2Array = p[2]
						var pc: PackedColorArray = p[3]
						var flag := Vector2(float(lay[1]), 1.0 if p[6] else 0.0)
						for vi in pv.size():
							av.append(t * pv[vi])
							an.append((nb * pn[vi]).normalized())
							au.append(pu[vi])
							au2.append(flag)
							ac.append(pc[vi])
						for ix in (p[4] as PackedInt32Array): ai.append(base + ix)
						acc[0] = av; acc[1] = an; acc[2] = au; acc[3] = au2; acc[4] = ac; acc[5] = ai   # packed arrays are values
		if not per_array.is_empty(): meshes[bl] = per_array
		done += 1
		if done % 25 == 0:
			var rate := float(Time.get_ticks_msec() - t0) / done
			print("[bake] merged objects %d/%d areas (~%.1f min left)" % [done, blocks.size(), rate * (blocks.size() - done) / 60000.0])
	# shared texture arrays first (the meshes' material references them by path)
	var arrays := []
	for ai in _hl_images.size():
		var imgs: Array[Image] = []
		for im in _hl_images[ai]: imgs.append(im)
		var ta := Texture2DArray.new()
		ta.create_from_images(imgs)
		var tp := "%s/objects/albedo%d.res" % [dir, ai]
		ResourceSaver.save(ta, tp)
		arrays.append(ResourceLoader.load(tp, "", ResourceLoader.CACHE_MODE_REPLACE))
	var shader := preload("res://shaders/fnv_hlod.gdshader")
	var mats := []
	for ta in arrays:
		var m := ShaderMaterial.new()
		m.shader = shader
		m.set_shader_parameter("albedo_array", ta)
		mats.append(m)
	var saved := 0
	for bl in meshes:
		# with automatic detail levels: Godot draws a coarser version as the block gets smaller on
		# screen (without them a block 2 km away drew all its triangles: 28 M in the Jacobstown view)
		var im := ImporterMesh.new()
		for ai in meshes[bl]:
			var acc: Array = meshes[bl][ai]
			var arr := []
			arr.resize(Mesh.ARRAY_MAX)
			arr[Mesh.ARRAY_VERTEX] = acc[0]; arr[Mesh.ARRAY_NORMAL] = acc[1]; arr[Mesh.ARRAY_TEX_UV] = acc[2]
			arr[Mesh.ARRAY_TEX_UV2] = acc[3]; arr[Mesh.ARRAY_COLOR] = acc[4]; arr[Mesh.ARRAY_INDEX] = acc[5]
			im.add_surface(Mesh.PRIMITIVE_TRIANGLES, arr, [], {}, mats[ai])
		im.generate_lods(45.0, 60.0, [])
		var mesh := im.get_mesh()
		ResourceSaver.save(mesh, "%s/objects/B_%d_%d.res" % [dir, bl.x, bl.y], ResourceSaver.FLAG_COMPRESS)
		saved += 1
	var layers := 0
	for im in _hl_images: layers += (im as Array).size()
	print("[bake] merged objects: %d areas, %d textures in %d array(s)" % [saved, layers, _hl_images.size()])


const HLOD_KEEP_WHOLE_TRIS := 4000   # opaque models up to 4000 tris (dishes, signs, vans, Lucky 38 spire) stay unsimplified


## Every 6 indices form one quad (2 triangles over exactly 4 distinct vertices, not shared with the
## next card) - the layout of the game's foliage cards.
static func _is_quad_cards(idx: PackedInt32Array) -> bool:
	if idx.size() % 6 != 0: return false
	var prev := {}
	for ti in range(0, mini(idx.size(), 6 * 256), 6):
		var u := {}
		for k in 6: u[idx[ti + k]] = true
		if u.size() != 4: return false
		for ix in u:
			if prev.has(ix): return false
		prev = u
	return true


## Simplified drawable parts of a model for distance: [verts, normals, uvs, colors, indices, texture key, alpha test].
## Empty if the model is small (radius < HLOD_MIN_RADIUS, unless VWD) or has nothing drawable.
func _hl_model_parts(mc: ModelCache, model: String, force_vwd: bool = false) -> Array:
	var ckey := model + ("|v" if force_vwd else "")
	if _hl_parts.has(ckey): return _hl_parts[ckey]
	var inst: Node3D = null
	var dl := Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < dl:
		inst = mc.instance(model)
		if inst != null or mc.failed(model): break
		mc.poll()
		await process_frame
	var parts := []
	if inst == null:
		_hl_parts[ckey] = parts
		return parts
	var aabb := AABB()
	var first := true
	var mis := inst.find_children("*", "MeshInstance3D", true, false)
	for mi: MeshInstance3D in mis:
		if mi.mesh == null or not mi.visible or mi.has_meta("fnv_skinned"): continue
		var bx := _rel(mi, inst) * mi.get_aabb()
		aabb = bx if first else aabb.merge(bx)
		first = false
	if first or (not force_vwd and aabb.size.length() * 0.5 < HLOD_MIN_RADIUS):
		inst.free()
		_hl_parts[ckey] = parts
		return parts
	for mi: MeshInstance3D in mis:
		if mi.mesh == null or not mi.visible or mi.has_meta("fnv_skinned"): continue
		var am := mi.mesh as ArrayMesh
		if am == null: continue
		var rel := _rel(mi, inst)
		for si in am.get_surface_count():
			if am.surface_get_primitive_type(si) != Mesh.PRIMITIVE_TRIANGLES: continue
			var mat := mi.get_surface_override_material(si) if mi.get_surface_override_material(si) else am.surface_get_material(si)
			var info := _hl_material(mat)
			if info.is_empty(): continue   # no colour texture (helpers, effects, waterplanes, glass)
			var a := am.surface_get_arrays(si)
			var v: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
			var n := PackedVector3Array()
			if a[Mesh.ARRAY_NORMAL] != null: n = a[Mesh.ARRAY_NORMAL]
			var uv := PackedVector2Array()
			if a[Mesh.ARRAY_TEX_UV] != null: uv = a[Mesh.ARRAY_TEX_UV]
			var col := PackedColorArray()
			if a[Mesh.ARRAY_COLOR] != null: col = a[Mesh.ARRAY_COLOR]
			var idx := PackedInt32Array()
			if a[Mesh.ARRAY_INDEX] != null: idx = a[Mesh.ARRAY_INDEX]
			if v.is_empty() or idx.is_empty() or uv.size() != v.size(): continue
			if n.size() != v.size():
				n.resize(v.size())
				n.fill(Vector3.UP)
			if col.size() != v.size():
				col.resize(v.size())
				col.fill(Color.WHITE)
			var sidx := idx
			var tris := idx.size() / 3
			if not info.alpha and tris > HLOD_KEEP_WHOLE_TRIS:
				var im := ImporterMesh.new()
				var sa := []
				sa.resize(Mesh.ARRAY_MAX)
				sa[Mesh.ARRAY_VERTEX] = v; sa[Mesh.ARRAY_NORMAL] = n; sa[Mesh.ARRAY_TEX_UV] = uv; sa[Mesh.ARRAY_COLOR] = col; sa[Mesh.ARRAY_INDEX] = idx
				im.add_surface(Mesh.PRIMITIVE_TRIANGLES, sa)
				im.generate_lods(45.0, 60.0, [])
				var keep := int(idx.size() * 0.65)
				var lc := im.get_surface_lod_count(0)
				for li in range(lc - 1, -1, -1):
					var cand := im.get_surface_lod_indices(0, li)
					if cand.size() >= keep:
						sidx = cand
						break
			if info.alpha and sidx.size() >= 6 * 64 and _is_quad_cards(sidx):
				var thin := PackedInt32Array()
				for ti in range(0, sidx.size() - 5, 24):   # 24 indices = 4 cards of 2 triangles
					var card := sidx.slice(ti, ti + 6)
					var uniq := {}
					for ix in card: uniq[ix] = true
					var c := Vector3.ZERO
					for ix in uniq: c += v[ix]
					c /= float(uniq.size())
					for ix in card:
						v.append(c + (v[ix] - c) * 2.0); n.append(n[ix]); uv.append(uv[ix]); col.append(col[ix])
						thin.append(v.size() - 1)
				sidx = thin
			# compact: keep only the referenced vertices
			var remap := {}
			var cv := PackedVector3Array(); var cn := PackedVector3Array(); var cu := PackedVector2Array(); var cc := PackedColorArray(); var ci := PackedInt32Array()
			for ix in sidx:
				if not remap.has(ix):
					remap[ix] = cv.size()
					cv.append(rel * v[ix])
					cn.append((rel.basis * n[ix]).normalized())
					cu.append(uv[ix])
					cc.append(col[ix])
				ci.append(remap[ix])
			parts.append([cv, cn, cu, cc, ci, info.key, info.alpha])
	inst.free()
	_hl_parts[ckey] = parts
	return parts


static func _rel(n: Node, root: Node) -> Transform3D:
	var t := Transform3D.IDENTITY
	while n != null and n != root:
		if n is Node3D: t = (n as Node3D).transform * t
		n = n.get_parent()
	return t


## Colour texture of a material -> layer in the shared texture arrays ({} if none).
func _hl_material(mat: Material) -> Dictionary:
	var tex: Texture2D = null
	var alpha := false
	if mat is ShaderMaterial:
		var sm := mat as ShaderMaterial
		var sp := sm.shader.resource_path if sm.shader else ""
		# Skip translucent glass, water surfaces, and additive/multiplicative effects in distant HLOD
		if sp.contains("glass") or sp.contains("water") or sp.contains("effect") or sp.contains("_add") or sp.contains("_mul"):
			return {}
		var fd := String(sm.get_meta("fnv_diffuse", "")).to_lower()
		if fd.contains("waterplane") or fd.contains("muckpool"):
			return {}
		var p = sm.get_shader_parameter("tex_diffuse")
		if p is Texture2D: tex = p
		alpha = sp.contains("cutout") or sp.contains("blend")
	elif mat is BaseMaterial3D:
		tex = (mat as BaseMaterial3D).albedo_texture
		alpha = (mat as BaseMaterial3D).transparency != BaseMaterial3D.TRANSPARENCY_DISABLED
	if tex == null: return {}
	var key := tex.resource_path if tex.resource_path != "" else str(tex.get_rid())
	var fkey := String(tex.get_meta("fnv_key", "")).to_lower()
	if fkey.contains("waterplane") or fkey.contains("muckpool"):
		return {}
	if not _hl_layers.has(key):
		var img := tex.get_image()
		if img == null: return {}
		img = img.duplicate()
		if img.is_compressed(): img.decompress()
		img.clear_mipmaps()
		img.convert(Image.FORMAT_RGBA8)
		img.resize(HLOD_TEX, HLOD_TEX, Image.INTERPOLATE_LANCZOS)
		img.generate_mipmaps()
		# (uncompressed: compressed layered textures didn't load back - showed magenta)
		if _hl_images.is_empty() or (_hl_images[-1] as Array).size() >= MAX_LAYERS: _hl_images.append([])
		(_hl_images[-1] as Array).append(img)
		_hl_layers[key] = [_hl_images.size() - 1, (_hl_images[-1] as Array).size() - 1]
	return {"key": key, "alpha": alpha}

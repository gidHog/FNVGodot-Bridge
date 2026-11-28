class_name LandBuilder
extends RefCounted
## Builds terrain meshes from the LAND data streamed by the plugin (heights/normals/colors read
## from the game's memory, so landscape mods and runtime edits are reflected).
## One cell = 4 quads of 17x17 vertices; each quad has one base texture (layers: ROADMAP).

const QUAD := 17
const QUAD_VERTS := 289
const SUB_QUAD := 33
const SUB_VERTS := 1089
const CELL_UNITS := 4096.0
## Base texture repeats per quad (half a cell). Override per project if it looks off.
const TILES_PER_QUAD := 6.0

static var micro_clutter_enabled := true

var nif: NifLoader
var esm: EsmIndex
var _mat_cache := {}
var _pebble_mesh: ArrayMesh
const TERRAIN_SHADER := preload("res://shaders/fnv_terrain.gdshader")


func _init(p_nif: NifLoader, p_esm: EsmIndex = null) -> void:
	nif = p_nif
	if p_esm: esm = p_esm
	else:
		esm = EsmIndex.new(nif.vfs)
		esm.build_async()


## p: payload, o: offset of one LAND entry. Returns [node, next_offset, land_id].
func build(p: PackedByteArray, o: int) -> Array:
	var land_id := p.decode_u32(o)
	var cx := p.decode_s32(o + 4)
	var cy := p.decode_s32(o + 8)
	o += 12
	var has_xf := p[o] == 1; o += 1
	var xf_raw := p.slice(o, o + 52).to_float32_array(); o += 52
	var min_h := p.decode_float(o); var max_h := p.decode_float(o + 4)
	o += 8
	var tex := PackedStringArray()
	for q in 4:
		var n := p.decode_u16(o)
		tex.append(p.slice(o + 2, o + 2 + n).get_string_from_ascii())
		o += 2 + n
	var grass := []   # per quad: [[model, density, minSlope, maxSlope, posRange, heightRange], ...]
	for q in 4:
		var ng := p[o]; o += 1
		var lst := []
		for k in ng:
			var n2 := p.decode_u16(o)
			var model := p.slice(o + 2, o + 2 + n2).get_string_from_ascii(); o += 2 + n2
			lst.append([model, p[o], p[o + 1], p[o + 2], p.decode_float(o + 3), p.decode_float(o + 7)]); o += 11
		grass.append(lst)
	var verts := p.slice(o, o + 4 * QUAD_VERTS * 12).to_float32_array(); o += 4 * QUAD_VERTS * 12
	var norms := p.slice(o, o + 4 * QUAD_VERTS * 12).to_float32_array(); o += 4 * QUAD_VERTS * 12
	var cols := p.slice(o, o + 4 * QUAD_VERTS * 16).to_float32_array(); o += 4 * QUAD_VERTS * 16

	# Vertex frame: with the land node's world transform (plugin v2.1) vertices are local to it;
	# otherwise detect cell-local positions and offset by the cell origin.
	var origin := Vector3.ZERO
	var node_xf := Transform3D.IDENTITY
	if has_xf:
		node_xf = FNVSpace.ni_to_godot(xf_raw.slice(0, 9), Vector3(xf_raw[9], xf_raw[10], xf_raw[11]), xf_raw[12])
	else:
		# Verified in-game (Goodsprings, 2026-11-16): LandData vertices are centered on the cell's
		# bounding box: x/y in [-2048, 2048] around the cell center, z symmetric around the
		# midpoint of the cell's min/max height.
		var local := true
		for i in range(0, verts.size(), 3):
			if absf(verts[i]) > CELL_UNITS * 1.1 or absf(verts[i + 1]) > CELL_UNITS * 1.1:
				local = false; break
		if local:
			origin = Vector3((cx + 0.5) * CELL_UNITS, (cy + 0.5) * CELL_UNITS, (min_h + max_h) * 0.5)

	var all_layers := esm.land_layers(land_id)   # blended texture layers from the plugins (ATXT/VTXT)
	var root := Node3D.new()
	root.name = "Land_%d_%d" % [cx, cy]
	root.transform = node_xf
	for q in 4:
		var pv := PackedVector3Array(); pv.resize(QUAD_VERTS)
		var pn := PackedVector3Array(); pn.resize(QUAD_VERTS)
		var pc := PackedColorArray(); pc.resize(QUAD_VERTS)
		var uv := PackedVector2Array(); uv.resize(QUAD_VERTS)
		var base := q * QUAD_VERTS
		var has_normals := false
		for i in QUAD_VERTS:
			var k := (base + i) * 3
			var gp := Vector3(verts[k], verts[k + 1], verts[k + 2]) + origin
			pv[i] = FNVSpace.point(gp)
			var nn := Vector3(norms[k], norms[k + 1], norms[k + 2])
			if nn.length_squared() > 0.01: has_normals = true
			pn[i] = FNVSpace.dir(nn).normalized() if nn.length_squared() > 0.01 else Vector3.UP
			var c := (base + i) * 4
			pc[i] = Color(cols[c], cols[c + 1], cols[c + 2], 1.0)
			uv[i] = Vector2(float(i % QUAD), float(i / QUAD)) / float(QUAD - 1) * TILES_PER_QUAD
		var idx := PackedInt32Array()
		for r in QUAD - 1:
			for c2 in QUAD - 1:
				var a := r * QUAD + c2
				idx.append_array([a, a + QUAD, a + 1, a + 1, a + QUAD, a + QUAD + 1])
		var wy := 0.0
		for t in range(0, idx.size(), 24):
			wy += ((pv[idx[t + 1]] - pv[idx[t]]).cross(pv[idx[t + 2]] - pv[idx[t]])).y
		var flip_winding := wy > 0.0
		var layers: Array = all_layers[q].slice(0, 8)
		var c0 := PackedFloat32Array(); c0.resize(QUAD_VERTS * 4)
		var c1 := PackedFloat32Array(); c1.resize(QUAD_VERTS * 4)
		for li in layers.size():
			var al: PackedFloat32Array = layers[li].alpha
			for vi in QUAD_VERTS:
				if li < 4: c0[vi * 4 + li] = al[vi]
				else: c1[vi * 4 + li - 4] = al[vi]
		if not has_normals:
			pn.fill(Vector3.ZERO)
			for t in range(0, idx.size(), 3):
				var i0 := idx[t]; var i1 := idx[t + 1]; var i2 := idx[t + 2]
				var fn := (pv[i2] - pv[i0]).cross(pv[i1] - pv[i0])
				if fn.y < 0.0: fn = -fn
				pn[i0] += fn; pn[i1] += fn; pn[i2] += fn
			for vi in QUAD_VERTS:
				pn[vi] = pn[vi].normalized() if pn[vi].length_squared() > 1e-6 else Vector3.UP

		# Subdivide 17x17 -> 33x33 with curved PN-Hermite interior uplift (outer border edges stay
		# strictly linear so neighboring quads & cells share 100% watertight seams!).
		var sub := _subdivide_quad(pv, pn, pc, uv, c0, c1, flip_winding)
		var mesh := ArrayMesh.new()
		var fmt := (Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT) | (Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT)
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, sub, [], {}, fmt)
		# Route all terrain quads (even 0-layer desert flats) through TERRAIN_SHADER so triplanar cliffs,
		# stochastic anti-tiling, rain puddles, and moving cloud shadows work everywhere!
		var qbase: String = tex[q]
		if qbase == "": qbase = esm.ltex_texture(DEFAULT_LTEX)
		if qbase == "" and not layers.is_empty(): qbase = String(layers[0].tex)
		mesh.surface_set_material(0, _terrain_material(qbase, layers))
		var mi := MeshInstance3D.new()
		mi.name = "Quad%d" % q
		mi.mesh = mesh
		root.add_child(mi)
		# grass from every texture layer, weighted by where that layer is painted (like the game);
		# the base texture's grass fills what the layers leave uncovered
		var cover := PackedFloat32Array(); cover.resize(QUAD_VERTS)
		var qlayers: Array = all_layers[q]
		for L in qlayers:
			var al: PackedFloat32Array = L.alpha
			for k in QUAD_VERTS: cover[k] = minf(1.0, cover[k] + al[k])
		var base_w := PackedFloat32Array(); base_w.resize(QUAD_VERTS)
		for k in QUAD_VERTS: base_w[k] = 1.0 - cover[k]
		_scatter_grass(root, grass[q], pv, pn, land_id * 4 + q, base_w)
		for li in qlayers.size():
			_scatter_grass(root, qlayers[li].get("grass", []), pv, pn, land_id * 4 + q + 7919 * (li + 1), qlayers[li].alpha)
		if micro_clutter_enabled:
			_scatter_micro_clutter(root, qbase, layers, pv, pn, pc, land_id * 4 + q + 31337)
	root.set_meta("cell", Vector2i(cx, cy))
	root.set_meta("min_h", min_h)
	return [root, o, land_id]


## Grass: the game generates it from the land texture's grass forms; same rules, Godot MultiMesh.
var _grass_cache := {}   # model -> [[Mesh, Transform3D], ...]


func _scatter_grass(parent: Node3D, types: Array, pv: PackedVector3Array, pn: PackedVector3Array, seed_v: int, weight := PackedFloat32Array()) -> void:
	if types.is_empty(): return
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_v
	for g in types:
		var model: String = g[0]
		if not _grass_cache.has(model):
			var parts := []
			var n := nif.instantiate_model(model)
			if n:
				for mi: MeshInstance3D in n.find_children("*", "MeshInstance3D", true, false):
					parts.append([mi.mesh, _rel_xf(n, mi)])
				n.free()
			# modern procedural clumps derived from the original (colours, size); original as fallback
			if GrassGen.enabled:
				var gen := GrassGen.from_original(parts, model.hash())
				if not gen.is_empty(): parts = gen
			else:
				parts = GrassGen.modernize(parts)
			_grass_cache[model] = parts
		var parts: Array = _grass_cache[model]
		if OS.get_environment("FNV_DEBUG") != "": print("[grass] ", model, " parts ", parts.size(), " density ", g[1])
		if parts.is_empty(): continue
		var count := clampi(int(g[1]) * 6, 0, 1000)   # denser than the game (it fills ~2/3 of this)
		var min_s := float(g[2]); var max_s := float(g[3]) if int(g[3]) > 0 else 90.0
		var h_range := float(g[5])
		var xfs: Array[Transform3D] = []
		for i in count:
			var u := rng.randf() * (QUAD - 1); var v := rng.randf() * (QUAD - 1)
			var iu := mini(int(u), QUAD - 2); var iv := mini(int(v), QUAD - 2)
			var fu := u - iu; var fv := v - iv
			var a := iv * QUAD + iu
			if not weight.is_empty():
				var w := lerpf(lerpf(weight[a], weight[a + 1], fu), lerpf(weight[a + QUAD], weight[a + QUAD + 1], fu), fv)
				if rng.randf() >= w: continue   # this layer isn't painted here
			var pos := pv[a].lerp(pv[a + 1], fu).lerp(pv[a + QUAD].lerp(pv[a + QUAD + 1], fu), fv)
			var nrm := pn[a].lerp(pn[a + QUAD + 1], 0.5).normalized()
			var slope := rad_to_deg(acos(clampf(nrm.y, -1.0, 1.0)))
			if slope < min_s or slope > max_s: continue
			var sc := 1.0 + (rng.randf() * 2.0 - 1.0) * clampf(h_range, 0.0, 1.0)
			xfs.append(Transform3D(Basis(Vector3.UP, rng.randf() * TAU).scaled(Vector3.ONE * sc), pos))
		if xfs.is_empty(): continue
		for part in parts:
			var pm: Mesh = part[0]
			var far: Mesh = pm.get_meta("far_mesh") if pm.has_meta("far_mesh") else null
			# procedural grass: full clumps up to 60 m (with shadows), light ones beyond (no shadows)
			for lod in (2 if far else 1):
				var mm := MultiMesh.new()
				mm.transform_format = MultiMesh.TRANSFORM_3D
				mm.mesh = pm if lod == 0 else far
				mm.instance_count = xfs.size()
				for i in xfs.size(): mm.set_instance_transform(i, xfs[i] * part[1])
				var mmi := MultiMeshInstance3D.new()
				mmi.multimesh = mm
				mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if lod == 0 else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				mmi.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_SELF
				if far and lod == 0:
					mmi.visibility_range_end = 60.0; mmi.visibility_range_end_margin = 8.0
				else:
					if far: mmi.visibility_range_begin = 60.0; mmi.visibility_range_begin_margin = 8.0
					mmi.visibility_range_end = 180.0   # further than the game (120 m), fading out smoothly
					mmi.visibility_range_end_margin = 40.0
				parent.add_child(mmi)


static func _rel_xf(top: Node3D, n: Node3D) -> Transform3D:
	var t := Transform3D.IDENTITY
	var cur: Node = n
	while cur and cur != top:
		t = (cur as Node3D).transform * t
		cur = cur.get_parent()
	return t


static func _pn_midpoint(p0: Vector3, n0: Vector3, p1: Vector3, n1: Vector3, curved: bool) -> Vector3:
	var mid := (p0 + p1) * 0.5
	if not curved: return mid
	var d := p1 - p0
	# Symmetric cubic Hermite / PN-curve midpoint uplift (arches mounds & ditches smoothly)
	var lift := (-d.dot(n0) * n0 + d.dot(n1) * n1) * 0.115
	return mid + lift.limit_length(0.28)


static func _subdivide_quad(pv: PackedVector3Array, pn: PackedVector3Array, pc: PackedColorArray, uv: PackedVector2Array, c0: PackedFloat32Array, c1: PackedFloat32Array, flip_w: bool) -> Array:
	var sv := PackedVector3Array(); sv.resize(SUB_VERTS)
	var sn := PackedVector3Array(); sn.resize(SUB_VERTS)
	var sc := PackedColorArray(); sc.resize(SUB_VERTS)
	var suv := PackedVector2Array(); suv.resize(SUB_VERTS)
	var sc0 := PackedFloat32Array(); sc0.resize(SUB_VERTS * 4)
	var sc1 := PackedFloat32Array(); sc1.resize(SUB_VERTS * 4)

	for sr in SUB_QUAD:
		var r0 := sr >> 1
		var r1 := mini(r0 + (sr & 1), QUAD - 1)
		for scol in SUB_QUAD:
			var k0 := scol >> 1
			var k1 := mini(k0 + (scol & 1), QUAD - 1)
			var si := sr * SUB_QUAD + scol
			var on_border := (sr == 0 or sr == SUB_QUAD - 1 or scol == 0 or scol == SUB_QUAD - 1)
			var curved := not on_border

			if r0 == r1 and k0 == k1:
				var vi := r0 * QUAD + k0
				sv[si] = pv[vi]; sn[si] = pn[vi]; sc[si] = pc[vi]; suv[si] = uv[vi]
				for ch in 4:
					sc0[si * 4 + ch] = c0[vi * 4 + ch]
					sc1[si * 4 + ch] = c1[vi * 4 + ch]
			elif r0 == r1:
				var a := r0 * QUAD + k0; var b := r0 * QUAD + k1
				sv[si] = _pn_midpoint(pv[a], pn[a], pv[b], pn[b], curved)
				sn[si] = (pn[a] + pn[b]).normalized()
				sc[si] = pc[a].lerp(pc[b], 0.5)
				suv[si] = uv[a].lerp(uv[b], 0.5)
				for ch in 4:
					sc0[si * 4 + ch] = (c0[a * 4 + ch] + c0[b * 4 + ch]) * 0.5
					sc1[si * 4 + ch] = (c1[a * 4 + ch] + c1[b * 4 + ch]) * 0.5
			elif k0 == k1:
				var a := r0 * QUAD + k0; var b := r1 * QUAD + k0
				sv[si] = _pn_midpoint(pv[a], pn[a], pv[b], pn[b], curved)
				sn[si] = (pn[a] + pn[b]).normalized()
				sc[si] = pc[a].lerp(pc[b], 0.5)
				suv[si] = uv[a].lerp(uv[b], 0.5)
				for ch in 4:
					sc0[si * 4 + ch] = (c0[a * 4 + ch] + c0[b * 4 + ch]) * 0.5
					sc1[si * 4 + ch] = (c1[a * 4 + ch] + c1[b * 4 + ch]) * 0.5
			else:
				var a00 := r0 * QUAD + k0; var a01 := r0 * QUAD + k1
				var a10 := r1 * QUAD + k0; var a11 := r1 * QUAD + k1
				var m0 := _pn_midpoint(pv[a00], pn[a00], pv[a11], pn[a11], true)
				var m1 := _pn_midpoint(pv[a01], pn[a01], pv[a10], pn[a10], true)
				sv[si] = (m0 + m1) * 0.5
				sn[si] = (pn[a00] + pn[a01] + pn[a10] + pn[a11]).normalized()
				sc[si] = (pc[a00] + pc[a01] + pc[a10] + pc[a11]) * 0.25
				suv[si] = (uv[a00] + uv[a01] + uv[a10] + uv[a11]) * 0.25
				for ch in 4:
					sc0[si * 4 + ch] = (c0[a00 * 4 + ch] + c0[a01 * 4 + ch] + c0[a10 * 4 + ch] + c0[a11 * 4 + ch]) * 0.25
					sc1[si * 4 + ch] = (c1[a00 * 4 + ch] + c1[a01 * 4 + ch] + c1[a10 * 4 + ch] + c1[a11 * 4 + ch]) * 0.25

	var sidx := PackedInt32Array()
	sidx.resize((SUB_QUAD - 1) * (SUB_QUAD - 1) * 6)
	var oi := 0
	for r in SUB_QUAD - 1:
		for c2 in SUB_QUAD - 1:
			var a := r * SUB_QUAD + c2
			if flip_w:
				sidx[oi] = a; sidx[oi + 1] = a + 1; sidx[oi + 2] = a + SUB_QUAD
				sidx[oi + 3] = a + 1; sidx[oi + 4] = a + SUB_QUAD + 1; sidx[oi + 5] = a + SUB_QUAD
			else:
				sidx[oi] = a; sidx[oi + 1] = a + SUB_QUAD; sidx[oi + 2] = a + 1
				sidx[oi + 3] = a + 1; sidx[oi + 4] = a + SUB_QUAD; sidx[oi + 5] = a + SUB_QUAD + 1
			oi += 6

	var out := []
	out.resize(Mesh.ARRAY_MAX)
	out[Mesh.ARRAY_VERTEX] = sv
	out[Mesh.ARRAY_NORMAL] = sn
	out[Mesh.ARRAY_COLOR] = sc
	out[Mesh.ARRAY_TEX_UV] = suv
	out[Mesh.ARRAY_CUSTOM0] = sc0
	out[Mesh.ARRAY_CUSTOM1] = sc1
	out[Mesh.ARRAY_INDEX] = sidx
	return out


func _get_pebble_mesh() -> ArrayMesh:
	if _pebble_mesh != null:
		return _pebble_mesh
	# Build a compact 3-pebble faceted Mojave desert stone cluster (36 triangles total)
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var rng := RandomNumberGenerator.new(); rng.seed = 90210
	var offsets := [Vector3(0.0, 0.0, 0.0), Vector3(0.14, -0.005, 0.09), Vector3(-0.11, -0.008, 0.12)]
	var radii := [Vector3(0.075, 0.042, 0.062), Vector3(0.048, 0.028, 0.044), Vector3(0.036, 0.022, 0.034)]
	for p_i in 3:
		var center: Vector3 = offsets[p_i]
		var rad: Vector3 = radii[p_i]
		var shade := rng.randf_range(0.82, 1.08)
		var vcol := Color(0.56 * shade, 0.47 * shade, 0.37 * shade, 1.0)
		var ring := 6
		var top := center + Vector3(rng.randf_range(-0.01, 0.01), rad.y, rng.randf_range(-0.01, 0.01))
		var bot := center + Vector3(0.0, -rad.y * 0.45, 0.0)
		var mid_pts: Array[Vector3] = []
		for k in ring:
			var ang := float(k) / float(ring) * TAU + rng.randf_range(-0.18, 0.18)
			var rr := rng.randf_range(0.84, 1.16)
			mid_pts.append(center + Vector3(cos(ang) * rad.x * rr, rng.randf_range(-0.006, 0.008), sin(ang) * rad.z * rr))
		for k in ring:
			var p0 := mid_pts[k]
			var p1 := mid_pts[(k + 1) % ring]
			var n_top := (p1 - top).cross(p0 - top).normalized()
			if n_top.y < 0.0: n_top = -n_top
			st.set_color(vcol); st.set_normal(n_top); st.set_uv(Vector2(0.5, 0.5)); st.add_vertex(top)
			st.set_color(vcol); st.set_normal(n_top); st.set_uv(Vector2(float(k) / ring, 0.0)); st.add_vertex(p0)
			st.set_color(vcol); st.set_normal(n_top); st.set_uv(Vector2(float(k + 1) / ring, 0.0)); st.add_vertex(p1)
			var n_bot := (p0 - bot).cross(p1 - bot).normalized()
			st.set_color(vcol * 0.75); st.set_normal(n_bot); st.set_uv(Vector2(0.5, 0.5)); st.add_vertex(bot)
			st.set_color(vcol * 0.75); st.set_normal(n_bot); st.set_uv(Vector2(float(k + 1) / ring, 1.0)); st.add_vertex(p1)
			st.set_color(vcol * 0.75); st.set_normal(n_bot); st.set_uv(Vector2(float(k) / ring, 1.0)); st.add_vertex(p0)
	var mesh := st.commit()
	var pm := StandardMaterial3D.new()
	pm.vertex_color_use_as_albedo = true
	pm.roughness = 0.91
	var rtex := nif.get_texture("textures\\landscape\\nv_rocks\\nv_rockcanyon01.dds")
	if rtex:
		pm.albedo_texture = rtex
		pm.albedo_color = Color(1.15, 1.12, 1.08)
		var rnrm := nif.get_texture("textures\\landscape\\nv_rocks\\nv_rockcanyon01_n.dds")
		if rnrm:
			pm.normal_enabled = true
			pm.normal_texture = rnrm
			pm.normal_scale = 0.85
	mesh.surface_set_material(0, pm)
	_pebble_mesh = mesh
	return mesh


func _scatter_micro_clutter(parent: Node3D, base_tex: String, layers: Array, pv: PackedVector3Array, pn: PackedVector3Array, pc: PackedColorArray, seed_v: int) -> void:
	var b_l := base_tex.to_lower()
	# Skip paved streets, casino floors, sidewalks, or waterbeds where desert pebbles don't belong
	for skip_kw in ["asphalt", "concrete", "sidewalk", "pavement", "floor", "carpet", "tile", "wood"]:
		if b_l.contains(skip_kw) and layers.is_empty():
			return
	var pmesh := _get_pebble_mesh()
	if pmesh == null: return
	var rng := RandomNumberGenerator.new(); rng.seed = seed_v
	var xfs: Array[Transform3D] = []
	var cols: Array[Color] = []
	for i in 120:
		var u := rng.randf() * (QUAD - 1); var v := rng.randf() * (QUAD - 1)
		var iu := mini(int(u), QUAD - 2); var iv := mini(int(v), QUAD - 2)
		var fu := u - iu; var fv := v - iv
		var a := iv * QUAD + iu
		var nrm := pn[a].lerp(pn[a + QUAD + 1], 0.5).normalized()
		if nrm.y < 0.78: continue   # skip steep cliff walls (> ~38 deg)
		var pos := pv[a].lerp(pv[a + 1], fu).lerp(pv[a + QUAD].lerp(pv[a + QUAD + 1], fu), fv)
		var vcol := pc[a].lerp(pc[a + QUAD + 1], 0.5)
		var up := nrm
		var fwd := up.cross(Vector3.RIGHT).normalized() if absf(up.x) < 0.9 else up.cross(Vector3.FORWARD).normalized()
		var side := fwd.cross(up).normalized()
		var basis := Basis(side, up, fwd) * Basis(Vector3.UP, rng.randf() * TAU)
		var sc := rng.randf_range(0.65, 1.55)
		xfs.append(Transform3D(basis.scaled(Vector3(sc, sc * rng.randf_range(0.75, 1.15), sc)), pos))
		cols.append(vcol)
	if xfs.is_empty(): return
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.mesh = pmesh
	mm.instance_count = xfs.size()
	for i in xfs.size():
		mm.set_instance_transform(i, xfs[i])
		mm.set_instance_color(i, cols[i])
	var mmi := MultiMeshInstance3D.new()
	mmi.name = "DesertMicroClutter"
	mmi.multimesh = mm
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	mmi.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_SELF
	mmi.visibility_range_end = 36.0
	mmi.visibility_range_end_margin = 10.0
	parent.add_child(mmi)


const DEFAULT_LTEX := 0xA0D


func _terrain_material(base: String, layers: Array) -> Material:
	var m := ShaderMaterial.new()
	m.shader = TERRAIN_SHADER
	var bt := nif.get_texture(base) if base != "" else null
	if bt: m.set_shader_parameter("base_tex", bt)
	var bn := nif.get_texture(base.get_basename() + "_n.dds") if base != "" else null
	if bn: m.set_shader_parameter("base_nrm", bn); m.set_shader_parameter("has_base_normal", true)
	if base != "" and nif.vfs.find_override_variant(base.get_basename() + "_p.dds", PackedStringArray(["png", "dds", "webp"])) != "":
		var bh := nif.get_texture(base.get_basename() + "_p.dds")
		if bh: m.set_shader_parameter("base_hgt", bh); m.set_shader_parameter("has_base_height", true)
	var has_n := 0
	var has_h := 0
	for i in layers.size():
		var path := String(layers[i].tex)
		var t := nif.get_texture(path) if path != "" else null
		if t: m.set_shader_parameter("l%d" % i, t)
		else: m.set_shader_parameter("l%d" % i, bt)   # failed texture: show the base, not white
		var nt := nif.get_texture(path.get_basename() + "_n.dds") if path != "" else null
		if nt:
			m.set_shader_parameter("n%d" % i, nt)
			has_n |= 1 << i
		if i < 4 and path != "" and nif.vfs.find_override_variant(path.get_basename() + "_p.dds", PackedStringArray(["png", "dds", "webp"])) != "":
			var ht := nif.get_texture(path.get_basename() + "_p.dds")
			if ht:
				m.set_shader_parameter("h%d" % i, ht)
				has_h |= 1 << i
	m.set_shader_parameter("layer_count", layers.size())
	m.set_shader_parameter("layer_has_normal", has_n)
	m.set_shader_parameter("layer_has_height", has_h)
	return m


func _material(path: String) -> Material:
	if _mat_cache.has(path): return _mat_cache[path]
	var m: Material = null
	if path != "":
		var mov := nif.vfs.find_override_variant("materials\\" + NifLoader._tex_path(path), PackedStringArray(["tres", "material"]))
		if mov != "": m = load(mov) as Material
	if m == null:
		var sm := StandardMaterial3D.new()
		sm.vertex_color_use_as_albedo = true
		sm.roughness = 0.95
		if path != "":
			sm.albedo_texture = nif.get_texture(path)
			var n_path := path.get_basename() + "_n.dds"
			var nt := nif.get_texture(n_path)
			if nt:
				sm.normal_enabled = true
				sm.normal_texture = nt
		m = sm
	_mat_cache[path] = m
	return m

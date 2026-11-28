class_name PnRemesher
extends RefCounted

## Offline Curved PN-Triangle + Seam-Safe Height Displacement Remesher.
## Converts low-poly faceted FNV rocks, cliffs, boulders, rubble piles, caves and tree trunks into
## high-poly curved + height-displaced meshes during ModelCache conversion:
##   1. Welds 3D vertex positions across ALL sibling MeshInstance3D nodes of a NIF in root-local
##      space (0.5 mm grid) so multi-part cliffs (rock body + rubble skirt + trim strip) curve and
##      displace as one watertight surface with zero cracks.
##   2. Pins open outer boundary edges (edge count == 1, e.g. terrain skirts & modular cliff snap
##      seams) to exact linear/zero-displacement curves so cliffs never lift off the ground.
##   3. Evaluates canonical symmetric Curved PN-Triangles (Vlachos et al.) using welded outward
##      normals, plus band-limited 256x256 height-map (_p.png) displacement that blends to a
##      position-only 3D rock-strata field on UV/material seam edges for 100% crack-free geometry.
##   4. Recomputes crease-aware welded smooth normals from the displaced micro-triangles and
##      regenerates MikkTSpace tangents while keeping triangle UVs completely un-warped (zero POM blur).

const PN_STRENGTH := 0.55
const WELD_SCALE := 2000.0      # 0.5 mm quantization grid
const HMAP_RES := 256           # band-limited height map resolution (prevents vertex aliasing)
const CREASE_COS := 0.45        # ~63 deg: smooth low-poly facets, keep sharp chiseled ledges

static var _hmap_cache := {}    # tex_key -> Dictionary { "data": PackedByteArray, "w": int, "h": int, "mean": float }
static var _hmap_mutex := Mutex.new()


static func is_remesh_candidate_path(p: String) -> bool:
	var s := p.to_lower().replace("/", "\\")
	if s.ends_with("_lod.nif") or s.contains("\\lod\\") or s.contains("\\markers\\") or s.contains("\\effects\\") or s.contains("\\sky\\"):
		return false
	if s.contains("architecture\\") or s.contains("weapons\\") or s.contains("armor\\") or s.contains("characters\\") or s.contains("creatures\\"):
		return false
	if s.contains("\\caves\\") and not (s.contains("door") or s.contains("vault")):
		return true
	for kw in ["rock", "cliff", "boulder", "canyon", "rubble", "quarry", "stalag", "stalac", "crater", "mound", "dirtpile", "caverock", "cavewall", "landscapestone", "snowpatch"]:
		if s.contains(kw): return true
	return false


static func _is_rock_surface_tex(d: String) -> bool:
	var s := d.to_lower().replace("/", "\\")
	if s.contains("wood") or s.contains("metal") or s.contains("sign") or s.contains("concrete") or s.contains("asphalt") or s.contains("brick") or s.contains("cloth") or s.contains("glass"):
		return false
	for kw in ["rock", "cliff", "boulder", "canyon", "rubble", "quarry", "stalag", "stalac", "crater", "mound", "dirt", "stone", "gravel", "sand", "snow", "bark"]:
		if s.contains(kw): return true
	return false


static func _get_hmap(nif: NifLoader, d_meta: String) -> Dictionary:
	if d_meta == "" or nif == null: return {}
	var key := NifLoader._tex_path(d_meta)
	_hmap_mutex.lock()
	if _hmap_cache.has(key):
		var cached: Dictionary = _hmap_cache[key]
		_hmap_mutex.unlock()
		return cached
	_hmap_mutex.unlock()

	var img: Image = null
	var stem := key.get_basename()
	var ov := nif.vfs.find_override_variant(stem + "_p.dds", PackedStringArray(["png", "dds", "jpg", "webp"]))
	if ov != "":
		var gp := ProjectSettings.globalize_path(ov) if ov.begins_with("res://") else ov
		if FileAccess.file_exists(gp):
			img = Image.load_from_file(gp)
	if img == null or img.is_empty():
		# Fallback: derive smooth macro height from band-limited diffuse luminance
		var raw: PackedByteArray = nif.vfs.read(key)
		if raw.size() > 0:
			var dds := Image.new()
			if dds.load_dds_from_buffer(raw) == OK and not dds.is_empty():
				if dds.is_compressed(): dds.decompress()
				img = dds
				img.convert(Image.FORMAT_L8)
				img.resize(64, 64, Image.INTERPOLATE_TRILINEAR)
	var out := {}
	if img != null and not img.is_empty():
		if img.is_compressed(): img.decompress()
		img.convert(Image.FORMAT_L8)
		if img.get_width() != HMAP_RES or img.get_height() != HMAP_RES:
			img.resize(HMAP_RES, HMAP_RES, Image.INTERPOLATE_TRILINEAR)
		var bytes := img.get_data()
		var w := img.get_width()
		var h := img.get_height()
		var sum_v := 0.0
		for b in bytes: sum_v += float(b)
		var mean_v := (sum_v / maxf(float(bytes.size()) * 255.0, 1.0)) if bytes.size() > 0 else 0.5
		out = {"id": key, "data": bytes, "w": w, "h": h, "mean": mean_v}

	_hmap_mutex.lock()
	_hmap_cache[key] = out
	_hmap_mutex.unlock()
	return out


static func _sample_hmap(hm: Dictionary, uv: Vector2) -> float:
	if hm.is_empty(): return 0.5
	var data: PackedByteArray = hm["data"]
	var w: int = hm["w"]
	var h: int = hm["h"]
	var u := fposmod(uv.x, 1.0) * float(w) - 0.5
	var v := fposmod(uv.y, 1.0) * float(h) - 0.5
	var x0 := posmod(floori(u), w)
	var y0 := posmod(floori(v), h)
	var x1 := (x0 + 1) % w
	var y1 := (y0 + 1) % h
	var fx := u - floorf(u)
	var fy := v - floorf(v)
	var h00 := float(data[y0 * w + x0]) / 255.0
	var h10 := float(data[y0 * w + x1]) / 255.0
	var h01 := float(data[y1 * w + x0]) / 255.0
	var h11 := float(data[y1 * w + x1]) / 255.0
	return lerpf(lerpf(h00, h10, fx), lerpf(h01, h11, fx), fy)


## Position-only zero-mean 3D rock strata field in [-0.5, 0.5] (100% continuous across UV/material seams).
static func _strata_3d(p: Vector3, freq: float) -> float:
	var q := p * freq
	var g1 := sin(q.x * 1.7 + cos(q.y * 2.3 + q.z * 1.3)) * cos(q.z * 1.9 + sin(q.y * 1.5))
	var g2 := sin(q.x * 3.9 - q.z * 3.1 + cos(q.y * 4.7)) * 0.45
	return clampf((g1 + g2) * 0.34, -0.5, 0.5)


static func _edge_key(a: int, b: int) -> int:
	var lo := mini(a, b)
	var hi := maxi(a, b)
	return (lo << 32) | (hi & 0xFFFFFFFF)


## Canonical cubic PN edge control points ordered (lo -> hi) for bit-identical seam evaluation.
static func _eval_edge_cubic(p_lo: Vector3, s_lo: Vector3, p_hi: Vector3, s_hi: Vector3, is_open: bool, t: float) -> Vector3:
	if is_open:
		return p_lo.lerp(p_hi, t)
	var e := p_hi - p_lo
	var el := e.length()
	var lim := 0.35 * el
	var w01 := clampf(e.dot(s_lo), -lim, lim) * PN_STRENGTH
	var w10 := clampf((-e).dot(s_hi), -lim, lim) * PN_STRENGTH
	var b21 := (2.0 * p_lo + p_hi - w01 * s_lo) / 3.0
	var b12 := (2.0 * p_hi + p_lo - w10 * s_hi) / 3.0
	var omt := 1.0 - t
	return (omt * omt * omt) * p_lo + (3.0 * omt * omt * t) * b21 + (3.0 * omt * t * t) * b12 + (t * t * t) * p_hi


static func _ctrl_pair(pa: Vector3, sa: Vector3, wa: int, pb: Vector3, sb: Vector3, wb: int, is_open: bool) -> Array[Vector3]:
	if is_open:
		return [(2.0 * pa + pb) / 3.0, (2.0 * pb + pa) / 3.0]
	if wa <= wb:
		var e := pb - pa
		var lim := 0.35 * e.length()
		var w01 := clampf(e.dot(sa), -lim, lim) * PN_STRENGTH
		var w10 := clampf((-e).dot(sb), -lim, lim) * PN_STRENGTH
		return [(2.0 * pa + pb - w01 * sa) / 3.0, (2.0 * pb + pa - w10 * sb) / 3.0]
	else:
		var e := pa - pb
		var lim := 0.35 * e.length()
		var w01 := clampf(e.dot(sb), -lim, lim) * PN_STRENGTH
		var w10 := clampf((-e).dot(sa), -lim, lim) * PN_STRENGTH
		var c_lo := (2.0 * pb + pa - w01 * sb) / 3.0
		var c_hi := (2.0 * pa + pb - w10 * sa) / 3.0
		return [c_hi, c_lo]


static func _xform_to_root(n: Node3D, root: Node3D) -> Transform3D:
	var xf := Transform3D.IDENTITY
	var cur: Node = n
	while cur != null and cur != root:
		if cur is Node3D:
			xf = (cur as Node3D).transform * xf
		cur = cur.get_parent()
	return xf


## Remeshes eligible low-poly rock/cliff/rubble surfaces on `root` in-place. Returns true if modified.
static func remesh_model(root: Node3D, nif: NifLoader, model_key: String = "") -> bool:
	if root == null: return false
	var path_match := is_remesh_candidate_path(model_key)

	# Collect static opaque/cutout triangle surfaces across root
	var jobs := []   # Dictionary per surface
	var total_tris := 0
	var any_rock_tex := false
	for mi: MeshInstance3D in root.find_children("*", "MeshInstance3D", true, false):
		if mi.mesh == null or not (mi.mesh is ArrayMesh): continue
		if mi.skin != null or mi.has_meta("fnv_skinned") or mi.has_meta("fnv_helper"): continue
		var am := mi.mesh as ArrayMesh
		if am.get_blend_shape_count() > 0: continue
		var xf := _xform_to_root(mi, root)
		for si in am.get_surface_count():
			if am.surface_get_primitive_type(si) != Mesh.PRIMITIVE_TRIANGLES: continue
			var sm := am.surface_get_material(si) as ShaderMaterial
			if sm == null or sm.shader == null: continue
			var sp := sm.shader.resource_path
			if not (sp.ends_with("fnv_lit_opaque.gdshader") or sp.ends_with("fnv_lit_cutout.gdshader")): continue
			var d_meta := String(sm.get_meta("fnv_diffuse", ""))
			var is_rt := _is_rock_surface_tex(d_meta)
			if not path_match and not is_rt: continue
			if is_rt: any_rock_tex = true
			var arr := am.surface_get_arrays(si)
			var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
			var nrms: PackedVector3Array = arr[Mesh.ARRAY_NORMAL]
			var uvs: PackedVector2Array = arr[Mesh.ARRAY_TEX_UV]
			var idx: PackedInt32Array = arr[Mesh.ARRAY_INDEX]
			if verts.size() < 3 or nrms.size() != verts.size() or uvs.size() != verts.size(): continue
			if idx.is_empty():
				idx.resize(verts.size())
				for vi in verts.size(): idx[vi] = vi
			var nt := idx.size() / 3
			if nt < 4: continue
			total_tris += nt
			var cols: PackedColorArray = arr[Mesh.ARRAY_COLOR] if arr[Mesh.ARRAY_COLOR] != null else PackedColorArray()
			jobs.append({
				"mi": mi, "am": am, "si": si, "sm": sm, "xf": xf, "inv_xf": xf.affine_inverse(),
				"verts": verts, "nrms": nrms, "uvs": uvs, "cols": cols, "idx": idx,
				"d_meta": d_meta, "hmap": _get_hmap(nif, d_meta),
			})

	if jobs.is_empty() or not (path_match or any_rock_tex) or total_tris > 6500:
		return false

	var subdiv := 4 if total_tris <= 700 else (3 if total_tris <= 2600 else 2)

	# Pass 1: Weld 3D positions in root space across ALL sibling surfaces so multi-material cliffs stay seamless
	var wp_map := {}           # Vector3i -> wp_id
	var wp_pos := PackedVector3Array()
	var wp_nrm := PackedVector3Array()
	var wp_uv_first := []      # [hmap_id, Vector2]
	var wp_uv_seam := PackedByteArray()
	var edge_cnt := {}         # edge_key -> int
	var edge_uv_first := {}    # edge_key -> [hmap_id, uv_lo, uv_hi]
	var edge_uv_seam := {}     # edge_key -> true
	var edge_len_sum := 0.0
	var edge_len_n := 0

	for j in jobs:
		var xf: Transform3D = j["xf"]
		var bas := xf.basis
		var verts: PackedVector3Array = j["verts"]
		var nrms: PackedVector3Array = j["nrms"]
		var uvs: PackedVector2Array = j["uvs"]
		var idx: PackedInt32Array = j["idx"]
		var hm: Dictionary = j["hmap"]
		var hm_id: String = hm.get("id", j["d_meta"])

		var v_wp := PackedInt32Array(); v_wp.resize(verts.size())
		var v_pr := PackedVector3Array(); v_pr.resize(verts.size())
		var v_nr := PackedVector3Array(); v_nr.resize(verts.size())
		for vi in verts.size():
			var pr := xf * verts[vi]
			var nr := (bas * nrms[vi]).normalized()
			v_pr[vi] = pr
			v_nr[vi] = nr
			var qk := Vector3i(roundi(pr.x * WELD_SCALE), roundi(pr.y * WELD_SCALE), roundi(pr.z * WELD_SCALE))
			var wid: int = wp_map.get(qk, -1)
			if wid < 0:
				wid = wp_pos.size()
				wp_map[qk] = wid
				wp_pos.append(pr)
				wp_nrm.append(Vector3.ZERO)
				wp_uv_first.append([hm_id, uvs[vi]])
				wp_uv_seam.append(0)
			else:
				var fuv: Array = wp_uv_first[wid]
				if fuv[0] != hm_id or (uvs[vi] - (fuv[1] as Vector2)).length_squared() > 1e-6:
					wp_uv_seam[wid] = 1
			v_wp[vi] = wid
		j["v_wp"] = v_wp
		j["v_pr"] = v_pr
		j["v_nr"] = v_nr

		for ti in range(0, idx.size(), 3):
			var i0 := idx[ti]; var i1 := idx[ti + 1]; var i2 := idx[ti + 2]
			var w0 := v_wp[i0]; var w1 := v_wp[i1]; var w2 := v_wp[i2]
			if w0 == w1 or w1 == w2 or w2 == w0: continue
			var p0 := v_pr[i0]; var p1 := v_pr[i1]; var p2 := v_pr[i2]
			var fn := (p1 - p0).cross(p2 - p0)
			if fn.dot(v_nr[i0] + v_nr[i1] + v_nr[i2]) < 0.0:
				fn = -fn
			wp_nrm[w0] += fn; wp_nrm[w1] += fn; wp_nrm[w2] += fn
			edge_len_sum += p0.distance_to(p1) + p1.distance_to(p2) + p2.distance_to(p0)
			edge_len_n += 3

			var tri_w := [w0, w1, w2]
			var tri_uv := [uvs[i0], uvs[i1], uvs[i2]]
			for e_i in 3:
				var e_j := (e_i + 1) % 3
				var wa: int = tri_w[e_i]; var wb: int = tri_w[e_j]
				var ek := _edge_key(wa, wb)
				edge_cnt[ek] = int(edge_cnt.get(ek, 0)) + 1
				var uv_lo: Vector2 = tri_uv[e_i] if wa < wb else tri_uv[e_j]
				var uv_hi: Vector2 = tri_uv[e_j] if wa < wb else tri_uv[e_i]
				if not edge_uv_first.has(ek):
					edge_uv_first[ek] = [hm_id, uv_lo, uv_hi]
				else:
					var ef: Array = edge_uv_first[ek]
					if ef[0] != hm_id or (uv_lo - (ef[1] as Vector2)).length_squared() > 1e-6 or (uv_hi - (ef[2] as Vector2)).length_squared() > 1e-6:
						edge_uv_seam[ek] = true

	if edge_len_n == 0: return false
	for wid in wp_nrm.size():
		var n := wp_nrm[wid]
		wp_nrm[wid] = n.normalized() if n.length_squared() > 1e-12 else Vector3.UP

	var wp_open := PackedByteArray(); wp_open.resize(wp_pos.size())
	var edge_open := {}
	for ek in edge_cnt.keys():
		if int(edge_cnt[ek]) == 1:
			edge_open[ek] = true
			var lo := int((ek >> 32) & 0xFFFFFFFF)
			var hi := int(ek & 0xFFFFFFFF)
			if lo >= 0 and lo < wp_open.size(): wp_open[lo] = 1
			if hi >= 0 and hi < wp_open.size(): wp_open[hi] = 1

	var mean_edge := edge_len_sum / float(edge_len_n)
	var disp_amp := clampf(mean_edge * 0.105, 0.014, 0.11)
	var strata_freq := clampf(1.8 / maxf(mean_edge, 0.25), 0.45, 3.8)

	# Pass 2: Curved PN-Triangle subdivision + seam-safe height displacement in root space
	var grid_v_per_tri := (subdiv + 1) * (subdiv + 2) / 2
	for j in jobs:
		var idx: PackedInt32Array = j["idx"]
		var uvs: PackedVector2Array = j["uvs"]
		var cols: PackedColorArray = j["cols"]
		var has_cols := cols.size() == (j["verts"] as PackedVector3Array).size()
		var v_wp: PackedInt32Array = j["v_wp"]
		var v_nr: PackedVector3Array = j["v_nr"]
		var hm: Dictionary = j["hmap"]
		var hm_mean: float = hm.get("mean", 0.5)

		var out_pr := PackedVector3Array()
		var out_orig_nr := PackedVector3Array()
		var out_uv := PackedVector2Array()
		var out_col := PackedColorArray()
		var out_idx := PackedInt32Array()

		# Row offsets in barycentric grid: row r (r = 0..subdiv, i = subdiv - r) has (r + 1) vertices (j = 0..r)
		var row_off := PackedInt32Array(); row_off.resize(subdiv + 1)
		var acc := 0
		for r in range(subdiv + 1):
			row_off[r] = acc
			acc += r + 1

		for ti in range(0, idx.size(), 3):
			var i0 := idx[ti]; var i1 := idx[ti + 1]; var i2 := idx[ti + 2]
			var w0 := v_wp[i0]; var w1 := v_wp[i1]; var w2 := v_wp[i2]
			if w0 == w1 or w1 == w2 or w2 == w0: continue

			var p0 := wp_pos[w0]; var p1 := wp_pos[w1]; var p2 := wp_pos[w2]
			var s0 := wp_nrm[w0]; var s1 := wp_nrm[w1]; var s2 := wp_nrm[w2]
			var n0 := v_nr[i0]; var n1 := v_nr[i1]; var n2 := v_nr[i2]
			var uv0 := uvs[i0]; var uv1 := uvs[i1]; var uv2 := uvs[i2]
			var c0 := cols[i0] if has_cols else Color.WHITE
			var c1 := cols[i1] if has_cols else Color.WHITE
			var c2 := cols[i2] if has_cols else Color.WHITE

			var ek01 := _edge_key(w0, w1); var open01: bool = edge_open.has(ek01); var seam01: bool = edge_uv_seam.has(ek01)
			var ek12 := _edge_key(w1, w2); var open12: bool = edge_open.has(ek12); var seam12: bool = edge_uv_seam.has(ek12)
			var ek20 := _edge_key(w2, w0); var open20: bool = edge_open.has(ek20); var seam20: bool = edge_uv_seam.has(ek20)

			var op0 := 0.0 if wp_open[w0] != 0 else 1.0
			var op1 := 0.0 if wp_open[w1] != 0 else 1.0
			var op2 := 0.0 if wp_open[w2] != 0 else 1.0
			var us0 := 0.0 if wp_uv_seam[w0] != 0 else 1.0
			var us1 := 0.0 if wp_uv_seam[w1] != 0 else 1.0
			var us2 := 0.0 if wp_uv_seam[w2] != 0 else 1.0

			var cp01 := _ctrl_pair(p0, s0, w0, p1, s1, w1, open01)
			var cp12 := _ctrl_pair(p1, s1, w1, p2, s2, w2, open12)
			var cp20 := _ctrl_pair(p2, s2, w2, p0, s0, w0, open20)
			var b210 := cp01[0]; var b120 := cp01[1]
			var b021 := cp12[0]; var b012 := cp12[1]
			var b102 := cp20[0]; var b201 := cp20[1]
			var e_avg := (b210 + b120 + b021 + b012 + b102 + b201) / 6.0
			var v_avg := (p0 + p1 + p2) / 3.0
			var tri_open := minf(op0, minf(op1, op2))
			var b111 := e_avg + (e_avg - v_avg) * (0.5 * PN_STRENGTH * tri_open)

			var base_v := out_pr.size()
			for r in range(subdiv + 1):
				var gi := subdiv - r
				for gj in range(r + 1):
					var gk := r - gj
					var u := float(gi) / float(subdiv)
					var v := float(gj) / float(subdiv)
					var w := float(gk) / float(subdiv)

					var p_pn: Vector3
					var s_dir: Vector3
					var open_w: float
					var uv_w: float

					# Exact canonical evaluation at corners and shared edges for 100% bit-identical seams
					if gi == subdiv:
						p_pn = p0; s_dir = s0; open_w = op0; uv_w = us0
					elif gj == subdiv:
						p_pn = p1; s_dir = s1; open_w = op1; uv_w = us1
					elif gk == subdiv:
						p_pn = p2; s_dir = s2; open_w = op2; uv_w = us2
					elif gk == 0:
						var tc := float(gj) / float(subdiv) if w0 < w1 else float(gi) / float(subdiv)
						var plo := p0 if w0 < w1 else p1; var phi := p1 if w0 < w1 else p0
						var slo := s0 if w0 < w1 else s1; var shi := s1 if w0 < w1 else s0
						var olo := op0 if w0 < w1 else op1; var ohi := op1 if w0 < w1 else op0
						var ulo := us0 if w0 < w1 else us1; var uhi := us1 if w0 < w1 else us0
						p_pn = _eval_edge_cubic(plo, slo, phi, shi, open01, tc)
						s_dir = slo.lerp(shi, tc).normalized()
						open_w = 0.0 if open01 else lerpf(olo, ohi, tc)
						uv_w = 0.0 if seam01 else lerpf(ulo, uhi, tc)
					elif gi == 0:
						var tc := float(gk) / float(subdiv) if w1 < w2 else float(gj) / float(subdiv)
						var plo := p1 if w1 < w2 else p2; var phi := p2 if w1 < w2 else p1
						var slo := s1 if w1 < w2 else s2; var shi := s2 if w1 < w2 else s1
						var olo := op1 if w1 < w2 else op2; var ohi := op2 if w1 < w2 else op1
						var ulo := us1 if w1 < w2 else us2; var uhi := us2 if w1 < w2 else us1
						p_pn = _eval_edge_cubic(plo, slo, phi, shi, open12, tc)
						s_dir = slo.lerp(shi, tc).normalized()
						open_w = 0.0 if open12 else lerpf(olo, ohi, tc)
						uv_w = 0.0 if seam12 else lerpf(ulo, uhi, tc)
					elif gj == 0:
						var tc := float(gi) / float(subdiv) if w2 < w0 else float(gk) / float(subdiv)
						var plo := p2 if w2 < w0 else p0; var phi := p0 if w2 < w0 else p2
						var slo := s2 if w2 < w0 else s0; var shi := s0 if w2 < w0 else s2
						var olo := op2 if w2 < w0 else op0; var ohi := op0 if w2 < w0 else op2
						var ulo := us2 if w2 < w0 else us0; var uhi := us0 if w2 < w0 else us2
						p_pn = _eval_edge_cubic(plo, slo, phi, shi, open20, tc)
						s_dir = slo.lerp(shi, tc).normalized()
						open_w = 0.0 if open20 else lerpf(olo, ohi, tc)
						uv_w = 0.0 if seam20 else lerpf(ulo, uhi, tc)
					else:
						p_pn = (u * u * u) * p0 + (v * v * v) * p1 + (w * w * w) * p2 \
							+ 3.0 * (u * u * v) * b210 + 3.0 * (u * v * v) * b120 \
							+ 3.0 * (v * v * w) * b021 + 3.0 * (v * w * w) * b012 \
							+ 3.0 * (w * w * u) * b102 + 3.0 * (w * u * u) * b201 \
							+ 6.0 * (u * v * w) * b111
						s_dir = (u * s0 + v * s1 + w * s2).normalized()
						open_w = u * op0 + v * op1 + w * op2
						uv_w = clampf(u * us0 + v * us1 + w * us2 + 4.0 * u * v * w, 0.0, 1.0)

					var uv_cur := uv0 * u + uv1 * v + uv2 * w
					var h3 := _strata_3d(p_pn, strata_freq)
					var dh := h3 * 0.48
					if not hm.is_empty() and uv_w > 0.001:
						var huv := _sample_hmap(hm, uv_cur) - hm_mean
						dh = lerpf(dh, huv + h3 * 0.16, uv_w)
					var p_disp := p_pn + s_dir * (dh * disp_amp * open_w)

					out_pr.append(p_disp)
					out_orig_nr.append((n0 * u + n1 * v + n2 * w).normalized())
					out_uv.append(uv_cur)
					if has_cols: out_col.append(c0 * u + c1 * v + c2 * w)

			# Emit subdiv^2 sub-triangles preserving exact original winding (0 -> 1 -> 2)
			for r in range(subdiv):
				var r0 := base_v + row_off[r]
				var r1 := base_v + row_off[r + 1]
				for c in range(r + 1):
					# Down-pointing sub-triangle: (r,c) -> (r+1,c+1) -> (r+1,c)? Check:
					# At subdiv=1: r=0,c=0: (0,0)=v0, (1,0)=v2 (gk=1,gj=0), (1,1)=v1 (gk=0,gj=1)
					# Original winding is (v0, v1, v2) = ((0,0), (1,1), (1,0))!
					out_idx.append(r0 + c)
					out_idx.append(r1 + c + 1)
					out_idx.append(r1 + c)
					if c < r:
						out_idx.append(r0 + c)
						out_idx.append(r0 + c + 1)
						out_idx.append(r1 + c + 1)

		j["out_pr"] = out_pr
		j["out_orig_nr"] = out_orig_nr
		j["out_uv"] = out_uv
		j["out_col"] = out_col
		j["out_idx"] = out_idx
		j["has_cols"] = has_cols

	# Pass 3: Recompute smooth crease-aware normals in root space across ALL displaced surfaces
	var disp_buckets := {}   # Vector3i -> Array of [orig_nrm_rep, accum_nrm]
	for j in jobs:
		var out_pr: PackedVector3Array = j["out_pr"]
		var out_orig_nr: PackedVector3Array = j["out_orig_nr"]
		var out_idx: PackedInt32Array = j["out_idx"]
		var v_bref := []     # [bucket_list, slot_idx]
		v_bref.resize(out_pr.size())
		for vi in out_pr.size():
			var pr := out_pr[vi]
			var onr := out_orig_nr[vi]
			var qk := Vector3i(roundi(pr.x * WELD_SCALE), roundi(pr.y * WELD_SCALE), roundi(pr.z * WELD_SCALE))
			var blist: Array = disp_buckets.get(qk, [])
			if blist.is_empty():
				blist = [[onr, Vector3.ZERO]]
				disp_buckets[qk] = blist
				v_bref[vi] = [blist, 0]
			else:
				var best_s := -1
				var best_d := CREASE_COS
				for s in blist.size():
					var d := onr.dot(blist[s][0] as Vector3)
					if d >= best_d:
						best_d = d; best_s = s
				if best_s < 0:
					best_s = blist.size()
					blist.append([onr, Vector3.ZERO])
				v_bref[vi] = [blist, best_s]
		j["v_bref"] = v_bref

		for ti in range(0, out_idx.size(), 3):
			var a := out_idx[ti]; var b := out_idx[ti + 1]; var c := out_idx[ti + 2]
			var fn := (out_pr[b] - out_pr[a]).cross(out_pr[c] - out_pr[a])
			if fn.dot(out_orig_nr[a] + out_orig_nr[b] + out_orig_nr[c]) < 0.0:
				fn = -fn
			var ra: Array = v_bref[a]; (ra[0] as Array)[ra[1]][1] += fn
			var rb: Array = v_bref[b]; (rb[0] as Array)[rb[1]][1] += fn
			var rc: Array = v_bref[c]; (rc[0] as Array)[rc[1]][1] += fn

	for blist: Array in disp_buckets.values():
		for entry: Array in blist:
			var acc_n: Vector3 = entry[1]
			entry[1] = acc_n.normalized() if acc_n.length_squared() > 1e-14 else (entry[0] as Vector3)

	# Pass 4: Write remeshed surfaces + MikkTSpace tangents back to each MeshInstance3D
	var by_mi := {}
	for j in jobs:
		var mi: MeshInstance3D = j["mi"]
		if not by_mi.has(mi): by_mi[mi] = []
		(by_mi[mi] as Array).append(j)

	for mi: MeshInstance3D in by_mi.keys():
		var old_am := mi.mesh as ArrayMesh
		var surf_jobs: Array = by_mi[mi]
		var job_by_si := {}
		for j in surf_jobs: job_by_si[int(j["si"])] = j

		var new_am := ArrayMesh.new()
		for si in old_am.get_surface_count():
			if not job_by_si.has(si):
				new_am.add_surface_from_arrays(old_am.surface_get_primitive_type(si), old_am.surface_get_arrays(si))
				new_am.surface_set_material(new_am.get_surface_count() - 1, old_am.surface_get_material(si))
				continue
			var j: Dictionary = job_by_si[si]
			var out_pr: PackedVector3Array = j["out_pr"]
			var out_idx: PackedInt32Array = j["out_idx"]
			if out_pr.is_empty() or out_idx.is_empty(): continue
			var inv_xf: Transform3D = j["inv_xf"]
			var inv_bas := inv_xf.basis
			var out_uv: PackedVector2Array = j["out_uv"]
			var out_col: PackedColorArray = j["out_col"]
			var has_cols: bool = j["has_cols"]
			var v_bref: Array = j["v_bref"]

			var loc_v := PackedVector3Array(); loc_v.resize(out_pr.size())
			var loc_n := PackedVector3Array(); loc_n.resize(out_pr.size())
			for vi in out_pr.size():
				loc_v[vi] = inv_xf * out_pr[vi]
				var ref_e: Array = v_bref[vi]
				var nr_root: Vector3 = (ref_e[0] as Array)[ref_e[1]][1]
				loc_n[vi] = (inv_bas * nr_root).normalized()

			var st := SurfaceTool.new()
			st.begin(Mesh.PRIMITIVE_TRIANGLES)
			for vi in loc_v.size():
				st.set_normal(loc_n[vi])
				st.set_uv(out_uv[vi])
				if has_cols: st.set_color(out_col[vi])
				st.add_vertex(loc_v[vi])
			for ii in out_idx:
				st.add_index(ii)
			st.deindex()
			st.index()
			st.generate_tangents()
			st.commit(new_am)
			new_am.surface_set_material(new_am.get_surface_count() - 1, j["sm"] as Material)
		if new_am.get_surface_count() > 0:
			mi.mesh = new_am

	var grid_info := grid_v_per_tri
	if grid_info < 0: return false
	return true

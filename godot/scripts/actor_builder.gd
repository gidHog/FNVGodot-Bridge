class_name ActorBuilder
extends RefCounted
## Builds and poses mirrored actors (protocol chunks ACTOR_DEF / ACTOR_POSE).
##
## Layout per actor (all at the world origin, identity transforms):
##   Actor_<id> (Node3D)
##     Skeleton3D      flat: every game bone is a root bone; its pose IS its world transform
##       <skinned MeshInstance3D from body/armor NIFs, binds resolved by bone name>
##     Rigid (Node3D)  memory-captured meshes (FaceGen head, hair, eyes, weapon...) posed per frame

var nif: NifLoader
var _rigid_mat_cache := {}


func _init(p_nif: NifLoader) -> void:
	nif = p_nif


static func _str16(p: PackedByteArray, o: int) -> Array:
	var n := p.decode_u16(o)
	return [p.slice(o + 2, o + 2 + n).get_string_from_ascii(), o + 2 + n]


## Parses one ACTOR_DEF entry at o. Returns [ref_id, Node3D, next_offset].
func build(p: PackedByteArray, o: int, base_id := 0) -> Array:
	var ref_id := p.decode_u32(o); o += 4
	_face_texture = _facemod_path(base_id)
	_skin_tone = _tone_from_facemod(_face_texture)
	var root := Node3D.new()
	root.name = "Actor_%08X" % ref_id
	var skel := Skeleton3D.new()
	skel.name = "Skeleton3D"
	root.add_child(skel)
	var nb := p.decode_u16(o); o += 2
	var used := {}
	for i in nb:
		var r := _str16(p, o); o = r[1]
		var bname: String = r[0]
		# keep indices aligned with the pose stream; duplicates get a suffix (skins bind the first)
		if used.has(bname): bname = "%s#%d" % [bname, i]
		used[bname] = true
		skel.add_bone(bname)
	var ns := p.decode_u16(o); o += 2
	var parts := []
	for i in ns:
		var a := _str16(p, o); o = a[1]
		var b := _str16(p, o); o = b[1]
		var nt := p.decode_u16(o); o += 2
		var tex := {}  # lowercase validated geometry name -> [diffuse, normal]
		for k in nt:
			var g := _str16(p, o); o = g[1]
			var dd := _str16(p, o); o = dd[1]
			var nn := _str16(p, o); o = nn[1]
			tex[String(g[0]).validate_node_name().to_lower()] = [dd[0], nn[0]]
		parts.append([a[0], b[0], tex])
	for part in parts:
		if String(part[0]).begins_with("animobj:"): continue
		if not String(part[0]).begins_with("attach:"): _attach_skinned(skel, part[1], part[2])
	var rigid := Node3D.new()
	rigid.name = "Rigid"
	root.add_child(rigid)
	var nr := p.decode_u16(o); o += 2
	for i in nr:
		var r := _read_rigid(p, o)
		o = r[1]
		var mi: MeshInstance3D = r[0]
		if mi.has_meta("fnv_skinned"):
			# skinned FaceGen face: lives under the skeleton; keep a slot so pose indices line up
			skel.add_child(mi)
			mi.skeleton = NodePath("..")
			var slot := Node3D.new(); slot.name = "slot_" + String(mi.name)
			rigid.add_child(slot)
		else:
			rigid.add_child(mi)
	# rigid biped parts (weapons, hats) last: skip any the live capture above already delivered
	var have := {}
	for c in rigid.get_children(): have[String(c.name).to_lower()] = true
	for part in parts:
		if String(part[0]).begins_with("attach:"): _attach_rigid(skel, String(part[0]).substr(7), part[1], have)
		elif String(part[0]).begins_with("animobj:"):
			# animation prop: "animobj:<bone>|<mesh name>" -> the ANIO model containing that mesh
			var spec := String(part[0]).substr(8).split("|")
			var model := anim_object_model(spec[1]) if spec.size() == 2 else ""
			if model != "": _attach_rigid(skel, spec[0], model, have)
			elif spec.size() == 2: push_warning("[actor] animation prop not found for mesh " + spec[1])
	root.set_meta("parts", parts)
	return [ref_id, root, o]


var _face_texture := ""
var _skin_tone := Vector3.ONE      # body/hand tone multiplier of the actor being built
static var _tone_cache := {}


## The NPC's skin tone as the game applies it to the body: 2 x the FaceGen tint map, taken as the
## median of the face map centre (eyebrows, lips and stubble don't pull it) - the body's own runtime
## FaceGen map isn't on disk. Without it every body used the light default: dark faces on light necks.
func _tone_from_facemod(path: String) -> Vector3:
	if path == "":
		# Player / 1st-person hands have no pre-baked facemods/*.dds on disk; FNV base skin maps
		# (handmale.dds) are authored bright pink-white for MODULATE2X tinting (~0.83 neutral desert tan).
		return Vector3(0.83, 0.78, 0.73)
	if _tone_cache.has(path): return _tone_cache[path]
	var v := Vector3.ONE
	var t := nif.get_texture(path)
	var img := t.get_image() if t else null
	if img:
		img = img.duplicate()
		if img.is_compressed(): img.decompress()
		img.clear_mipmaps()
		img.resize(32, 32, Image.INTERPOLATE_BILINEAR)
		var rs := PackedFloat32Array(); var gs := PackedFloat32Array(); var bs := PackedFloat32Array()
		for y in range(4, 28):
			for x in range(4, 28):
				var c := img.get_pixel(x, y)
				rs.append(c.r); gs.append(c.g); bs.append(c.b)
		rs.sort(); gs.sort(); bs.sort()
		var m := rs.size() / 2
		v = (Vector3(rs[m], gs[m], bs[m]) * 2.0).clamp(Vector3(0.35, 0.35, 0.35), Vector3(1.4, 1.4, 1.4))
	_tone_cache[path] = v
	return v
var _load_order := PackedStringArray()


## Pre-baked per-NPC FaceGen texture: textures\charactersacemods\<plugin>\<00xxxxxx>_0.dds
func _facemod_path(base_id: int) -> String:
	if base_id == 0: return ""
	if _load_order.is_empty(): _load_order = nif.vfs._load_order()
	var idx := base_id >> 24
	if idx >= _load_order.size(): return ""
	var path := "textures/characters/facemods/%s/%08x_0.dds" % [_load_order[idx].to_lower(), base_id & 0xFFFFFF]
	return path if nif.vfs.exists(path) else ""


var esm: EsmIndex                  # set by the bridge (ANIO models)
static var _anio_by_mesh := {}     # lowercase mesh name -> ANIO model path
const ANIO_INDEX := "user://fnv_cache/anio_index.json"


## Which ANIO model contains a mesh of this name (built once from the ANIO records, cached).
func anim_object_model(mesh_name: String) -> String:
	if _anio_by_mesh.is_empty():
		if FileAccess.file_exists(ANIO_INDEX):
			var j = JSON.parse_string(FileAccess.get_file_as_string(ANIO_INDEX))
			if j is Dictionary: _anio_by_mesh = j
		if _anio_by_mesh.is_empty() and esm and esm.ready:
			for path in esm.anio_models():
				var m := nif.instantiate_model(path, true)
				if m == null: continue
				for mi: MeshInstance3D in m.find_children("*", "MeshInstance3D", true, false):
					var nm := String(mi.name).to_lower()
					if not _anio_by_mesh.has(nm): _anio_by_mesh[nm] = path
					var base := nm.get_slice("_", 0)   # loader suffixes "_0" for unnamed parts
					if not _anio_by_mesh.has(base): _anio_by_mesh[base] = path
				m.free()
			var f := FileAccess.open(ANIO_INDEX, FileAccess.WRITE)
			if f: f.store_string(JSON.stringify(_anio_by_mesh)); f.close()
	var k := mesh_name.validate_node_name().to_lower()
	return String(_anio_by_mesh.get(k, _anio_by_mesh.get(mesh_name.to_lower(), "")))


## Rigid biped parts (weapons, hats): the model file is loaded and hung on the bone the game
## parented it to (e.g. "Weapon"), so it follows the hand.
func _attach_rigid(skel: Skeleton3D, bone: String, path: String, have := {}) -> void:
	var bi := skel.find_bone(bone)
	if bi < 0: bi = skel.find_bone("Bip01 R Hand")
	if bi < 0: return
	var model := nif.instantiate_model(path)
	if model == null:
		push_warning("actor part not found: " + path)
		return
	for mi: MeshInstance3D in model.find_children("*", "MeshInstance3D", true, false):
		if have.has(String(mi.name).to_lower()) or have.has(String(mi.name).to_lower().replace("_", ":")):
			model.free()   # already there (live capture): no second copy
			return
	var ba := BoneAttachment3D.new()
	ba.name = "attach_" + bone.validate_node_name()
	ba.bone_idx = bi
	skel.add_child(ba)
	ba.add_child(model)


## A rigid mesh inside a part file: the game attaches the part's nodes to the skeleton node of
## the same name (Securitron "Screen01Root"), so find the nearest ancestor that is a bone.
func _attach_rigid_mesh(skel: Skeleton3D, model: Node, mi: MeshInstance3D) -> void:
	var xf := Transform3D.IDENTITY
	var node: Node = mi
	while node != null:
		var bi := skel.find_bone(String(node.name)) if node != mi else -1
		if bi >= 0:
			var key := "attach_" + String(node.name).validate_node_name()
			var ba := skel.get_node_or_null(key) as BoneAttachment3D
			if ba == null:
				ba = BoneAttachment3D.new(); ba.name = key; ba.bone_idx = bi
				skel.add_child(ba)
			mi.get_parent().remove_child(mi)
			mi.transform = xf
			ba.add_child(mi)
			return
		if node == model: return
		xf = (node as Node3D).transform * xf if node is Node3D else xf
		node = node.get_parent()


func _attach_skinned(skel: Skeleton3D, path: String, live_tex := {}) -> void:
	var model := nif.instantiate_model(path)
	if model == null:
		push_warning("actor part not found: " + path)
		return
	for mi: MeshInstance3D in model.find_children("*", "MeshInstance3D", true, false):
		if not mi.has_meta("fnv_skinned"):
			_attach_rigid_mesh(skel, model, mi)   # screens, lamps etc.: hang on the matching skeleton node
			continue
		if String(mi.get_meta("fnv_diffuse", "")).contains("meatcap"): continue  # dismemberment caps
		var key := String(mi.name).to_lower()
		if live_tex.has(key):
			# the game's live textures (race skin, armor texture swaps) win over the NIF's
			var t: Array = live_tex[key]
			var base := mi.mesh.surface_get_material(0)
			var mat: Material
			if NifLoader.is_skin_texture(t[0]):   # race skin (body, hands): modern skin shader
				mat = _skin_mat(t[0], t[1])
			elif base is ShaderMaterial:
				mat = base.duplicate()
				mat.set_shader_parameter("tex_diffuse", nif.get_texture(t[0]))
				var lnt := nif.get_texture(t[1]) if t[1] != "" else null
				if lnt: mat.set_shader_parameter("tex_normal", lnt); mat.set_shader_parameter("has_normal", true)
			elif base is StandardMaterial3D:
				mat = _retexture(base, t[0], t[1])
			else:
				mat = _rigid_material(t[0], t[1], false)
			mi.set_surface_override_material(0, mat)
		mi.get_parent().remove_child(mi)
		mi.transform = Transform3D.IDENTITY
		skel.add_child(mi)
		mi.skeleton = NodePath("..")
	model.free()


func _skin_mat(diffuse: String, normal: String) -> Material:
	var key := "skin|" + diffuse + "|" + normal + "|" + str(_skin_tone)
	if _rigid_mat_cache.has(key): return _rigid_mat_cache[key]
	var m := ShaderMaterial.new()
	m.shader = NifLoader.SKIN_SHADER
	m.set_shader_parameter("tone", _skin_tone)
	m.set_shader_parameter("tex_diffuse", nif.get_texture(diffuse))
	var nt := nif.get_texture(normal) if normal != "" else null
	if nt: m.set_shader_parameter("tex_normal", nt); m.set_shader_parameter("has_normal", true)
	m.set_meta("fnv_diffuse", diffuse.to_lower())
	_rigid_mat_cache[key] = m
	return m


func _retexture(base: StandardMaterial3D, diffuse: String, normal: String) -> Material:
	var key := "re|" + str(base.get_instance_id()) + "|" + diffuse + "|" + normal
	if _rigid_mat_cache.has(key): return _rigid_mat_cache[key]
	var mov := nif.vfs.find_override_variant("materials\\" + NifLoader._tex_path(diffuse), PackedStringArray(["tres", "material"]))
	var m: Material = load(mov) as Material if mov != "" else null
	if m == null:
		var sm := base.duplicate() as StandardMaterial3D
		if diffuse != "": sm.albedo_texture = nif.get_texture(diffuse)
		if normal != "":
			var nt := nif.get_texture(normal)
			if nt: sm.normal_enabled = true; sm.normal_texture = nt
		m = sm
	_rigid_mat_cache[key] = m
	return m


func _read_rigid(p: PackedByteArray, o: int) -> Array:
	var r := _str16(p, o); var name: String = r[0]; o = r[1]
	r = _str16(p, o); var diffuse: String = r[0]; o = r[1]
	var face_detail := _face_texture if name == "FaceGenFace" else ""
	r = _str16(p, o); var normal: String = r[0]; o = r[1]
	var aflags := p[o]; o += 1
	var alpha_test := (aflags & 1) != 0
	var tint := Color(p.decode_float(o), p.decode_float(o + 4), p.decode_float(o + 8), 1.0); o += 16
	var nv := p.decode_u16(o); o += 2
	var nidx := p.decode_u32(o); o += 4
	var raw := p.slice(o, o + nv * 12).to_float32_array(); o += nv * 12
	var verts := PackedVector3Array(); verts.resize(nv)
	for i in nv: verts[i] = FNVSpace.point(Vector3(raw[i * 3], raw[i * 3 + 1], raw[i * 3 + 2]))
	var has_n := p[o] == 1; o += 1
	var normals := PackedVector3Array()
	var raw_n := PackedFloat32Array()
	if has_n:
		raw = p.slice(o, o + nv * 12).to_float32_array(); o += nv * 12
		raw_n = raw
		normals.resize(nv)
		for i in nv: normals[i] = FNVSpace.dir(Vector3(raw[i * 3], raw[i * 3 + 1], raw[i * 3 + 2])).normalized()
	var uvr := p.slice(o, o + nv * 8).to_float32_array(); o += nv * 8
	var uvs := PackedVector2Array(); uvs.resize(nv)
	for i in nv: uvs[i] = Vector2(uvr[i * 2], uvr[i * 2 + 1])
	var decal := (aflags & 0x10) != 0 and not raw_n.is_empty()
	var idx := PackedInt32Array(); idx.resize(nidx)
	for i in nidx: idx[i] = p.decode_u16(o + i * 2)
	o += nidx * 2
	var colors := PackedColorArray()
	if p[o] == 1:
		o += 1
		colors.resize(nv)
		for i in nv: colors[i] = Color8(p[o + i * 4], p[o + i * 4 + 1], p[o + i * 4 + 2], p[o + i * 4 + 3])
		o += nv * 4
	else:
		o += 1
	var skin: Skin = null
	if p[o] == 1:
		o += 1
		var nb := p.decode_u16(o); o += 2
		skin = Skin.new()
		var best_w := PackedFloat32Array(); best_w.resize(nv * 4)
		var best_b := PackedInt32Array(); best_b.resize(nv * 4)
		for b in nb:
			var r2 := _str16(p, o); o = r2[1]
			var f := p.slice(o, o + 52).to_float32_array(); o += 52
			skin.add_named_bind(r2[0], FNVSpace.ni_to_godot(f.slice(0, 9), Vector3(f[9], f[10], f[11]), f[12]))
			var nw := p.decode_u16(o); o += 2
			for k in nw:
				var v := p.decode_u16(o); var w := p.decode_float(o + 2); o += 6
				var base := v * 4
				var slot := -1; var minw := w
				for s2 in 4:
					if best_w[base + s2] < minw: minw = best_w[base + s2]; slot = s2
				if slot >= 0: best_w[base + slot] = w; best_b[base + slot] = b
		for v in nv:
			var base := v * 4
			var sum := best_w[base] + best_w[base + 1] + best_w[base + 2] + best_w[base + 3]
			if sum > 0.0:
				for s2 in 4: best_w[base + s2] /= sum
			else: best_w[base] = 1.0
		skin.set_meta("bones", best_b); skin.set_meta("weights", best_w)
	else:
		o += 1
	for k in range(0, idx.size() - 2, 3):  # same winding flip as NifLoader
		var t := idx[k + 1]; idx[k + 1] = idx[k + 2]; idx[k + 2] = t
	if decal:
		# game decal layout (GDECAL): uv = normal.xy, fade = normal.z -> UV + vertex alpha
		colors.resize(nv)
		for i in nv:
			uvs[i] = Vector2(raw_n[i * 3], raw_n[i * 3 + 1])
			colors[i] = Color(1, 1, 1, clampf(raw_n[i * 3 + 2], 0.0, 1.0))
		has_n = false
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	if has_n: arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_INDEX] = idx
	if not colors.is_empty(): arrays[Mesh.ARRAY_COLOR] = colors
	if skin:
		arrays[Mesh.ARRAY_BONES] = skin.get_meta("bones")
		arrays[Mesh.ARRAY_WEIGHTS] = skin.get_meta("weights")
	if has_n and normal != "":
		var st := SurfaceTool.new()
		st.create_from_arrays(arrays)
		st.generate_tangents()
		arrays = st.commit_to_arrays()
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.surface_set_material(0, _rigid_material(diffuse, normal, alpha_test, tint, face_detail, aflags, not colors.is_empty()))
	var mi := MeshInstance3D.new()
	mi.name = name.validate_node_name()
	mi.mesh = mesh
	if skin:
		mi.skin = skin
		mi.set_meta("fnv_skinned", true)
	return [mi, o]


const HAIR_SHADER := preload("res://shaders/fnv_hair.gdshader")
const DECAL_SHADER := preload("res://shaders/fnv_geometry_decal.gdshader")
const EYE_SHADER := preload("res://shaders/fnv_eye.gdshader")
const FACE_SHADER := preload("res://shaders/fnv_face.gdshader")


func _rigid_material(diffuse: String, normal: String, alpha_test: bool, tint := Color.WHITE, face_detail := "", aflags := 0, has_colors := false) -> Material:
	var dl := diffuse.to_lower()
	var is_hair := dl.contains("hair") or dl.contains("eyebrow") or dl.contains("beard")
	if not is_hair: tint = Color.WHITE  # the game only applies hairTint in the hair shader
	var key := diffuse + "|" + normal + "|" + str(alpha_test) + "|" + str(tint) + "|" + face_detail + "|" + str(aflags) + "|" + str(has_colors) + ("|" + str(_skin_tone) if NifLoader.is_skin_texture(diffuse) else "")
	if _rigid_mat_cache.has(key): return _rigid_mat_cache[key]
	var m: Material = null
	var mov := nif.vfs.find_override_variant("materials\\" + NifLoader._tex_path(diffuse), PackedStringArray(["tres", "material"]))
	if mov != "": m = load(mov) as Material
	if m == null and face_detail != "" and nif.get_texture(face_detail):
		var fm := ShaderMaterial.new()
		fm.shader = FACE_SHADER
		fm.set_shader_parameter("tex_base", nif.get_texture(diffuse))
		fm.set_shader_parameter("tex_detail", nif.get_texture(face_detail))
		var fnrm := nif.get_texture(normal) if normal != "" else null
		fm.set_shader_parameter("has_normal", fnrm != null)
		if fnrm: fm.set_shader_parameter("tex_normal", fnrm)
		m = fm
	if m == null and is_hair:
		var hm := ShaderMaterial.new()
		hm.shader = HAIR_SHADER
		hm.set_shader_parameter("tex_diffuse", nif.get_texture(diffuse))
		var hn := nif.get_texture(normal) if normal != "" else null
		hm.set_shader_parameter("has_normal", hn != null)
		if hn: hm.set_shader_parameter("tex_normal", hn)
		hm.set_shader_parameter("hair_tint", Color(tint.r, tint.g, tint.b))
		m = hm
	if m == null and (dl.contains("eyes\\") or dl.contains("\\eye")) and not dl.contains("brow") and not dl.contains("lash"):
		var em := ShaderMaterial.new()   # wet cornea, limbal ring
		em.shader = EYE_SHADER
		em.set_shader_parameter("tex_diffuse", nif.get_texture(diffuse))
		m = em
	if m == null and (aflags & 0x10):
		var dm := ShaderMaterial.new()
		dm.shader = DECAL_SHADER
		dm.set_shader_parameter("decal_map", nif.get_texture(diffuse))
		dm.set_shader_parameter("uv_in_normal", false)   # remapped to UV/vertex alpha in _read_rigid
		m = dm
	if m == null and not is_hair and (aflags & 0xE):
		# screens (Securitron faces), glows and glass panes: NoLighting = self-lit,
		# additive panes (screen reflections) must not cover what's under them
		var em := StandardMaterial3D.new()
		em.albedo_texture = nif.get_texture(diffuse)
		if has_colors:
			em.vertex_color_use_as_albedo = true
			em.vertex_color_is_srgb = true
		if dl.contains("screenglare"):
			em.albedo_color = Color(0.22, 0.22, 0.22, 1.0)   # subtle CRT smudge (full additive white washed out Vault Boy)
		if aflags & 8: em.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		if aflags & 2:
			em.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			if aflags & 4: em.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
			em.cull_mode = BaseMaterial3D.CULL_DISABLED
		m = em
	if m == null and not is_hair and NifLoader.is_skin_texture(diffuse) and not (aflags & 0xE):
		m = _skin_mat(diffuse, normal)
	if m == null:
		var sm := StandardMaterial3D.new()
		sm.albedo_texture = nif.get_texture(diffuse)

		if normal != "":
			var nt := nif.get_texture(normal)
			if nt:
				sm.normal_enabled = true
				sm.normal_texture = nt
		# the hair shader brightens the grey detail texture by the tint (~2x in Gamebryo's overbright)
		sm.albedo_color = Color(minf(tint.r * 2.0, 1.0), minf(tint.g * 2.0, 1.0), minf(tint.b * 2.0, 1.0)) if is_hair else tint
		if alpha_test or is_hair:
			sm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
			sm.alpha_scissor_threshold = 0.5
			sm.cull_mode = BaseMaterial3D.CULL_DISABLED
		sm.roughness = 0.7
		m = sm
	_rigid_mat_cache[key] = m
	return m


## Parses one ACTOR_POSE entry at o and applies it. Returns next offset.
static func apply_pose(actor: Node3D, p: PackedByteArray, o: int) -> int:
	var skel: Skeleton3D = actor.get_node("Skeleton3D") if actor else null
	var rigid: Node3D = actor.get_node("Rigid") if actor else null
	var nb := p.decode_u16(o); o += 2
	# Poses arrive in world space. Skinning far from the world origin (outdoors: ~1 km) loses GPU
	# precision - fingers turned into spikes, seams opened at the neck. So the actor root sits at
	# the first bone and everything below it is posed relative to that (small numbers).
	var anchor := Vector3.ZERO
	if nb > 0:
		var f0 := p.slice(o, o + 52).to_float32_array()
		anchor = FNVSpace.ni_to_godot(f0.slice(0, 9), Vector3(f0[9], f0[10], f0[11]), f0[12]).origin
		if actor: actor.transform = Transform3D(Basis.IDENTITY, anchor)
	for i in nb:
		if skel and i < skel.get_bone_count():
			var f := p.slice(o, o + 52).to_float32_array()
			var xf := FNVSpace.ni_to_godot(f.slice(0, 9), Vector3(f[9], f[10], f[11]), f[12])
			xf.origin -= anchor
			skel.set_bone_pose(i, xf)
		o += 52
	# apply now: a deferred skin update lagged a frame behind the rigid parts and the camera
	# (bodies wobbled / opened gaps whenever the camera or the actor moved)
	if skel:
		skel.force_update_all_bone_transforms()
		# parts hung on bones (Pip-Boy wheels/buttons, weapons, hats) follow the skeleton's own
		# deferred update - a frame behind the skin: they shook against the arm. Move them now.
		for c in skel.get_children():
			if c is BoneAttachment3D: (c as BoneAttachment3D).on_skeleton_update()
	var nr := p.decode_u16(o); o += 2
	for i in nr:
		if rigid and i < rigid.get_child_count():
			var f := p.slice(o, o + 52).to_float32_array()
			var rx := FNVSpace.ni_to_godot(f.slice(0, 9), Vector3(f[9], f[10], f[11]), f[12])
			rx.origin -= anchor
			(rigid.get_child(i) as Node3D).transform = rx
		o += 52
	return o

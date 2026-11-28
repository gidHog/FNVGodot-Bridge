class_name NifLoader
extends RefCounted
## Minimal NetImmerse/Gamebryo NIF loader for Fallout 3 / New Vegas (20.2.0.7, BSVER 34).
## Converts to a Godot Node3D tree in Godot space (Y-up, meters). Unknown blocks are skipped
## using the per-block sizes stored in the header, so any mod mesh loads at least its geometry.
##
## Override hooks (checked through FNVFileSystem):
##   res://overrides/<meshes path>.tscn                 -> replaces the whole model with a Godot scene
##   res://overrides/materials/<diffuse path>.tres      -> replaces the material for that texture
##   res://overrides/<textures path>.{png,jpg,webp,dds} -> replaces a texture

const S := FNVSpace.UNITS_TO_METERS

var vfs: FNVFileSystem
var _tex_cache := {}       # normalized path -> Texture2D (or null)
var _mat_cache := {}       # key -> Material
var _model_cache := {}     # normalized path -> Node3D template (or null)
## Materials the game tints by the sky's sun color (BSShader flag External_Emittance 0x20000000,
## and Window_Environment_Mapping 0x200000 windows): [material, base_albedo, base_emission]
var texture_saver := Callable()   # set by the model cache: persists textures and returns the shared instance
var emittance_materials := []
var scroll_materials := []   # [StandardMaterial3D, Vector2 rate] (animated textures on unlit meshes)
var emittance := Color.WHITE

# --- per-file parse state ---
var _buf: PackedByteArray
var _pos := 0
var _strings := PackedStringArray()
var _types := PackedStringArray()
var _block_types := PackedInt32Array()
var _block_offsets := PackedInt64Array()
var _block_sizes := PackedInt64Array()
var _parsed := {}  # block index -> Dictionary
var _bsver := 0
var _keep_root := false
var _ctrl_interp := {}  # per file: controller block -> keyed interpolator (from NiControllerSequence)  # LOD tiles: the root carries the tile's world position


func _init(p_vfs: FNVFileSystem) -> void:
	vfs = p_vfs


## Returns a NEW instance (caller owns it) or null.
var _cur_model := ""   # model being built (wind: trees/plants sway)


func instantiate_model(model_path: String, keep_root := false) -> Node3D:
	var key := FNVFileSystem.normalize(model_path)
	_cur_model = key
	if not key.begins_with("meshes\\"):
		key = "meshes\\" + key
	if keep_root: key += "|root"
	if not _model_cache.has(key):
		_keep_root = keep_root
		_model_cache[key] = _build_template(key.trim_suffix("|root"))
		_keep_root = false
	var tmpl: Node3D = _model_cache[key]
	return tmpl.duplicate() as Node3D if tmpl else null


func _build_template(key: String) -> Node3D:
	var ov := vfs.find_override_variant(key, PackedStringArray(["tscn", "scn"]))
	if ov != "":
		var ps := load(ov) as PackedScene
		if ps:
			return ps.instantiate() as Node3D
	var bytes := vfs.read(key)
	if bytes.is_empty():
		return null
	var root: Node3D = null
	var ok := true
	root = _parse(bytes, key)
	if root == null:
		ok = false
	if not ok:
		push_warning("NIF: failed %s" % key)
	return root


# ------------------------------------------------------------------ low-level reads
func u8() -> int:
	var v := _buf[_pos]; _pos += 1; return v
func u16() -> int:
	var v := _buf.decode_u16(_pos); _pos += 2; return v
func u32() -> int:
	var v := _buf.decode_u32(_pos); _pos += 4; return v
func s32() -> int:
	var v := _buf.decode_s32(_pos); _pos += 4; return v
func f32() -> float:
	var v := _buf.decode_float(_pos); _pos += 4; return v
func vec3() -> Vector3:
	return Vector3(f32(), f32(), f32())
func sized_string() -> String:
	var n := u32(); var s := _buf.slice(_pos, _pos + n).get_string_from_ascii(); _pos += n; return s
func short_string() -> String:
	var n := u8(); var s := _buf.slice(_pos, _pos + n).get_string_from_ascii(); _pos += n; return s
func str_ref() -> String:
	var i := s32()
	return _strings[i] if i >= 0 and i < _strings.size() else ""
func ref_list() -> PackedInt32Array:
	var n := u32(); var a := PackedInt32Array(); a.resize(n)
	for i in n: a[i] = s32()
	return a


# ------------------------------------------------------------------ header
func _parse(bytes: PackedByteArray, name_hint: String) -> Node3D:
	_buf = bytes; _pos = 0; _parsed = {}; _ctrl_interp = {}
	var nl := _buf.find(0x0A)
	if nl < 0: return null
	var header := _buf.slice(0, nl).get_string_from_ascii()
	_pos = nl + 1
	var version := u32()
	if version != 0x14020007:
		push_warning("NIF %s: unsupported version %s (%s)" % [name_hint, String.num_int64(version, 16), header])
		return null
	u8()  # endian
	var user_version := u32()
	var num_blocks := u32()
	_bsver = 0
	if user_version >= 10:
		_bsver = u32()
		short_string()  # author
		short_string()  # process script
		short_string()  # export script
	var num_types := u16()
	_types = PackedStringArray()
	for i in num_types: _types.append(sized_string())
	_block_types.resize(num_blocks)
	for i in num_blocks: _block_types[i] = u16() & 0x7FFF
	_block_sizes.resize(num_blocks)
	for i in num_blocks: _block_sizes[i] = u32()
	var num_strings := u32()
	u32()  # max length
	_strings = PackedStringArray()
	for i in num_strings: _strings.append(sized_string())
	var num_groups := u32()
	for i in num_groups: u32()
	_block_offsets.resize(num_blocks)
	var off := _pos
	for i in num_blocks:
		_block_offsets[i] = off
		off += _block_sizes[i]
	# footer: roots
	_pos = off
	var roots := PackedInt32Array()
	if _pos + 4 <= _buf.size():
		roots = ref_list()
	if roots.is_empty() and num_blocks > 0:
		roots.append(0)
	var root := Node3D.new()
	root.name = name_hint.get_file().get_basename().validate_node_name()
	for r in roots:
		var n := _build_node(r)
		if n:
			# The game replaces a loaded model's root transform with the reference's placement
			# (verified in-game: room pieces whose root carries a 90 degree rotation). The live
			# world transform we receive already is the root's, so the file value must not stack.
			if not _keep_root: n.transform = Transform3D.IDENTITY
			root.add_child(n)
	_buf = PackedByteArray()
	return root


func _type_of(i: int) -> String:
	return _types[_block_types[i]] if i >= 0 and i < _block_types.size() else ""


# ------------------------------------------------------------------ block readers
func _read_object_net(d: Dictionary) -> void:
	d.name = str_ref()
	d.extra = ref_list()
	d.controller = s32()


func _read_av_object(d: Dictionary) -> void:
	_read_object_net(d)
	d.flags = u32() if _bsver > 26 else u16()
	var t := vec3()
	var m := PackedFloat32Array(); m.resize(9)
	for k in 9: m[k] = f32()
	var sc := f32()
	d.transform = FNVSpace.ni_to_godot(m, t, sc)
	d.properties = ref_list() if _bsver <= 34 else PackedInt32Array()
	d.collision = s32()


func _block(i: int) -> Dictionary:
	if i < 0 or i >= _block_types.size(): return {}
	if _parsed.has(i): return _parsed[i]
	var d := {"type": _type_of(i)}
	_parsed[i] = d
	_pos = _block_offsets[i]
	var t: String = d.type
	if t == "NiTriShape" or t == "NiTriStrips" or t == "BSSegmentedTriShape":
		_read_av_object(d)
		d.data = s32()
		d.skin = s32()
	elif t.ends_with("Node") or t == "NiBillboardNode" or t == "BSBlastNode" or t == "BSDamageStage" or t == "BSValueNode":
		_read_av_object(d)
		d.children = ref_list()
		d.effects = ref_list() if _bsver <= 34 else PackedInt32Array()
	elif t == "NiTriShapeData" or t == "NiTriStripsData":
		_read_geom_data(d, t == "NiTriStripsData")
	elif t == "BSShaderPPLightingProperty" or t == "Lighting30ShaderProperty":
		_read_object_net(d)
		u16(); d.shader_type = u32(); d.sf1 = u32(); d.sf2 = u32(); d.env_scale = f32(); u32()
		d.texture_set = s32()
		# refraction strength, fire period, parallax max passes, parallax scale; newer exports then
		# carry the shader's own emissive colour (Color4) - read only what the block really holds
		var rem := _block_offsets[i] + _block_sizes[i] - _pos
		d.pp_tail = rem
		if rem >= 16:
			d.refraction = f32(); u32(); d.parallax_passes = f32(); d.parallax_scale = f32()
		if rem >= 32:
			d.pp_emissive = Color(f32(), f32(), f32(), f32())
	elif t == "BSShaderNoLightingProperty":
		_read_object_net(d)
		u16(); d.shader_type = u32(); d.sf1 = u32(); d.sf2 = u32(); f32(); u32()
		d.file = sized_string()
		# falloff (start/stop angle as cosines, start/stop opacity) - drives the effect fade
		if _block_offsets[i] + _block_sizes[i] - _pos >= 16:
			d.falloff = Vector4(f32(), f32(), f32(), f32())
	elif t == "TallGrassShaderProperty":
		# BSShaderProperty (no clamp mode) + the grass texture file name
		_read_object_net(d)
		u16(); d.shader_type = u32(); d.sf1 = u32(); d.sf2 = u32(); f32()
		d.file = sized_string()
	elif t == "TileShaderProperty":
		_read_object_net(d)
		u16(); d.shader_type = u32(); d.sf1 = u32(); d.sf2 = u32(); f32(); u32()
		d.file = sized_string()
	elif t == "SkyShaderProperty":
		_read_object_net(d)
		u16(); d.shader_type = u32(); d.sf1 = u32(); d.sf2 = u32(); f32(); u32()
		d.file = sized_string(); d.sky_type = u32()
	elif t == "BSShaderTextureSet":
		var n := s32()
		var tex := PackedStringArray()
		for k in n: tex.append(sized_string())
		d.textures = tex
	elif t == "NiMaterialProperty":
		_read_object_net(d)
		# FO3/NV omit ambient+diffuse; decide from the block size rather than version tables.
		var remaining := _block_offsets[i] + _block_sizes[i] - _pos
		if remaining >= 60:
			vec3(); vec3()  # ambient, diffuse (unused by BS shaders)
		d.specular = vec3(); d.emissive = vec3(); d.glossiness = f32(); d.alpha = f32()
		d.emit_mult = f32() if _bsver > 21 else 1.0
	elif t == "NiSkinInstance" or t == "BSDismemberSkinInstance":
		d.skin_data = s32(); d.skin_partition = s32(); d.skeleton_root = s32()
		d.bones = ref_list()
	elif t == "NiSkinData":
		var rm := PackedFloat32Array(); rm.resize(9)
		for k in 9: rm[k] = f32()
		var rt := vec3(); var rs := f32()
		d.skin_transform = FNVSpace.ni_to_godot(rm, rt, rs)
		var nb := u32()
		var has_w := u8() != 0
		var binds := []
		var weights := []  # per bone: PackedFloat32Array [idx, w, idx, w, ...]
		for b in nb:
			var m := PackedFloat32Array(); m.resize(9)
			for k in 9: m[k] = f32()
			var tt := vec3(); var ss := f32()
			binds.append(FNVSpace.ni_to_godot(m, tt, ss))
			vec3(); f32()  # bounding sphere
			var nv := u16()
			var wl := PackedFloat32Array()
			if has_w:
				wl.resize(nv * 2)
				for k in nv:
					wl[k * 2] = u16(); wl[k * 2 + 1] = f32()
			weights.append(wl)
		d.binds = binds; d.weights = weights
	elif t == "NiAlphaProperty":
		_read_object_net(d)
		d.flags = u16(); d.threshold = u8()
	elif t == "NiStencilProperty":
		_read_object_net(d)
		d.flags = u16()
	elif t == "NiControllerSequence":
		# NiSequence: name, num controlled blocks, grow size, blocks {interp, controller, priority u8, 5 string refs}
		str_ref()
		var nb := u32(); u32()
		var mp := {}
		for k in nb:
			var interp := s32(); var ctrl := s32(); u8()
			for z in 5: s32()
			if ctrl >= 0 and interp >= 0: mp[ctrl] = interp
		d.ctrl_map = mp
	elif t == "NiTextureTransformController":
		d.next = s32(); u16(); d.frequency = f32(); f32(); d.start = f32(); d.stop = f32(); s32()
		d.interp = s32(); u8(); d.slot = u32(); d.op = u32()
	elif t == "NiFloatInterpolator":
		f32(); d.fdata = s32()
	elif t == "NiFloatData":
		var nk := u32(); var it := u32()
		var keys := PackedFloat32Array()
		for k in nk:
			keys.append(f32()); keys.append(f32())
			if it == 2: f32(); f32()
			elif it == 3: f32(); f32(); f32()
		d.keys = keys
	elif t == "NiTexturingProperty":
		# 20.2.0.7: NiObjectNET, u16 flags, u32 texture count, then TexDesc slots (base first)
		_read_object_net(d)
		u16()
		u32()
		if u8():  # has base texture
			d.base_source = s32()
	elif t == "NiSourceTexture":
		_read_object_net(d)
		if u8():  # use external file
			d.file = str_ref()
	return d


func _read_geom_data(d: Dictionary, strips: bool) -> void:
	s32()  # group id
	var nv := u16()
	u8(); u8()  # keep / compress flags
	var verts := PackedVector3Array()
	if u8():
		verts.resize(nv)
		for k in nv: verts[k] = FNVSpace.point(vec3())
	var bs_flags := u16()
	var normals := PackedVector3Array()
	if u8():
		normals.resize(nv)
		for k in nv: normals[k] = FNVSpace.dir(vec3())
		if bs_flags & 4096:
			_pos += nv * 24  # tangents + bitangents (regenerated with mikktspace instead)
	vec3(); f32()  # bounding sphere
	var colors := PackedColorArray()
	if u8():
		colors.resize(nv)
		for k in nv: colors[k] = Color(f32(), f32(), f32(), f32())
	var uvs := PackedVector2Array()
	var uv_sets := bs_flags & 1 if _bsver > 0 else bs_flags & 63
	for set_i in uv_sets:
		if set_i == 0:
			uvs.resize(nv)
			for k in nv: uvs[k] = Vector2(f32(), f32())
		else:
			_pos += nv * 8
	u16()  # consistency
	s32()  # additional data
	var ntri := u16()
	var idx := PackedInt32Array()
	if not strips:
		u32()  # num triangle points
		if u8():
			idx.resize(ntri * 3)
			for k in ntri * 3: idx[k] = u16()
	else:
		var nstrips := u16()
		var lens := PackedInt32Array(); lens.resize(nstrips)
		for k in nstrips: lens[k] = u16()
		if u8():
			for sidx in nstrips:
				var pts := PackedInt32Array(); pts.resize(lens[sidx])
				for k in lens[sidx]: pts[k] = u16()
				for k in range(2, pts.size()):
					var a := pts[k - 2]; var b := pts[k - 1]; var c := pts[k]
					if a == b or b == c or a == c: continue
					if k % 2 == 0: idx.append_array([a, b, c])
					else: idx.append_array([a, c, b])
	# Gamebryo/D3D front faces are clockwise in a left-handed view; after the axis swap we flip
	# winding so Godot (clockwise front faces, right-handed) sees the same side.
	for k in range(0, idx.size(), 3):
		var tmp := idx[k + 1]; idx[k + 1] = idx[k + 2]; idx[k + 2] = tmp
	d.verts = verts; d.normals = normals; d.colors = colors; d.uvs = uvs; d.indices = idx


# ------------------------------------------------------------------ scene building
func _build_node(i: int) -> Node3D:
	var d := _block(i)
	if d.is_empty(): return null
	var t: String = d.type
	if d.has("children"):
		if int(d.flags) & 1: return null  # hidden (editor markers etc.)
		var n := Node3D.new()
		n.name = (str(d.name) if str(d.name) != "" else t).validate_node_name()
		n.transform = d.transform
		for c in d.children:
			var cn := _build_node(c)
			if cn: n.add_child(cn)
		return n
	if d.has("data"):
		if int(d.flags) & 1: return null
		if str(d.name).begins_with("EditorMarker"): return null
		return _build_geometry(d)
	return null


func _build_geometry(d: Dictionary) -> MeshInstance3D:
	var gd := _block(d.data)
	if gd.is_empty() or not gd.has("verts") or gd.verts.is_empty() or gd.indices.is_empty():
		return null
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = gd.verts
	if not gd.normals.is_empty(): arrays[Mesh.ARRAY_NORMAL] = gd.normals
	if not gd.colors.is_empty(): arrays[Mesh.ARRAY_COLOR] = gd.colors
	if not gd.uvs.is_empty(): arrays[Mesh.ARRAY_TEX_UV] = gd.uvs
	arrays[Mesh.ARRAY_INDEX] = gd.indices
	var mat_info := _material_info(d.properties)
	# Untextured unlit planes are either invisible helpers, runtime-textured signs (built hidden,
	# revealed by REF_TEX), OR authored black interior backing boxes / drop-shadows (BldgCorner04_NV_5)!
	var vc_dark := false
	if not gd.colors.is_empty():
		var vmax := 0.0; var vmin := 1.0; var vsum := 0.0
		for c: Color in gd.colors:
			vmax = maxf(vmax, maxf(c.r, maxf(c.g, c.b)))
			vmin = minf(vmin, c.a)
			vsum += (c.r + c.g + c.b) / 3.0
		mat_info.vc_opaque = vmin > 0.99
		vc_dark = (vsum / float(gd.colors.size())) < 0.15 and vmax < 0.45
	var pending_tex: bool = mat_info.get("unshaded", false) and str(mat_info.get("diffuse", "")) == "" \
		and not vc_dark \
		and not (is_multiply_blend(int(mat_info.get("alpha_flags", 0))) and not gd.colors.is_empty())
	if vc_dark and mat_info.get("vc_opaque", false):
		# Opaque black interior core behind broken storefront glass (BldgCorner04_NV_5, report 20-49-20):
		# all vertices have alpha=1.0, so clear falloff & alpha_flags to build an opaque Z-writing black box!
		mat_info.erase("falloff")
		mat_info["alpha_flags"] = 0
	var skin: Skin = null
	if int(d.get("skin", -1)) >= 0:
		skin = _apply_skin(d.skin, arrays, gd.verts.size())
	if not gd.normals.is_empty() and not gd.uvs.is_empty() and mat_info.get("normal", "") != "":
		var st := SurfaceTool.new()
		st.create_from_arrays(arrays)
		st.generate_tangents()
		arrays = st.commit_to_arrays()
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.surface_set_material(0, _get_material(mat_info, not gd.colors.is_empty()))
	var mi := MeshInstance3D.new()
	mi.name = (str(d.name) if str(d.name) != "" else d.type).validate_node_name()
	mi.mesh = mesh
	mi.transform = d.transform
	mi.set_meta("fnv_diffuse", str(mat_info.get("diffuse", "")).to_lower())
	if pending_tex:
		mi.set_meta("fnv_pending_tex", true)
		mi.visible = false
	# lit geometry with no texture and no vertex colours: helpers the game never draws (cloth
	# drivers of flags - 'TTail', Securitron '*Root' boxes, collision proxies) - rendered white
	elif not mat_info.has("shader_class") and str(mat_info.get("diffuse", "")) == "" and not vc_dark:
		# (only legacy NiShadeProperty, no Bethesda shader: verified on the flag/Securitron helpers;
		#  untextured *shaded* geometry such as neon letters is drawn - it gets its look at runtime)
		mi.set_meta("fnv_helper", true)
		mi.visible = false
	if skin:
		mi.skin = skin
		mi.set_meta("fnv_skinned", true)
	var bm := mesh.surface_get_material(0) as BaseMaterial3D
	var mdl_l := _cur_model.to_lower()
	if (bm and bm.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA) or mdl_l.contains("sagopalm") or mdl_l.contains("vault22broadleaf"):
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return mi


## Fills ARRAY_BONES/ARRAY_WEIGHTS from NiSkinData and returns a Skin with binds by bone *name*,
## so it can be attached to any skeleton that names its bones like the game ("Bip01 Spine1").
## Vertex positions stay in skin space; world = BoneWorld * SkinToBone * v (Gamebryo convention).
func _apply_skin(skin_ref: int, arrays: Array, nv: int) -> Skin:
	var si := _block(skin_ref)
	if not si.has("bones"): return null
	var sd := _block(si.skin_data)
	if not sd.has("binds"): return null
	var names := PackedStringArray()
	for b in si.bones: names.append(str(_block(b).get("name", "")))
	var best_w := PackedFloat32Array(); best_w.resize(nv * 4)
	var best_b := PackedInt32Array(); best_b.resize(nv * 4)
	for bi in sd.weights.size():
		var wl: PackedFloat32Array = sd.weights[bi]
		for k in range(0, wl.size(), 2):
			var v := int(wl[k]); var w := wl[k + 1]
			if v >= nv or w <= 0.0: continue
			# insert into this vertex's top-4
			var base := v * 4
			var slot := -1
			var minw := w
			for s in 4:
				if best_w[base + s] < minw: minw = best_w[base + s]; slot = s
			if slot >= 0:
				best_w[base + slot] = w; best_b[base + slot] = bi
	for v in nv:
		var base := v * 4
		var sum := best_w[base] + best_w[base + 1] + best_w[base + 2] + best_w[base + 3]
		if sum > 0.0:
			for s in 4: best_w[base + s] /= sum
		else:
			best_w[base] = 1.0
	arrays[Mesh.ARRAY_BONES] = best_b
	arrays[Mesh.ARRAY_WEIGHTS] = best_w
	var skin := Skin.new()
	skin.set_meta("skin_transform", sd.get("skin_transform", Transform3D.IDENTITY))
	for bi in names.size():
		skin.add_named_bind(names[bi], sd.binds[bi] if bi < sd.binds.size() else Transform3D.IDENTITY)
	return skin


func _material_info(props: PackedInt32Array) -> Dictionary:
	var info := {}
	for p in props:
		var pd := _block(p)
		if String(pd.get("type", "")).ends_with("ShaderProperty"):
			info.shader_class = pd.type
			if not pd.type in SUPPORTED_SHADERS: info.unsupported = pd.type
		if _cur_model.contains("landscape\\trees\\") or _cur_model.contains("landscape\\plants\\"): info.wind = 0.3
		match pd.get("type", ""):
			"BSShaderPPLightingProperty", "Lighting30ShaderProperty":
				var ts := _block(pd.texture_set)
				var tex: PackedStringArray = ts.get("textures", PackedStringArray())
				if tex.size() > 0: info.diffuse = tex[0]
				if tex.size() > 1: info.normal = tex[1]
				# distant-terrain LOD: model-space normal maps ('.n.'), alpha = specular -> matte, no normal map
				if tex.size() > 0 and tex[0].to_lower().contains("landscape" + char(92) + "lod" + char(92)):
					info.glossiness = 0.0
					info.lod_terrain = true   # its normal map is model-space: the shader reads it as such
				# slot 2 is a glow map only for glow textures; skin (type 14) uses it for the
				# subsurface tint (_sk) and hair for the highlight layer (_hl).
				if tex.size() > 2:
					var g := tex[2].to_lower()
					if g.ends_with("_g.dds") or g.ends_with("_glow.dds"): info.glow = tex[2]
				if tex.size() > 3 and tex[3] != "": info.height = tex[3]
				if tex.size() > 5 and tex[5] != "": info.env_mask = tex[5]
				info.env_scale = float(pd.get("env_scale", 0.0)) if (int(pd.sf1) & 0x80) != 0 else 0.0  # SF1 Environment_Mapping
				var scroll := _uv_scroll(int(pd.get("controller", -1)))
				if scroll != Vector2.ZERO: info.uv_scroll = scroll; info.uv_anim = _last_uv_anim
				info.shader_type = pd.shader_type
				# Gamebryo sets SF2_Vertex_Colors at runtime whenever NiGeometryData carries vertex colours;
				# NIFs on disk often have sf2 without 0x20 (Strip signs, DinerBooth03, PoolWasteland01).
				info.sf1 = pd.sf1
			"NiTexturingProperty":
				var tscroll := _uv_scroll(int(pd.get("controller", -1)))
				if tscroll != Vector2.ZERO: info.uv_scroll = tscroll; info.uv_anim = _last_uv_anim
				# older-style meshes: base texture from the NiSourceTexture it references
				if info.get("diffuse", "") == "" and pd.has("base_source"):
					var src := _block(pd.base_source)
					if str(src.get("file", "")) != "": info.diffuse = src.file
			"TallGrassShaderProperty":
				info.diffuse = pd.file
				info.sf1 = pd.sf1
				info.grass = true
				info.wind = 1.0
			"TileShaderProperty", "SkyShaderProperty":
				info.diffuse = pd.file
				info.unshaded = true
				info.sf1 = pd.sf1
			"BSShaderNoLightingProperty":
				info.diffuse = pd.file
				info.sf1 = pd.sf1
				var nl_dl := String(pd.file).to_lower().replace("/", char(92))
				# Jacobstown Aspen canopies (NV_EuroAspen*.nif) use BSShaderNoLightingProperty + falloff on
				# alpha-tested leaf cards; route foliage through the lit cutout shader so leaves receive sun & shadows!
				if nl_dl.contains("trees" + char(92)) or nl_dl.contains("leaves") or nl_dl.contains("frond") or nl_dl.contains("foliage"):
					info.wind = 0.35
					info.double_sided = true
				else:
					info.unshaded = true
					info.no_lighting = true
					var fo: Vector4 = pd.get("falloff", Vector4(1, 0, 1, 1))
					if not is_equal_approx(fo.z, fo.w): info.falloff = fo   # only when it actually fades
			"NiMaterialProperty":
				info.alpha = pd.alpha
				info.emissive = pd.emissive
				info.emit_mult = pd.emit_mult
				info.glossiness = pd.glossiness
			"NiAlphaProperty":
				info.alpha_flags = pd.flags
				info.alpha_threshold = pd.threshold
			"NiStencilProperty":
				if ((int(pd.flags) >> 10) & 3) == 3: info.double_sided = true
	return info


const EFFECT_ADD := preload("res://shaders/fnv_effect_add.gdshader")
const EFFECT_BLEND := preload("res://shaders/fnv_effect_blend.gdshader")
const EFFECT_ADD_1S := preload("res://shaders/fnv_effect_add_1s.gdshader")
const EFFECT_BLEND_1S := preload("res://shaders/fnv_effect_blend_1s.gdshader")
const EFFECT_MUL_1S := preload("res://shaders/fnv_effect_mul_1s.gdshader")


## Game-accurate effect material (BSShaderNoLightingProperty): the NOLIGHT shaders' view-angle
## falloff, additive or alpha blending, vertex colors, UV scroll.
const EFFECT_MUL := preload("res://shaders/fnv_effect_mul.gdshader")


## NiAlphaProperty multiply blending (dst = dst x src): src ZERO + dst SRC_COLOR, or src DEST_COLOR + dst ZERO.
static func is_multiply_blend(af: int) -> bool:
	if not (af & 0x1): return false
	var src := (af >> 1) & 0xF
	var dst := (af >> 5) & 0xF
	return (src == 1 and dst == 2) or (src == 4 and dst == 1)


func _effect_material(info: Dictionary, has_colors: bool, additive: bool) -> Material:
	var sm := ShaderMaterial.new()
	sm.shader = EFFECT_ADD if additive else EFFECT_BLEND
	if is_multiply_blend(int(info.get("alpha_flags", 0))): sm.shader = EFFECT_MUL
	# Gamebryo culls back faces unless NiStencilProperty draws both: one-sided glow shells (the
	# Ultra-Luxe dome 'GlowsBackside', solid orange from inside) must vanish from behind
	if not info.get("double_sided", false):
		sm.shader = {EFFECT_ADD: EFFECT_ADD_1S, EFFECT_BLEND: EFFECT_BLEND_1S, EFFECT_MUL: EFFECT_MUL_1S}[sm.shader]
	if String(info.get("diffuse", "")).to_lower().contains("whitenoise"): sm.set_shader_parameter("noise_jitter_fps", 30.0)   # screen static
	if additive and _cur_model.contains("effects" + char(92) + "ambient"): sm.set_shader_parameter("day_fade", true)
	var d: String = info.get("diffuse", "")
	var t := get_texture(d) if d != "" else null
	sm.set_shader_parameter("has_tex", t != null)
	if t: sm.set_shader_parameter("tex_diffuse", t)
	if info.has("falloff"):
		sm.set_shader_parameter("use_falloff", true)
		sm.set_shader_parameter("falloff", info.falloff)
	sm.set_shader_parameter("use_vertex_color", has_colors and info.get("vertex_colors", true))
	sm.set_shader_parameter("tint", Color(1, 1, 1, float(info.get("alpha", 1.0))))
	if int(info.get("alpha_flags", 0)) & 0x200:
		sm.set_shader_parameter("alpha_scissor", float(info.get("alpha_threshold", 128)) / 255.0)
	if info.has("uv_scroll"): sm.set_shader_parameter("uv_scroll", info.uv_scroll)
	if info.has("uv_anim"): sm.set_shader_parameter("uv_anim", info.uv_anim)
	var em: Vector3 = info.get("emissive", Vector3.ONE)
	var edl := d.to_lower()
	var neon_tint := edl.contains("nv_neon")
	if neon_tint: sm.set_shader_parameter("stipple_dither", true)
	sm.set_shader_parameter("emit_mult", maxf(1.0, float(info.get("emit_mult", 1.0))) if (additive or neon_tint) else 1.0)
	sm.set_shader_parameter("material_color", effect_material_color(em, float(info.get("emit_mult", 1.0)), additive or neon_tint))
	# External_Emittance / Window_Environment_Mapping: tinted by the sky's sun colour like the lit
	# materials (window 'outside' cards and light shafts glowed at full white at night)
	var esf1 := int(info.get("sf1", 0))
	if esf1 & 0x20000000 or esf1 & 0x200000:
		sm.set_shader_parameter("use_emittance", true)
		sm.set_shader_parameter("emittance", emittance)
		emittance_materials.append([sm])
	# ambient light shafts/haze cards: soft where they pass through tables and floors
	if _cur_model.contains("effects" + char(92) + "ambient") or _cur_model.contains("lightray") or _cur_model.contains("lightbeam"):
		sm.set_shader_parameter("soft_fade_m", 0.6)
	return sm


## The game's NOLIGHT MaterialColor from NiMaterialProperty emissive - applied to ADDITIVE effects
## only (fire, beams, sparks). Black is the 'unset' default (terminal glare, water jets) -> white.
## Blended cards keep their texture colour: the Ultra-Luxe 'GlowsBackside' overlays (emissive
## (1, .88, .22) x3, copies of the building) turned it orange while the game shows them dark.
static func effect_material_color(em: Vector3, mult: float, additive: bool) -> Color:
	if not additive or em.length() < 0.01: return Color.WHITE
	return Color(maxf(em.x, 0.0), maxf(em.y, 0.0), maxf(em.z, 0.0))


const WATER_SHADER := preload("res://shaders/fnv_water.gdshader")
static var _placeable_water: ShaderMaterial


func placeable_water_material() -> ShaderMaterial:
	if _placeable_water == null:
		_placeable_water = ShaderMaterial.new()
		_placeable_water.shader = WATER_SHADER
		var t := get_texture("textures/water/waterwaves.dds")
		if t == null: t = get_texture("textures/water/wasteland_water_01_n.dds")
		if t:
			_placeable_water.set_shader_parameter("noise_tex", t)
			_placeable_water.set_shader_parameter("has_noise", true)
		_placeable_water.set_shader_parameter("depth_fade", 1.5)   # shallow basins: their floor shows
	return _placeable_water


const SUPPORTED_SHADERS := ["BSShaderPPLightingProperty", "Lighting30ShaderProperty", "BSShaderNoLightingProperty",
	"TallGrassShaderProperty", "TileShaderProperty", "SkyShaderProperty", "BSShaderLightingProperty",
	"WaterShaderProperty", "HairShaderProperty", "GeometryDecalShaderProperty"]


func _get_material(info: Dictionary, has_colors: bool) -> Material:
	if info.has("unsupported") and ShaderEditorWindow.custom_shader(String(info.unsupported)) == null:
		var pm := StandardMaterial3D.new()   # pink: Godot can't render this shader class yet
		pm.albedo_texture = missing_texture()
		pm.emission_enabled = true; pm.emission = Color(0.6, 0.0, 0.5)
		pm.set_meta("shader_class", String(info.unsupported))
		return pm
	var key := str(info) + str(has_colors)
	if _mat_cache.has(key): return _mat_cache[key]
	var diffuse: String = info.get("diffuse", "")
	var m: Material = null
	# placeable water (fountains, pools: WaterShaderProperty, no texture) drew as a flat white lit
	# surface - give it the same water as the cell water planes
	if String(info.get("shader_class", "")) == "WaterShaderProperty":
		m = placeable_water_material()
		_mat_cache[key] = m
		return m
	if diffuse != "":
		var mov := vfs.find_override_variant("materials\\" + _tex_path(diffuse), PackedStringArray(["tres", "material"]))
		if mov != "": m = load(mov) as Material
	var af0 := int(info.get("alpha_flags", 0))
	var additive := (af0 & 0x1) != 0 and (af0 & 0x200) == 0 and ((af0 >> 5) & 0xF) == 0
	if m == null and not info.get("unshaded", false) and not additive:
		m = _lit_material(info, has_colors)
	if m == null and info.get("no_lighting", false) and (info.has("falloff") or (af0 & 0x1) != 0):
		m = _effect_material(info, has_colors, additive)
	if m == null:
		var sm := StandardMaterial3D.new()
		if diffuse != "": sm.albedo_texture = get_texture(diffuse)
		if info.get("normal", "") != "":
			var nt := get_texture(info.normal)
			if nt:
				sm.normal_enabled = true
				sm.normal_texture = nt
		if info.get("glow", "") != "":
			var gt := get_texture(info.glow)
			if gt:
				sm.emission_enabled = true
				sm.emission_texture = gt
				sm.emission = Color.WHITE
		if info.has("emissive") and Vector3(info.emissive).length() > 0.01 and not sm.emission_enabled:
			sm.emission_enabled = true
			var e: Vector3 = info.emissive
			sm.emission = Color(e.x, e.y, e.z)
			sm.emission_energy_multiplier = float(info.get("emit_mult", 1.0))
		var af := int(info.get("alpha_flags", 0))
		if af & 0x200:
			sm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
			sm.alpha_scissor_threshold = float(info.get("alpha_threshold", 128)) / 255.0
		elif af & 0x1:
			# NiAlphaProperty: bits 1-4 src blend, 5-8 dst blend (0 = ONE). dst ONE -> additive (light beams, glows).
			if ((af >> 5) & 0xF) == 0:
				sm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
				sm.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
				sm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
				sm.no_depth_test = false
				sm.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
				# The game fades these by view angle (NoLighting falloff); approximate with a dimmer add.
				sm.albedo_color = Color(0.45, 0.45, 0.45, 1.0)
			else:
				sm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_DEPTH_PRE_PASS
		if info.has("alpha") and float(info.alpha) < 0.999:
			sm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			sm.albedo_color.a = float(info.alpha)
		if info.get("double_sided", false): sm.cull_mode = BaseMaterial3D.CULL_DISABLED
		var em_v: Vector3 = info.get("emissive", Vector3.ZERO)
		if info.get("unshaded", false) and em_v.length() > 0.1 and sm.blend_mode != BaseMaterial3D.BLEND_MODE_ADD:
			# light bulbs, neon tubes: unlit in FNV but bright enough to bloom -> HDR emission
			sm.emission_enabled = true
			sm.emission_texture = sm.albedo_texture
			sm.emission = Color(em_v.x, em_v.y, em_v.z)
			sm.emission_energy_multiplier = 3.0 * float(info.get("emit_mult", 1.0))
			sm.albedo_color = Color(0, 0, 0, sm.albedo_color.a)
		elif info.get("unshaded", false): sm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		if has_colors and info.get("vertex_colors", true): sm.vertex_color_use_as_albedo = true
		if info.has("uv_scroll"):
			scroll_materials.append([sm, info.uv_scroll])  # animated by the bridge
			sm.set_meta("uv_scroll", info.uv_scroll)
		var sf1 := int(info.get("sf1", 0))
		if sf1 & 0x20000000 or sf1 & 0x200000:
			emittance_materials.append([sm, sm.albedo_color, sm.emission])
			sm.set_meta("emittance_base", [sm.albedo_color, sm.emission])
			_apply_emittance(emittance_materials.back())
		sm.roughness = clampf(1.0 - float(info.get("glossiness", 10.0)) / 100.0, 0.3, 1.0)
		m = sm
	if m:
		m.set_meta("shader_class", String(info.get("shader_class", "")))
		var dpath := String(info.get("diffuse", ""))
		m.set_meta("fnv_diffuse", _tex_path(dpath) if dpath != "" else "")   # identity for F8 material replacement   # for custom shader replacement (F8)
		if m is ShaderMaterial: apply_material_upgrade(m)
	_mat_cache[key] = m
	return m


## Animated textures (jukebox, screens, water troughs): NiTextureTransformController translate
## keys on the base map -> constant UV scroll rate (units/second) for the shader.
var _last_uv_anim := Vector4.ZERO   # keyed timing of the last _uv_scroll (dx, dy, key time, loop)


func _uv_scroll(ctrl: int) -> Vector2:
	_last_uv_anim = Vector4.ZERO
	var v := Vector2.ZERO
	var guard := 0
	while ctrl >= 0 and guard < 8:
		guard += 1
		var c := _block(ctrl)
		if c.get("type", "") != "NiTextureTransformController": break
		var fi := _block(int(c.get("interp", -1)))
		if not fi.has("fdata"):
			# blend interpolator: the keyed interpolator comes from a controller sequence
			if _ctrl_interp.is_empty():
				for bi in _block_types.size():
					if _type_of(bi) == "NiControllerSequence": _ctrl_interp.merge(_block(bi).get("ctrl_map", {}))
			fi = _block(int(_ctrl_interp.get(ctrl, -1)))
		var fd := _block(int(fi.get("fdata", -1)))
		var keys: PackedFloat32Array = fd.get("keys", PackedFloat32Array())
		if keys.size() >= 4 and int(c.slot) == 0 and int(c.op) <= 1:
			var dt := keys[keys.size() - 2] - keys[0]
			if dt > 0.0:
				# the loop runs over the controller's start..stop, which can be longer than the keys
				# (the offset then holds): average over the whole loop, keep the timing for shaders
				var freq := maxf(float(c.get("frequency", 1.0)), 1e-4)
				var cycle := maxf(float(c.get("stop", 0.0)) - float(c.get("start", 0.0)), dt)
				var delta := keys[keys.size() - 1] - keys[1]
				var rate := delta / cycle * freq
				if int(c.op) == 0: v.x = rate; _last_uv_anim.x = delta
				else: v.y = rate; _last_uv_anim.y = delta
				_last_uv_anim.z = dt / freq; _last_uv_anim.w = cycle / freq
		ctrl = int(c.get("next", -1))
	return v


const LIT_OPAQUE := preload("res://shaders/fnv_lit_opaque.gdshader")
const LIT_CUTOUT := preload("res://shaders/fnv_lit_cutout.gdshader")
const LIT_BLEND := preload("res://shaders/fnv_lit_blend.gdshader")
const LIT_ADD := preload("res://shaders/fnv_lit_add.gdshader")
const LIT_MUL := preload("res://shaders/fnv_lit_mul.gdshader")
const LIT_GLASS := preload("res://shaders/fnv_glass.gdshader")
const LIT_OPAQUE_2S := preload("res://shaders/fnv_lit_opaque_2s.gdshader")
const LIT_CUTOUT_2S := preload("res://shaders/fnv_lit_cutout_2s.gdshader")
const LIT_BLEND_2S := preload("res://shaders/fnv_lit_blend_2s.gdshader")


## Many FNV meshes (buildings) carry an alpha-blend flag although nothing on them is transparent;
## Godot never casts shadows from transparent materials. Transparent only if something can be:
## material alpha < 1, a texture with alpha, or vertex colors with alpha (glass, decals).
func _can_be_transparent(info: Dictionary, has_colors: bool, alpha: float) -> bool:
	if alpha < 0.999: return true
	if has_colors and not info.get("vc_opaque", false): return true
	var d: String = info.get("diffuse", "")
	var t := get_texture(d) if d != "" else null
	if t == null: return true
	return not bool(t.get_meta("fnv_no_alpha", false))


## Skin (bodies, hands, heads): the modern skin shader (shaders/fnv_skin.gdshader).
const SKIN_SHADER := preload("res://shaders/fnv_skin.gdshader")
const _NOT_SKIN := ["hair", "eye", "brow", "beard", "teeth", "mouth", "tongue", "lash", "meat", "gore", "blood"]


static func is_skin_texture(path: String) -> bool:
	var p := path.to_lower().replace("/", char(92))
	if not p.contains("characters" + char(92)): return false
	for k in _NOT_SKIN:
		if p.contains(k): return false
	return true


func _skin_material(info: Dictionary) -> ShaderMaterial:
	var sm := ShaderMaterial.new()
	sm.shader = SKIN_SHADER
	var d: String = info.get("diffuse", "")
	var t := get_texture(d) if d != "" else null
	if t: sm.set_shader_parameter("tex_diffuse", t)
	var n: String = info.get("normal", "")
	var nt := get_texture(n) if n != "" else null
	if nt:
		sm.set_shader_parameter("tex_normal", nt)
		sm.set_shader_parameter("has_normal", true)
	sm.set_meta("fnv_diffuse", d.to_lower())
	sm.set_meta("shader_class", String(info.get("shader_class", "")))
	return sm


## Glass (windows, panes, bottles): shaders/fnv_glass.gdshader.
func _glass_material(info: Dictionary, has_colors: bool = false) -> ShaderMaterial:
	var sm := ShaderMaterial.new()
	sm.shader = LIT_GLASS
	var d: String = info.get("diffuse", "")
	var t := get_texture(d) if d != "" else null
	if t: sm.set_shader_parameter("tex_diffuse", t)
	var n: String = info.get("normal", "")
	var nt := get_texture(n) if n != "" else null
	if nt:
		sm.set_shader_parameter("tex_normal", nt)
		sm.set_shader_parameter("has_normal", true)
	sm.set_shader_parameter("use_vertex_color", has_colors and info.get("vertex_colors", true))
	sm.set_shader_parameter("alpha_mult", float(info.get("alpha", 1.0)))
	var sf1 := int(info.get("sf1", 0))
	var stype := int(info.get("shader_type", 0))
	if stype == 8 or ((sf1 & 0x20000000) != 0 and d.to_lower().contains("window")):
		sm.set_shader_parameter("window_light", true)
		sm.set_shader_parameter("clarity", 0.0)
	if sf1 & 0x20000000:
		sm.set_shader_parameter("use_emittance", true)
		sm.set_shader_parameter("emittance", emittance)
		emittance_materials.append([sm])
	return sm


## Lit surfaces use the modern FNV material (shaders/fnv_lit.gdshaderinc).
func _lit_material(info: Dictionary, has_colors: bool) -> ShaderMaterial:
	var af := int(info.get("alpha_flags", 0))
	var alpha := float(info.get("alpha", 1.0))
	var sm := ShaderMaterial.new()
	# NiAlphaProperty blend factors: bits 1-4 src, 5-8 dst (0 ONE, 1 ZERO, 2 SRC_COLOR, 4 DEST_COLOR)
	var dpath := String(info.get("diffuse", "")).to_lower()
	var blended := (af & 0x1) != 0 and (af & 0x200) == 0
	# Route only actual glass/window panes to _glass_material (WaterPlaneMuckPool on dry-lake puddles
	# has env_scale=0.6 + blend + olive vertex colour; glass shader dropped its vertex tint -> neon cyan).
	if blended and (dpath.contains("glass") or dpath.contains("window") or int(info.get("shader_type", 0)) == 8) and not dpath.contains("water"):
		return _glass_material(info, has_colors)
	if is_skin_texture(dpath) and not (af & 0x1):
		return _skin_material(info)
	var bsrc := (af >> 1) & 0xF
	var bdst := (af >> 5) & 0xF
	if (af & 0x1) and not (af & 0x200) and bdst == 0:
		sm.shader = LIT_ADD
	elif (af & 0x1) and not (af & 0x200) and ((bsrc == 4 and bdst == 1) or (bsrc == 1 and bdst == 2)):
		sm.shader = LIT_MUL
	elif (af & 0x200) and (af & 0x1):
		# blend + test: the game discards below the threshold and blends the rest
		sm.shader = LIT_BLEND
		sm.set_shader_parameter("alpha_cutoff", float(info.get("alpha_threshold", 0)) / 255.0)
	elif af & 0x200:
		sm.shader = LIT_CUTOUT
		sm.set_shader_parameter("alpha_cutoff", float(info.get("alpha_threshold", 128)) / 255.0)
	elif (af & 0x1 or alpha < 0.999) and _can_be_transparent(info, has_colors, alpha):
		sm.shader = LIT_BLEND
		sm.set_shader_parameter("alpha_cutoff", 0.0)
	else:
		sm.shader = LIT_OPAQUE
	if info.get("double_sided", false):   # NiStencil 'both': draw back faces (leaves, cactus pads, cloth)
		if sm.shader == LIT_OPAQUE: sm.shader = LIT_OPAQUE_2S
		elif sm.shader == LIT_CUTOUT: sm.shader = LIT_CUTOUT_2S
		elif sm.shader == LIT_BLEND: sm.shader = LIT_BLEND_2S
	sm.set_shader_parameter("alpha_mult", alpha)
	var d: String = info.get("diffuse", "")
	if d != "":
		var t := get_texture(d)
		if t: sm.set_shader_parameter("tex_diffuse", t)
	for pair in [["normal", "tex_normal", "has_normal"], ["glow", "tex_glow", "has_glow"],
			["height", "tex_height", "has_height"], ["env_mask", "tex_env_mask", "has_env_mask"]]:
		var path: String = info.get(pair[0], "")
		if path == "": continue
		var tt := get_texture(path)
		if tt:
			sm.set_shader_parameter(pair[1], tt)
			sm.set_shader_parameter(pair[2], true)
	sm.set_shader_parameter("use_vertex_color", has_colors and info.get("vertex_colors", true))
	sm.set_shader_parameter("glossiness", float(info.get("glossiness", 30.0)))
	sm.set_shader_parameter("wind_amount", float(info.get("wind", 0.0)))
	sm.set_shader_parameter("model_space_normal", bool(info.get("lod_terrain", false)))
	if info.has("uv_scroll"): sm.set_shader_parameter("uv_scroll", info.uv_scroll)
	if info.has("uv_anim"): sm.set_shader_parameter("uv_anim", info.uv_anim)
	sm.set_shader_parameter("env_strength", float(info.get("env_scale", 0.0)))
	if info.has("emissive"):
		var e: Vector3 = info.emissive
		sm.set_shader_parameter("emissive_color", Color(e.x, e.y, e.z))
		sm.set_shader_parameter("emissive_mult", float(info.get("emit_mult", 1.0)))
	var sf1 := int(info.get("sf1", 0))
	sm.set_shader_parameter("has_specular", (sf1 & 0x1) != 0)
	sm.set_shader_parameter("double_sided", info.get("double_sided", false))
	# clothing/armor fabric: soft sheen at grazing angles (not on reflective/metal surfaces)
	var dpl := String(info.get("diffuse", "")).to_lower()
	if (dpl.contains("armor"+char(92)) or dpl.contains("clothes") or dpl.contains("outfit")) and float(info.get("env_scale", 0.0)) <= 0.0:
		sm.set_shader_parameter("cloth_sheen", 0.35)
	if sf1 & 0x0C000000:  # Decal_Single_Pass / Dynamic_Decal_Single_Pass
		sm.set_shader_parameter("decal_offset", 0.006)
		if sm.shader in [LIT_BLEND, LIT_BLEND_2S, LIT_MUL]:
			sm.render_priority = -10
	elif int(info.get("alpha_flags", 0)) & 0x201:
		# posters, picture-frame contents, stains: flat alpha meshes lying on walls
		sm.set_shader_parameter("decal_offset", 0.003)
		if sm.shader in [LIT_BLEND, LIT_BLEND_2S, LIT_MUL]:
			sm.render_priority = -10
	var stype := int(info.get("shader_type", 0))
	if stype == 8 or ((sf1 & 0x20000000) != 0 and dpl.contains("window")):
		sm.set_shader_parameter("window_light", true)
		if sm.shader in [LIT_BLEND, LIT_BLEND_2S, LIT_ADD]:
			sm.render_priority = -15
	if sf1 & 0x20000000:
		sm.set_shader_parameter("use_emittance", true)
		sm.set_shader_parameter("emittance", emittance)
		emittance_materials.append([sm])
	return sm


func set_emittance(c: Color) -> void:
	if c.is_equal_approx(emittance): return
	emittance = c
	for e in emittance_materials: _apply_emittance(e)


func _apply_emittance(e: Array) -> void:
	if e[0] is ShaderMaterial:
		(e[0] as ShaderMaterial).set_shader_parameter("emittance", emittance)
		return
	var sm: StandardMaterial3D = e[0]
	var a: Color = e[1]
	sm.albedo_color = Color(a.r * emittance.r, a.g * emittance.g, a.b * emittance.b, a.a)
	var em: Color = e[2]
	sm.emission = Color(em.r * emittance.r, em.g * emittance.g, em.b * emittance.b)


static func _tex_path(p: String) -> String:
	var n := FNVFileSystem.normalize(p)
	if n.begins_with("data" + char(92)): n = n.substr(5)   # LOD tiles: "Data\Textures\..." 
	if not n.begins_with("textures\\"): n = "textures\\" + n
	return n


## Bright pink checker for anything that can't be rendered (missing/unreadable texture,
## unsupported shader class): easy to spot and report (F6).
static var _missing_tex: Texture2D
static func missing_texture() -> Texture2D:
	if _missing_tex == null:
		var img := Image.create(64, 64, true, Image.FORMAT_RGBA8)
		for y in 64:
			for x in 64:
				img.set_pixel(x, y, Color(1.0, 0.0, 0.85) if ((x >> 3) + (y >> 3)) % 2 == 0 else Color(0.55, 0.0, 0.45))
		img.generate_mipmaps()
		_missing_tex = ImageTexture.create_from_image(img)
		_missing_tex.set_meta("fnv_missing", true)
	return _missing_tex


const UPGRADED_DIR := "user://fnv_cache/upgraded"
## Face textures are assembled at runtime (FaceGen: head, eyes, hair, face mods); AI-upscaled
## replacements don't match the rest and left eyes blank and faces dark. Material-upgrade outputs
## for them are ignored (manually made overrides still apply).
const FACE_PARTS := ["characters/eyes/", "/head", "/hair/", "/facemods/", "eyebrow", "eyelash", "beard", "mouth", "teeth", "tongue"]
static var _upgrade_files := {}
static var _upgrade_loaded := false


static func _skip_upgrade(key: String, ov: String) -> bool:
	var k := key.to_lower().replace(char(92), "/")
	var face := false
	for f in FACE_PARTS:
		if k.contains(f): face = true; break
	if not face: return false
	if not _upgrade_loaded:
		_upgrade_loaded = true
		var mf := ProjectSettings.globalize_path("res://overrides/textures/_material_upgrade.json")
		if FileAccess.file_exists(mf):
			var j = JSON.parse_string(FileAccess.get_file_as_string(mf))
			if j is Dictionary:
				for f in j.get("files", []): _upgrade_files[String(f).to_lower().replace(char(92), "/")] = true
	var rel := ov.trim_prefix("res://overrides/textures/").to_lower().replace(char(92), "/")
	return _upgrade_files.has(rel)


static func upgraded_file(key: String) -> String:
	return UPGRADED_DIR + "/" + key.sha1_text() + ".res"


## GPU-ready version of an override image (upgraded textures are PNGs up to 2048 px): mipmapped and
## compressed once, then loaded as is. Decoding + compressing a PNG at load time took 100-300 ms on
## the main thread per texture - the stutter when entering a zone.
static func upgraded_texture(key: String, png: String) -> Texture2D:
	var fp := upgraded_file(key)
	var src := ProjectSettings.globalize_path(png)
	if FileAccess.file_exists(fp) and FileAccess.get_modified_time(fp) >= FileAccess.get_modified_time(src):
		var t := ResourceLoader.load(fp) as Texture2D
		if t: return t
	var img := Image.load_from_file(src)
	if img == null: return null
	encode_for_gpu(img, key)
	var tex := ImageTexture.create_from_image(img)
	DirAccess.make_dir_recursive_absolute(UPGRADED_DIR)
	ResourceSaver.save(tex, fp, ResourceSaver.FLAG_COMPRESS)
	return tex


## Mipmaps + block compression chosen by content, all lossless relative to the current look:
## opaque colour -> BC1 (same colour blocks as BC3, half the memory), alpha / normal maps (their
## alpha is the specular mask) -> BC3, single-channel maps (roughness, height) -> BC4.
static func encode_for_gpu(img: Image, key: String) -> void:
	if img.is_compressed(): return
	var base := key.get_basename()
	var single := base.ends_with("_r") or base.ends_with("_p") or base.ends_with("_metal")
	if single:
		img.convert(Image.FORMAT_R8)
	elif not base.ends_with("_n") and img.detect_alpha() == Image.ALPHA_NONE:
		img.convert(Image.FORMAT_RGB8)
	if not img.has_mipmaps(): img.generate_mipmaps()
	if img.get_width() < 4 or img.get_height() < 4 or img.get_width() % 4 != 0 or img.get_height() % 4 != 0: return
	img.compress(Image.COMPRESS_S3TC, Image.COMPRESS_SOURCE_GENERIC)   # picks BC1 (RGB), BC3 (RGBA), BC4 (R8) by channels


## Material upgrade (tools/material_upgrade.py): generated maps next to a texture's override,
## <name>_p (height), <name>_r (roughness), and <name>_metal (metalness), are attached to lit
## materials that use <name> as diffuse. Works on cached models too (called when instantiated).
var _upgrade_maps := {}   # diffuse key -> [height path or "", roughness path or "", metal path or ""]
const _UPGRADE_EXT := ["png", "dds", "jpg", "webp"]


static func _is_rock_tex(p: String) -> bool:
	var s := p.to_lower()
	return s.contains("rock") or s.contains("cliff") or s.contains("boulder") or s.contains("canyon") or s.contains("rubble") or s.contains("quarry")


static func _is_matte_wood_tex(p: String) -> bool:
	var s := p.to_lower()
	return s.contains("wood") or s.contains("plank") or s.contains("bark") or s.contains("lumber") or s.contains("log")


func apply_material_upgrade(sm: ShaderMaterial) -> void:
	if sm == null or sm.shader == null or not sm.shader.resource_path.contains("fnv_lit"): return
	var d := String(sm.get_meta("fnv_diffuse", ""))
	if d == "": return
	var key := _tex_path(d)
	var is_rock := _is_rock_tex(key)
	if is_rock: sm.set_shader_parameter("rock_relief", true)
	if _is_matte_wood_tex(key): sm.set_shader_parameter("matte_surface", true)
	var maps: Array = _upgrade_maps.get(key, [])
	if maps.is_empty():
		var stem := key.get_basename()
		maps = ["", "", ""]
		for i in 3:
			var cand: String = stem + ["_p", "_r", "_metal"][i] + ".dds"
			if vfs.find_override_variant(cand, PackedStringArray(_UPGRADE_EXT)) != "": maps[i] = cand
		_upgrade_maps[key] = maps
	# Height maps (_p) are used offline by PnRemesher for real 3D Curved PN-Triangle + Height
	# Displacement Remeshing rather than pixel-shader UV parallax (which blurred mip derivatives up close).
	for kind in [1, 2]:   # 1 = roughness (_r), 2 = metallic (_metal)
		if maps.size() <= kind or maps[kind] == "": continue
		var u_tex := "tex_roughness" if kind == 1 else "tex_metallic"
		var u_flag := "has_roughness" if kind == 1 else "has_metallic"
		if async_upgrades:
			var fp := upgraded_file(_tex_path(maps[kind]))
			if FileAccess.file_exists(fp):
				if ResourceLoader.load_threaded_get_status(fp) == ResourceLoader.THREAD_LOAD_INVALID_RESOURCE:
					ResourceLoader.load_threaded_request(fp, "Texture2D", true)
				_upgrade_pending.append([weakref(sm), fp, kind])
				continue
		var mt := get_texture(maps[kind])
		if mt: sm.set_shader_parameter(u_tex, mt); sm.set_shader_parameter(u_flag, true)


var async_upgrades := false      # set on the main-thread loader: never decode upgrade maps in a frame
var _upgrade_pending: Array = []  # [WeakRef(material), file, kind (0=height, 1=roughness, 2=metallic)]


## Attaches background-loaded upgrade maps (call every frame).
func poll_upgrades() -> void:
	if _upgrade_pending.is_empty(): return
	var keep := []
	for e in _upgrade_pending:
		var st := ResourceLoader.load_threaded_get_status(e[1])
		if st == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
			keep.append(e); continue
		var sm := (e[0] as WeakRef).get_ref() as ShaderMaterial
		if st == ResourceLoader.THREAD_LOAD_LOADED and sm:
			var t := ResourceLoader.load_threaded_get(e[1]) as Texture2D
			if t:
				var kind := int(e[2]) if e.size() > 2 else 1
				match kind:
					0: sm.set_shader_parameter("tex_height", t); sm.set_shader_parameter("has_height", true)
					2: sm.set_shader_parameter("tex_metallic", t); sm.set_shader_parameter("has_metallic", true)
					_: sm.set_shader_parameter("tex_roughness", t); sm.set_shader_parameter("has_roughness", true)
	_upgrade_pending = keep


func get_texture(p: String) -> Texture2D:
	var key := _tex_path(p)
	if _tex_cache.has(key):
		var c = _tex_cache[key]
		if c == null: return null                      # known missing
		var live = (c as WeakRef).get_ref()
		if live: return live
	var tex: Texture2D = null
	var ov := vfs.find_override_variant(key, PackedStringArray(["png", "jpg", "jpeg", "webp", "tga", "dds", "tres"]))
	if ov != "" and _skip_upgrade(key, ov): ov = ""
	if ov != "":
		if ResourceLoader.exists(ov):
			tex = load(ov) as Texture2D
		else:
			tex = upgraded_texture(key, ov)
	if tex == null:
		var bytes := vfs.read(key)
		if not bytes.is_empty():
			var img := Image.new()
			if img.load_dds_from_buffer(bytes) == OK:
				# DXT1 can carry 1-bit (punch-through) alpha, which Godot's BC1 upload drops
				# (black boxes around leaves/fences). Re-encode those as DXT5.
				var no_alpha := false
				if img.get_format() == Image.FORMAT_DXT1:
					var probe := img.duplicate() as Image
					probe.decompress()
					no_alpha = probe.detect_alpha() == Image.ALPHA_NONE
					if not no_alpha:
						probe.clear_mipmaps()
						probe.generate_mipmaps()
						probe.compress(Image.COMPRESS_S3TC, Image.COMPRESS_SOURCE_GENERIC)
						img = probe
				tex = ImageTexture.create_from_image(img)
				tex.set_meta("fnv_no_alpha", no_alpha)
	if tex: tex.set_meta("fnv_key", key)   # identity for F8 texture replacement
	if tex and texture_saver.is_valid(): tex = texture_saver.call(key, tex)
	if tex == null and not key.is_empty():
		push_warning("[tex] missing or unreadable: " + key)  # shows which models end up white
	# weak: the texture lives as long as a material uses it, then its VRAM is released (strong
	# references kept every texture of every visited zone: 21 GB VRAM after an hour)
	_tex_cache[key] = weakref(tex) if tex else null
	return tex

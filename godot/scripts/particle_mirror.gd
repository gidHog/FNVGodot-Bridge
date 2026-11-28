class_name ParticleMirror
extends Node3D
## Draws the game's own particle systems (simulated by Gamebryo, streamed as positions/colors/radii)
## as camera-facing billboards. One MultiMeshInstance3D per particle system.

var nif: NifLoader
var _systems := {}   # key -> MultiMeshInstance3D
var _mats := {}      # texture|additive -> material
const MAX_PER_SYSTEM := 400
const DEFAULT_RADIUS := 15.0  # game units, when the game exposes no radii


func _init(p_nif: NifLoader) -> void:
	nif = p_nif
	name = "Particles"


const P_ADD := preload("res://shaders/fnv_particle_add.gdshader")
const P_BLEND := preload("res://shaders/fnv_particle_blend.gdshader")


## Game-accurate particle material: billboard + rotation, flipbook frames, soft depth fade.
func _material(tex_path: String, additive: bool, rects: PackedFloat32Array) -> Material:
	var key := tex_path + "|" + str(additive) + "|" + str(rects)
	if _mats.has(key): return _mats[key]
	var m := ShaderMaterial.new()
	m.shader = P_ADD if additive else P_BLEND
	# Draw volumetric smoke/dust/fire AFTER coplanar wall decals (render_priority -10) and distant
	# sky-glow cards (-15) so large corner-building decal meshes never sort in front of closer smoke!
	m.render_priority = 5 if additive else 4
	var tex: Texture2D = nif.get_texture(tex_path) if tex_path != "" else null
	m.set_shader_parameter("tex_diffuse", tex if tex else _soft_sprite())   # never bare squares
	var n := rects.size() / 4
	if n > 0:
		var arr: Array[Vector4] = []
		for k in n:
			# each frame is (u offset, width, v offset, height) - verified on mps\mpsfiremed01.nif:
			# (0,.25,0,.5) (.25,.25,0,.5) ... a 4x2 flipbook. The shader wants (left, right, top, bottom).
			# Reading them as edges gave zero-width frames: flames turned into flat smeared sheets.
			var u := rects[k * 4]; var du := rects[k * 4 + 1]; var v := rects[k * 4 + 2]; var dv := rects[k * 4 + 3]
			arr.append(Vector4(u, u + du, v, v + dv))
		m.set_shader_parameter("rects", arr)
	m.set_shader_parameter("rect_count", n)
	_mats[key] = m
	return m


static var _soft: Texture2D
static func _soft_sprite() -> Texture2D:
	if _soft: return _soft
	var g := GradientTexture2D.new()
	g.fill = GradientTexture2D.FILL_RADIAL
	g.fill_from = Vector2(0.5, 0.5); g.fill_to = Vector2(1.0, 0.5)
	var gr := Gradient.new()
	gr.set_color(0, Color(1, 1, 1, 1)); gr.set_color(1, Color(1, 1, 1, 0))
	g.gradient = gr; g.width = 64; g.height = 64
	_soft = g
	return _soft


## Parses a PARTICLES chunk body at o and updates all systems.
func apply(p: PackedByteArray, o: int) -> void:
	var n := p.decode_u32(o); o += 4
	var seen := {}
	for i in n:
		var key := p.decode_u32(o); o += 4
		var xf_f := p.slice(o, o + 52).to_float32_array(); o += 52
		var tl := p.decode_u16(o); var tex := p.slice(o + 2, o + 2 + tl).get_string_from_ascii(); o += 2 + tl
		var additive := p[o] == 1; o += 1
		var cnt := p.decode_u16(o); o += 2
		var pos := p.slice(o, o + cnt * 12).to_float32_array(); o += cnt * 12
		var col_off := o; o += cnt * 4
		var radii := p.slice(o, o + cnt * 4).to_float32_array(); o += cnt * 4
		var angles := p.slice(o, o + cnt * 4).to_float32_array(); o += cnt * 4
		var nsub := p[o]; o += 1
		var rects := PackedFloat32Array()
		var frames := PackedByteArray()
		if nsub > 0:
			rects = p.slice(o, o + nsub * 16).to_float32_array(); o += nsub * 16
			frames = p.slice(o, o + cnt); o += cnt
		seen[key] = true
		var mmi: MultiMeshInstance3D = _systems.get(key)
		if mmi == null:
			mmi = MultiMeshInstance3D.new()
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.use_colors = true
			mm.use_custom_data = true   # INSTANCE_CUSTOM.x = billboard rotation (radians)
			var quad := QuadMesh.new()
			quad.material = _material(tex, additive, rects)
			mm.mesh = quad
			mmi.multimesh = mm
			mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			add_child(mmi)
			_systems[key] = mmi
		var sys_xf := FNVSpace.ni_to_godot(xf_f.slice(0, 9), Vector3(xf_f[9], xf_f[10], xf_f[11]), xf_f[12])
		# NiPSys particles are either local to the system node or already in world space
		# world space when the particles sit near the system's own position rather than near the
		# origin (an absolute "far from 0" test failed in small worldspaces like the Strip, where
		# world coordinates are near 0: flames got offset twice and hung in the air)
		var world_space := false
		if cnt > 0:
			var avg := Vector3.ZERO; var m := mini(cnt, 8)
			for j in m: avg += Vector3(pos[j * 3], pos[j * 3 + 1], pos[j * 3 + 2])
			avg /= float(m)
			var origin := Vector3(xf_f[9], xf_f[10], xf_f[11])
			world_space = avg.distance_to(origin) < avg.length()
		var mm2 := mmi.multimesh
		cnt = mini(cnt, MAX_PER_SYSTEM)   # CPU budget: live particles beyond this are skipped (not enlarged)
		if mm2.instance_count != cnt: mm2.instance_count = cnt
		if cnt == 0: continue
		# Move mmi.global_position to the live particle centroid so Godot's transparent pass sorts
		# smoke/dust/fire at its actual distance rather than world origin (0,0,0) (reports 20-47-29 & 20-48-18)!
		var wps := PackedVector3Array(); wps.resize(cnt)
		var center := Vector3.ZERO
		var sys_scale := 1.0 if world_space else sys_xf.basis.get_scale().x
		for j in cnt:
			var lp := FNVSpace.point(Vector3(pos[j * 3], pos[j * 3 + 1], pos[j * 3 + 2]))
			var wp := lp if world_space else sys_xf * lp
			wps[j] = wp
			center += wp
		center /= float(cnt)
		mmi.global_position = center
		var min_p := Vector3.ZERO; var max_p := Vector3.ZERO
		# one bulk buffer upload: per instance 12 floats transform, 4 color, 4 custom
		var buf := PackedFloat32Array(); buf.resize(cnt * 20)
		for j in cnt:
			var rel := wps[j] - center
			var r := radii[j] if radii[j] > 0.01 else DEFAULT_RADIUS
			var sz := r * 2.0 * FNVSpace.UNITS_TO_METERS * sys_scale
			var half := Vector3(sz, sz, sz) * 0.6
			if j == 0:
				min_p = rel - half; max_p = rel + half
			else:
				min_p = min_p.min(rel - half); max_p = max_p.max(rel + half)
			var c := col_off + j * 4
			var bi := j * 20
			buf[bi] = sz; buf[bi + 3] = rel.x
			buf[bi + 5] = sz; buf[bi + 7] = rel.y
			buf[bi + 10] = sz; buf[bi + 11] = rel.z
			buf[bi + 12] = p[c] / 255.0; buf[bi + 13] = p[c + 1] / 255.0; buf[bi + 14] = p[c + 2] / 255.0; buf[bi + 15] = p[c + 3] / 255.0
			buf[bi + 16] = angles[j]
			buf[bi + 17] = float(frames[j]) if j < frames.size() else 0.0
		mm2.buffer = buf
		mmi.custom_aabb = AABB(min_p, (max_p - min_p).max(Vector3(0.1, 0.1, 0.1)))
	for k in _systems.keys():
		if not seen.has(k):
			_systems[k].queue_free(); _systems.erase(k)

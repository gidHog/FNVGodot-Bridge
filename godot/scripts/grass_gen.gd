class_name GrassGen
extends RefCounted
## Procedural grass that replaces the game's grass cards (crossed flat quads) with real 3D clumps:
## individually modelled, curved, tapered blades with rounded normals, colour variation per blade,
## translucency, ambient occlusion towards the root, wind and the player pushing through.
## Everything that defines the look comes from the ORIGINAL grass form, so mods still work:
##  - colours: sampled from the original grass texture (root / middle / tip / dry tones)
##  - height and footprint: the original model's bounds
##  - where and how dense: the game's own grass data (LTEX -> GRAS), unchanged
## OPT-IN (FNV_PROCEDURAL_GRASS=1). Default: the game's own grass meshes and textures with a
## modern grass shader (modernize()), which keeps the original look.

const SHADER := preload("res://shaders/fnv_grass.gdshader")
const BLADES := 40        # per clump
const SEGMENTS := 4       # per blade (curve)

static var enabled := OS.get_environment("FNV_PROCEDURAL_GRASS") != ""
const CARD_SHADER := preload("res://shaders/fnv_grass_card.gdshader")


## The original grass parts with the modern grass shader (same mesh and texture).
static func modernize(parts: Array) -> Array:
	var bb := AABB(); var first := true
	for p in parts:
		var m: Mesh = p[0]
		if m == null: continue
		var b: AABB = (p[1] as Transform3D) * m.get_aabb()
		bb = b if first else bb.merge(b); first = false
	if first: return parts
	var out := []
	for p in parts:
		var am := p[0] as ArrayMesh
		if am == null: out.append(p); continue
		var nm := ArrayMesh.new()
		for si in am.get_surface_count():
			nm.add_surface_from_arrays(am.surface_get_primitive_type(si), am.surface_get_arrays(si))
			var src := am.surface_get_material(si)
			var tex: Texture2D = null
			var thr := 0.5
			var m_vc := true
			if src is ShaderMaterial:
				var t = (src as ShaderMaterial).get_shader_parameter("tex_diffuse")
				if t is Texture2D: tex = t
				var th = (src as ShaderMaterial).get_shader_parameter("alpha_cutoff")
				if th is float: thr = clampf(th, 0.2, 0.6)
				var vc = (src as ShaderMaterial).get_shader_parameter("use_vertex_color")
				if vc is bool: m_vc = vc
			elif src is BaseMaterial3D: tex = (src as BaseMaterial3D).albedo_texture
			if tex == null:
				nm.surface_set_material(si, src); continue
			var m := ShaderMaterial.new()
			m.shader = CARD_SHADER
			m.set_shader_parameter("tex_diffuse", tex)
			m.set_shader_parameter("alpha_threshold", thr)
			m.set_shader_parameter("clump_height", maxf(bb.end.y, 0.1))
			m.set_shader_parameter("use_vertex_color", m_vc)
			nm.surface_set_material(si, m)
		out.append([nm, p[1]])
	return out
static var _palettes := {}


## Original grass parts ([mesh, xform], ...) -> procedural parts (same format), or [] if the
## original has nothing to derive from.
static func from_original(parts: Array, seed_v: int) -> Array:
	var bb := AABB(); var first := true
	var tex: Texture2D = null
	for p in parts:
		var m: Mesh = p[0]
		if m == null: continue
		var b: AABB = (p[1] as Transform3D) * m.get_aabb()
		bb = b if first else bb.merge(b); first = false
		if tex == null:
			for si in m.get_surface_count():
				var mat := m.surface_get_material(si)
				if mat is ShaderMaterial and (mat as ShaderMaterial).get_shader_parameter("tex_diffuse") is Texture2D:
					tex = (mat as ShaderMaterial).get_shader_parameter("tex_diffuse"); break
				if mat is BaseMaterial3D and (mat as BaseMaterial3D).albedo_texture:
					tex = (mat as BaseMaterial3D).albedo_texture; break
	if first or tex == null: return []
	var h := clampf(bb.end.y * 0.8, 0.12, 2.0)   # cards have transparent headroom
	var r := clampf(maxf(bb.size.x, bb.size.z) * 0.42, 0.12, 2.5)   # same footprint as the original
	var pal := palette(tex)
	# same coverage: blade count grows with the footprint area (wide carpets need many blades)
	# short grass hides less ground per blade: more of them
	var blades := clampi(int(BLADES * pow(r / 0.35, 2.0) * clampf(0.5 / h, 1.0, 2.5)), 24, 520)
	var mesh := build_clump(h, r, seed_v, blades, SEGMENTS if blades <= 80 else (3 if blades <= 240 else 2))
	var mat := ShaderMaterial.new()
	mat.shader = SHADER
	mat.set_shader_parameter("root_color", pal[0])
	mat.set_shader_parameter("mid_color", pal[1])
	mat.set_shader_parameter("tip_color", pal[2])
	mat.set_shader_parameter("dry_color", pal[3])
	mat.set_shader_parameter("blade_height", h)
	mesh.surface_set_material(0, mat)
	# distance version: a quarter of the blades, straight 1-segment blades, same material
	var far := build_clump(h, r, seed_v + 1, maxi(blades / 4, 8), 1)
	far.surface_set_material(0, mat)
	mesh.set_meta("far_mesh", far)
	return [[mesh, Transform3D.IDENTITY]]


## Root, middle, tip and dry colours of a grass texture (only its opaque texels: the blades).
static func palette(tex: Texture2D) -> Array:
	var key := tex.resource_path if tex.resource_path != "" else str(tex.get_rid())
	if _palettes.has(key): return _palettes[key]
	var res := [Color(0.25, 0.24, 0.12), Color(0.42, 0.40, 0.2), Color(0.6, 0.56, 0.32), Color(0.66, 0.58, 0.38)]
	var img := tex.get_image()
	if img:
		img = img.duplicate()
		if img.is_compressed(): img.decompress()
		img.clear_mipmaps(); img.convert(Image.FORMAT_RGBA8)
		img.resize(48, 48, Image.INTERPOLATE_BILINEAR)
		var px := []
		for y in 48:
			for x in 48:
				var c := img.get_pixel(x, y)
				if c.a > 0.5: px.append(c)
		if px.size() > 20:
			px.sort_custom(func(a: Color, b: Color): return a.get_luminance() < b.get_luminance())
			var n := px.size()
			var avg := func(a0: float, a1: float) -> Color:
				var s := Color(0, 0, 0)
				var i0 := int(n * a0); var i1 := maxi(int(n * a1), i0 + 1)
				for i in range(i0, i1): s += px[i]
				return Color(s.r / (i1 - i0), s.g / (i1 - i0), s.b / (i1 - i0))
			var root: Color = avg.call(0.05, 0.35)
			var mid: Color = avg.call(0.35, 0.7)
			var tip: Color = avg.call(0.7, 0.97)
			# dry tone: the tip bleached towards straw (the Mojave sun)
			var dry := tip.lerp(Color(tip.get_luminance() * 1.15, tip.get_luminance() * 1.0, tip.get_luminance() * 0.7), 0.6)
			# the cards' texels are pre-shaded and darker than they read in-game: lift and saturate
			var fix := func(c: Color, k: float) -> Color:
				var l := c.get_luminance()
				var s := Color(l, l, l).lerp(c, 1.4)
				return Color(clampf(s.r * k, 0, 1), clampf(s.g * k, 0, 1), clampf(s.b * k, 0, 1))
			res = [fix.call(root, 1.15), fix.call(mid, 1.15), fix.call(tip, 1.1), fix.call(dry, 1.1)]
	_palettes[key] = res
	return res


## One clump: BLADES curved, tapered blades in a disc of radius r, height ~h (metres).
## UV.x across the blade (0..1), UV.y = height fraction; COLOR = per-blade random values
## (r: dryness, g: brightness, b: tone) and alpha = height fraction (wind/push weight).
static func build_clump(h: float, r: float, seed_v: int, blades := BLADES, segments := SEGMENTS) -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_v
	var v := PackedVector3Array(); var nr := PackedVector3Array(); var uv := PackedVector2Array()
	var col := PackedColorArray(); var idx := PackedInt32Array()
	for b in blades:
		# outer blades lower and leaning further out: a natural tuft shape
		var d := sqrt(rng.randf()) * r
		var a := rng.randf() * TAU
		var base := Vector3(cos(a) * d, 0.0, sin(a) * d)
		var bh := h * lerpf(0.4, 1.05, rng.randf()) * (1.0 - 0.4 * d / r)
		var face := rng.randf() * TAU                       # blade orientation
		var lean_dir := Vector3(cos(a), 0.0, sin(a)).lerp(Vector3(cos(face), 0, sin(face)), 0.4).normalized()
		var lean := lerpf(0.2, 0.75, rng.randf()) * (0.4 + d / r)   # dry tufts splay outwards
		var w := lerpf(0.006, 0.014, rng.randf()) * clampf(h / 0.6, 0.7, 1.5) * (1.0 + clampf((0.4 - h) / 0.4, 0.0, 1.0) * 0.8)
		var side := Vector3(cos(face + PI * 0.5), 0.0, sin(face + PI * 0.5))
		var twist := rng.randf_range(-0.6, 0.6)
		var c := Color(rng.randf(), lerpf(0.82, 1.12, rng.randf()), rng.randf(), 0.0)
		var start := v.size()
		for s in segments + 1:
			var t := float(s) / segments
			# quadratic bend: upright at the root, drooping towards the tip
			var p := base + Vector3(0.0, bh * t * (1.0 - 0.25 * lean * t), 0.0) + lean_dir * (lean * bh * t * t)
			var sd := side.rotated(Vector3.UP, twist * t)
			var hw := w * (1.0 - pow(t, 1.6)) * 0.5 + 0.0004
			var tang := (lean_dir * (2.0 * lean * bh * t) + Vector3(0, bh, 0)).normalized()
			var n0 := sd.cross(tang).normalized()
			if n0.dot(lean_dir) < 0.0: n0 = -n0
			# rounded blade: edge normals tilted sideways, everything tilted up (soft, grass-like light)
			for e in 2:
				var sg := -1.0 if e == 0 else 1.0
				v.append(p + sd * hw * sg)
				nr.append((n0 + sd * sg * 0.45 + Vector3.UP * 0.6).normalized())
				uv.append(Vector2(float(e), t))
				col.append(Color(c.r, c.g, c.b, t))
		for s in segments:
			var i0 := start + s * 2
			idx.append_array([i0, i0 + 2, i0 + 1, i0 + 1, i0 + 2, i0 + 3])
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = v; arr[Mesh.ARRAY_NORMAL] = nr; arr[Mesh.ARRAY_TEX_UV] = uv
	arr[Mesh.ARRAY_COLOR] = col; arr[Mesh.ARRAY_INDEX] = idx
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return m

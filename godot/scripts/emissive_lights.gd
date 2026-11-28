class_name EmissiveLights
extends RefCounted
## Auto-spawns clustered Forward+ OmniLight3D nodes onto emissive NIF models (neon signs,
## Strip casino marquees, Sunset Sarsaparilla / Nuka-Cola machines, jukeboxes, terminals,
## streetlamps, lanterns, and glowing bulbs) so self-illuminated 2010 meshes cast real
## colored PBR bounce & wet/metallic specular reflections onto streets, NPCs, and 1st-person
## weapons — and blink/tint in real time when animated by FNV's CH_GEOM_STATE / CH_EMIT!

const FP_LAYER := 1 << 19
const MAX_LIGHTS_PER_MODEL := 4
const CLUSTER_RADIUS_M := 2.6

static var enabled := true
static var energy_scale := 1.0
static var interior_active := false   # interiors use Obsidian's authored LIGH point lights + VoxelGI

const SKIP_KEYWORDS := [
	"fxlightbeam", "fxglow", "fxdust", "fxmist", "fxsmoke", "fxfog", "fxsteam",
	"pipboy", "sky", "cloud", "water", "decal", "blood", "ashpile", "goo",
	"muzzle", "impact", "explosion", "laserbolt", "plasmabolt", "window",
	"characters\\", "creatures\\", "weapons\\", "armor\\",
]

const NEON_KEYWORDS := [
	"neon", "marquee", "tops", "gomorrah", "ultralux", "lucky38", "wrangler",
	"vickie", "silverrush", "mickralph", "welcome", "vegas", "casino", "open_sign",
]

const PROP_KEYWORDS := [
	"vending", "nukacola", "sunset", "sarsaparilla", "jukebox", "slotmachine",
	"terminal", "screen", "monitor", "nixie", "lamp", "lantern", "lightpost",
	"streetlight", "bulb", "chandelier", "sconce", "brazier", "campfire", "firebarrel",
]


static func _rel_xform(root: Node3D, child: Node3D) -> Transform3D:
	var xf := Transform3D.IDENTITY
	var cur: Node = child
	while cur and cur != root:
		if cur is Node3D:
			xf = (cur as Node3D).transform * xf
		cur = cur.get_parent()
	return xf


static func _guess_neon_color(hint: String, mat_col: Color) -> Color:
	var lum := maxf(mat_col.r, maxf(mat_col.g, mat_col.b))
	var sat := (lum - minf(mat_col.r, minf(mat_col.g, mat_col.b))) / maxf(lum, 0.001)
	if lum > 0.08 and sat > 0.18:
		return Color(mat_col.r / lum, mat_col.g / lum, mat_col.b / lum, 1.0)
	if hint.contains("red") or hint.contains("gomorrah") or hint.contains("nukacola"):
		return Color(1.0, 0.24, 0.18)
	if hint.contains("pink") or hint.contains("magenta") or hint.contains("flamingo"):
		return Color(1.0, 0.28, 0.68)
	if hint.contains("blue") or hint.contains("cyan") or hint.contains("vault") or hint.contains("quantum"):
		return Color(0.28, 0.68, 1.0)
	if hint.contains("green") or hint.contains("terminal") or hint.contains("screen") or hint.contains("silverrush"):
		return Color(0.26, 1.0, 0.48)
	if hint.contains("yellow") or hint.contains("gold") or hint.contains("tops") or hint.contains("sunset") or hint.contains("lucky"):
		return Color(1.0, 0.78, 0.28)
	return Color(1.0, 0.72, 0.36)   # warm incandescent / amber neon default


## Inspects an instantiated model root once and attaches up to MAX_LIGHTS_PER_MODEL clustered OmniLight3Ds.
static func attach_to_model(root: Node3D, model_key: String = "") -> void:
	if root == null or interior_active or root.has_meta("fnv_emissive_lights_checked"):
		return
	root.set_meta("fnv_emissive_lights_checked", true)

	var candidates: Array = []   # [pos_local, color, energy, radius_m, MeshInstance3D]
	var key_l := model_key.to_lower()
	for mi: MeshInstance3D in root.find_children("*", "MeshInstance3D", true, false):
		if mi.mesh == null or mi.has_meta("fnv_helper") or mi.has_meta("fnv_skinned"):
			continue
		if mi.get_parent() is Skeleton3D:
			continue
		var mat := mi.mesh.surface_get_material(0)
		if not (mat is ShaderMaterial):
			continue
		var sm := mat as ShaderMaterial
		if sm.shader == null:
			continue

		var dpath := String(sm.get_meta("fnv_diffuse", "")).to_lower()
		var mname := String(mi.name).to_lower()
		var combined := key_l + " " + dpath + " " + mname + " " + String(root.name).to_lower()

		var skip := false
		for sk in SKIP_KEYWORDS:
			if combined.contains(sk):
				skip = true; break
		if skip:
			continue

		var sh_path := sm.shader.resource_path
		var is_neon := false
		for nk in NEON_KEYWORDS:
			if combined.contains(nk): is_neon = true; break
		var is_prop := false
		for pk in PROP_KEYWORDS:
			if combined.contains(pk): is_prop = true; break

		var valid_emitter := false
		var col := Color(1.0, 0.75, 0.35)
		var base_energy := 0.85

		if sh_path.contains("fnv_effect"):
			var add_mode := sh_path.contains("effect_add")
			var stipple: bool = sm.get_shader_parameter("stipple_dither") == true
			var screen_glow := dpath.contains("screen") or dpath.contains("neon")
			if stipple or screen_glow or (add_mode and (is_neon or is_prop)):
				var mc = sm.get_shader_parameter("material_color")
				var mc_col: Color = mc if mc is Color else Color.WHITE
				col = _guess_neon_color(combined, mc_col)
				base_energy = 1.45 if is_neon else 0.85
				valid_emitter = true
		elif sh_path.contains("fnv_lit"):
			var has_glow: bool = sm.get_shader_parameter("has_glow") == true
			var win_light: bool = sm.get_shader_parameter("window_light") == true
			var em_c = sm.get_shader_parameter("emissive_color")
			var em_col: Color = em_c if em_c is Color else Color.BLACK
			var em_v = sm.get_shader_parameter("emissive_mult")
			var em_m := float(em_v) if (em_v is float or em_v is int) else 1.0
			# Require explicit neon/sign/prop identity so generic architectural _g.dds ceiling/arch trim
			# (e.g. Lucky 38 casino arches & ceiling tiles) never spawns bright colored omni lights!
			if not win_light and (is_neon or is_prop) and (has_glow or (em_col.get_luminance() * em_m > 0.35)):
				col = _guess_neon_color(combined, em_col)
				base_energy = 1.15 if is_neon else 0.55
				valid_emitter = true

		if not valid_emitter:
			continue

		var aabb := mi.get_aabb()
		if aabb.size.length() < 0.05 or aabb.size.length() > 45.0:
			continue
		var rxf := _rel_xform(root, mi)
		var center := rxf * aabb.get_center()
		var span := (rxf.basis.get_scale() * aabb.size).length()
		# Offset slightly forward/outward from sign center so coplanar backing plates don't block grazing light
		var out_dir := rxf.basis.y.normalized()
		if absf(out_dir.y) > 0.9:
			out_dir = rxf.basis.z.normalized()
		var light_pos := center + out_dir * clampf(span * 0.08, 0.12, 0.35)
		var omni_range := clampf(2.6 + span * 1.15, 3.2, 11.5 if is_neon else 6.8)
		candidates.append([light_pos, col, base_energy, omni_range, mi])

	if candidates.is_empty():
		return

	# Sort largest/brightest emitters first, then spatially cluster within CLUSTER_RADIUS_M
	candidates.sort_custom(func(a, b): return float(a[2]) * float(a[3]) > float(b[2]) * float(b[3]))
	var clusters: Array = []   # [pos, col_accum, weight, max_range, Array[MeshInstance3D]]
	for c in candidates:
		var merged := false
		for cl in clusters:
			if (cl[0] as Vector3).distance_to(c[0]) < CLUSTER_RADIUS_M:
				var w_old: float = cl[2]
				var w_new: float = c[2]
				var wt := w_old + w_new
				cl[0] = (cl[0] as Vector3).lerp(c[0], w_new / wt)
				cl[1] = (cl[1] as Color).lerp(c[1], w_new / wt)
				cl[2] = minf(wt, 2.2)
				cl[3] = maxf(float(cl[3]), float(c[3]))
				(cl[4] as Array).append(c[4])
				merged = true
				break
		if not merged and clusters.size() < MAX_LIGHTS_PER_MODEL:
			clusters.append([c[0], c[1], c[2], c[3], [c[4]]])

	var lights_arr: Array[OmniLight3D] = []
	for i in clusters.size():
		var cl: Array = clusters[i]
		var ol := OmniLight3D.new()
		ol.name = "EmissiveGlowLight_%d" % i
		ol.position = cl[0]
		ol.light_color = cl[1]
		var base_e := clampf(float(cl[2]) * 0.85, 0.45, 2.0)
		ol.light_energy = base_e * energy_scale
		ol.light_specular = 0.65
		ol.omni_range = float(cl[3])
		ol.omni_attenuation = 0.35
		ol.shadow_enabled = false   # clustered Forward+ omni lights: zero shadow-atlas cost!
		ol.layers = 1 | FP_LAYER    # illuminates both world and 1st-person weapon/hands!
		ol.distance_fade_enabled = true
		ol.distance_fade_begin = 42.0
		ol.distance_fade_length = 18.0
		ol.visible = enabled
		ol.set_meta("fnv_base_energy", base_e)
		ol.set_meta("fnv_base_color", cl[1])
		ol.set_meta("fnv_src_meshes", cl[4])
		root.add_child(ol)
		lights_arr.append(ol)
	root.set_meta("fnv_emissive_lights", lights_arr)


## Syncs auto-spawned neon/sign lights with animated visibility/color (CH_GEOM_STATE).
static func sync_geom_state(root: Node) -> void:
	if not root.has_meta("fnv_emissive_lights"):
		return
	var lights: Array = root.get_meta("fnv_emissive_lights")
	for ol: OmniLight3D in lights:
		if not is_instance_valid(ol): continue
		if not enabled:
			ol.visible = false
			continue
		var srcs: Array = ol.get_meta("fnv_src_meshes", [])
		var any_on := srcs.is_empty()
		for mi in srcs:
			if is_instance_valid(mi) and (mi as MeshInstance3D).visible:
				var m := (mi as MeshInstance3D).get_active_material(0)
				var black_off := false
				if m is ShaderMaterial:
					var mc = (m as ShaderMaterial).get_shader_parameter("material_color")
					if mc is Color and mc.r + mc.g + mc.b < 0.01:
						black_off = true
				if not black_off:
					any_on = true
					break
		ol.visible = any_on
		ol.light_energy = float(ol.get_meta("fnv_base_energy", 1.0)) * energy_scale


## Syncs auto-spawned neon/sign lights with per-reference XEMI color (CH_EMIT).
static func sync_emit_color(root: Node, col: Color) -> void:
	if not root.has_meta("fnv_emissive_lights"):
		return
	var lum := maxf(col.r, maxf(col.g, col.b))
	if lum < 0.02: return
	var norm_c := Color(col.r / lum, col.g / lum, col.b / lum, 1.0)
	for ol: OmniLight3D in root.get_meta("fnv_emissive_lights"):
		if is_instance_valid(ol):
			var bc: Color = ol.get_meta("fnv_base_color", Color.WHITE)
			ol.light_color = bc.lerp(norm_c, 0.75)

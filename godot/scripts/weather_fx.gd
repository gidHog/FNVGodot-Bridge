class_name WeatherFX
extends Node3D
## Precipitation and lightning for the game's current weather (WTHR flags rainy/snow, thunder
## frequency, lightning color) - the game generates these at runtime (PrecipitationShaderProperty,
## BoltShaderProperty), so Godot renders its own version around the camera.

var camera: Camera3D
var sun: DirectionalLight3D
var env: Environment
var _rain: GPUParticles3D
var _snow: GPUParticles3D
var _bolt: MeshInstance3D
var _info := {}
var _next_flash := 0.0
var _flash := 0.0
var _sun_base := 1.0
var _wind := Vector3.ZERO


func _ready() -> void:
	name = "WeatherFX"
	_rain = _make_rain()
	_snow = _make_snow()
	add_child(_rain); add_child(_snow)
	_bolt = MeshInstance3D.new()
	var bm := StandardMaterial3D.new()
	bm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	bm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	bm.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	bm.cull_mode = BaseMaterial3D.CULL_DISABLED
	bm.vertex_color_use_as_albedo = true
	bm.disable_fog = true
	_bolt.material_override = bm
	_bolt.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_bolt.visible = false
	add_child(_bolt)


func set_weather(info: Dictionary) -> void:
	_info = info
	var rain: bool = info.get("rain", false)
	var snow: bool = info.get("snow", false)
	_rain.emitting = rain
	_snow.emitting = snow
	var w := float(info.get("wind", 0.2))
	_wind = Vector3(1.0, 0.0, 0.4).normalized() * w * 6.0
	(_rain.process_material as ParticleProcessMaterial).gravity = Vector3(_wind.x, -30.0, _wind.z)
	(_snow.process_material as ParticleProcessMaterial).gravity = Vector3(_wind.x * 0.4, -1.2, _wind.z * 0.4)
	_next_flash = 4.0 + randf() * 8.0


## Wetness (0..1) and cloud cover (0..1) for every shader (global params fnv_wetness/fnv_cloudiness):
## rain soaks surfaces within ~25 s, they dry over ~2 min; cloud cover follows the weather type.
var wetness := 0.0
var cloudiness := 0.3


func _update_globals(delta: float) -> void:
	var rain: bool = _info.get("rain", false)
	var target_w := 1.0 if rain else 0.0
	wetness = move_toward(wetness, target_w, delta / (25.0 if rain else 120.0))
	if _info.is_empty(): wetness = 0.0   # interiors (no weather): dry
	var target_c := 0.3
	if rain: target_c = 0.85
	if float(_info.get("thunder", 0.0)) > 0.0: target_c = 1.0
	if _info.get("snow", false): target_c = 0.8
	cloudiness = move_toward(cloudiness, target_c, delta / 30.0)
	RenderingServer.global_shader_parameter_set("fnv_wetness", wetness)
	RenderingServer.global_shader_parameter_set("fnv_cloudiness", cloudiness)


func _process(delta: float) -> void:
	_update_globals(delta)
	if camera == null: return
	var p := camera.global_position
	_rain.global_position = p + Vector3(0, 12, 0)
	_snow.global_position = p + Vector3(0, 10, 0)
	# lightning: rainy weather with thunder; frequency from the weather record
	var thunder := float(_info.get("thunder", 0.0))
	if _info.get("rain", false) and thunder > 0.0:
		_next_flash -= delta
		if _next_flash <= 0.0:
			_strike()
			_next_flash = lerpf(25.0, 4.0, thunder) * (0.5 + randf())
	if _flash > 0.0:
		_flash = maxf(0.0, _flash - delta * 3.5)
		var f := _flash * (0.6 + 0.4 * sin(_flash * 60.0))
		if env: env.background_energy_multiplier = 1.0 + f * 1.2
		if sun: sun.light_energy = _sun_base + f * 0.9
		(_bolt.material_override as StandardMaterial3D).albedo_color = Color(1, 1, 1, clampf(_flash * 1.5, 0.0, 1.0))
		if _flash <= 0.0:
			_bolt.visible = false
			if env: env.background_energy_multiplier = 1.0
			if sun: sun.light_energy = _sun_base


func _strike() -> void:
	if sun: _sun_base = sun.light_energy
	_flash = 1.0
	var col: Color = _info.get("lightning", Color(0.8, 0.85, 1.0))
	if col.v < 0.2: col = Color(0.8, 0.85, 1.0)
	# a jagged bolt from the sky to the horizon, 300-700 m away
	var ang := randf() * TAU
	var dist := 300.0 + randf() * 400.0
	var base := camera.global_position + Vector3(cos(ang), 0, sin(ang)) * dist
	var top := base + Vector3(randf_range(-40, 40), 260.0 + randf() * 120.0, randf_range(-40, 40))
	var im := ImmediateMesh.new()
	_add_bolt(im, top, base, 14.0, 5, col, 4.0)
	_bolt.mesh = im
	_bolt.visible = true


## Glowing ribbon along a recursively displaced line (+ forks), facing the camera.
func _add_bolt(im: ImmediateMesh, a: Vector3, b: Vector3, width: float, depth: int, col: Color, jag: float) -> void:
	var pts := [a, b]
	for d in depth:
		var np := []
		for i in pts.size() - 1:
			var m: Vector3 = (pts[i] + pts[i + 1]) * 0.5
			var len: float = ((pts[i + 1] as Vector3) - (pts[i] as Vector3)).length()
			m += Vector3(randf_range(-1, 1), randf_range(-0.3, 0.3), randf_range(-1, 1)) * len * 0.18
			np.append(pts[i]); np.append(m)
		np.append(pts.back())
		pts = np
	var view := camera.global_position
	im.surface_begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in pts.size() - 1:
		var p0: Vector3 = pts[i]; var p1: Vector3 = pts[i + 1]
		var side := (p1 - p0).cross(view - p0).normalized() * width * 0.5
		for layer in [[1.0, Color(col, 0.35)], [0.25, Color(1, 1, 1, 1)]]:   # soft glow + white core
			var s: Vector3 = side * float(layer[0])
			var c: Color = layer[1]
			im.surface_set_color(c); im.surface_add_vertex(p0 - s)
			im.surface_set_color(c); im.surface_add_vertex(p0 + s)
			im.surface_set_color(c); im.surface_add_vertex(p1 + s)
			im.surface_set_color(c); im.surface_add_vertex(p0 - s)
			im.surface_set_color(c); im.surface_add_vertex(p1 + s)
			im.surface_set_color(c); im.surface_add_vertex(p1 - s)
	im.surface_end()
	# one or two forks
	if jag > 1.0:
		for k in randi_range(1, 2):
			var i0 := randi_range(pts.size() / 4, pts.size() * 3 / 4)
			var fp: Vector3 = pts[i0]
			var fe := fp + Vector3(randf_range(-60, 60), -randf_range(40, 120), randf_range(-60, 60))
			_add_bolt(im, fp, fe, width * 0.5, depth - 2, col, 1.0)


func _make_rain() -> GPUParticles3D:
	var p := GPUParticles3D.new()
	p.amount = 6000
	p.lifetime = 1.2
	p.visibility_aabb = AABB(Vector3(-40, -40, -40), Vector3(80, 80, 80))
	p.local_coords = false
	p.emitting = false
	var pm := ParticleProcessMaterial.new()
	pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
	pm.emission_box_extents = Vector3(25, 2, 25)
	pm.direction = Vector3(0, -1, 0)
	pm.spread = 2.0
	pm.initial_velocity_min = 14.0; pm.initial_velocity_max = 18.0
	pm.gravity = Vector3(0, -30, 0)
	pm.collision_mode = ParticleProcessMaterial.COLLISION_HIDE_ON_CONTACT
	p.process_material = pm
	var q := QuadMesh.new(); q.size = Vector2(0.025, 0.7)
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.billboard_mode = BaseMaterial3D.BILLBOARD_FIXED_Y
	m.billboard_keep_scale = true
	m.albedo_color = Color(0.8, 0.85, 0.95, 0.5)
	m.proximity_fade_enabled = true; m.proximity_fade_distance = 0.5
	q.material = m
	p.draw_pass_1 = q
	return p


func _make_snow() -> GPUParticles3D:
	var p := GPUParticles3D.new()
	p.amount = 5000
	p.lifetime = 9.0
	p.visibility_aabb = AABB(Vector3(-40, -40, -40), Vector3(80, 80, 80))
	p.local_coords = false
	p.emitting = false
	var pm := ParticleProcessMaterial.new()
	pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
	pm.emission_box_extents = Vector3(25, 2, 25)
	pm.direction = Vector3(0, -1, 0)
	pm.spread = 25.0
	pm.initial_velocity_min = 0.6; pm.initial_velocity_max = 1.4
	pm.gravity = Vector3(0, -1.2, 0)
	pm.turbulence_enabled = true
	pm.turbulence_noise_strength = 0.6
	pm.turbulence_noise_scale = 6.0
	pm.scale_min = 0.6; pm.scale_max = 1.4
	pm.collision_mode = ParticleProcessMaterial.COLLISION_HIDE_ON_CONTACT
	p.process_material = pm
	var q := QuadMesh.new(); q.size = Vector2(0.05, 0.05)
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	m.albedo_texture = ParticleMirror._soft_sprite()
	m.albedo_color = Color(1, 1, 1, 0.85)
	q.material = m
	p.draw_pass_1 = q
	return p

extends SceneTree
func _init() -> void:
	var a := OS.get_cmdline_user_args()
	RenderingServer.global_shader_parameter_set("fnv_cloudiness", float(a[1]))
	var w := Node3D.new(); root.add_child(w)
	var env := WorldEnvironment.new(); var e := Environment.new(); e.background_mode = Environment.BG_SKY
	e.sky = Sky.new(); var m := ShaderMaterial.new(); m.shader = load("res://shaders/fnv_sky.gdshader")
	m.set_shader_parameter("sky_top_color", Color(0.25, 0.42, 0.72)); m.set_shader_parameter("sky_horizon_color", Color(0.85, 0.72, 0.55))
	m.set_shader_parameter("sun_tint", Color(1.0, 0.82, 0.6)); m.set_shader_parameter("sky_energy_multiplier", 1.3)
	e.sky.sky_material = m; e.tonemap_mode = Environment.TONE_MAPPER_AGX
	env.environment = e; w.add_child(env)
	var sun := DirectionalLight3D.new(); sun.rotation_degrees = Vector3(-12, 20, 0); sun.light_energy = 2.0; w.add_child(sun)
	var cam := Camera3D.new(); cam.fov = 80; w.add_child(cam); cam.rotation_degrees = Vector3(14, 25, 0)
	for k in 10: await process_frame
	root.get_texture().get_image().save_png(a[0])
	quit()

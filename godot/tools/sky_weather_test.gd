extends SceneTree
## Offline sky check: renders the FNV sky shader for fair day / sunset / storm with game cloud
## textures and FNV-like sky colours. Args: <out prefix>
func _init() -> void:
	await process_frame
	var out := OS.get_cmdline_user_args()[0]
	var nif := NifLoader.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	var w := Node3D.new(); get_root().add_child(w)
	var mat := ShaderMaterial.new(); mat.shader = load("res://shaders/fnv_sky.gdshader")
	var env := Environment.new(); env.background_mode = Environment.BG_SKY; env.sky = Sky.new(); env.sky.sky_material = mat
	env.tonemap_mode = Environment.TONE_MAPPER_AGX
	var we := WorldEnvironment.new(); we.environment = env; w.add_child(we)
	var sun := DirectionalLight3D.new(); w.add_child(sun)
	var cam := Camera3D.new(); cam.fov = 75.0; w.add_child(cam)
	var ground := MeshInstance3D.new(); var pm := PlaneMesh.new(); pm.size = Vector2(4000, 4000); ground.mesh = pm
	var gm := StandardMaterial3D.new(); gm.albedo_color = Color(0.45, 0.38, 0.3); ground.material_override = gm; ground.position.y = -1.6; w.add_child(ground)
	var cases := [
		# name, sky top, horizon, sun tint, sun dir (towards sun), cloudiness, cloud texture
		["day", Color(0.32, 0.5, 0.78), Color(0.78, 0.74, 0.66), Color(1.0, 0.92, 0.75), Vector3(0.3, 0.75, -0.6), 0.35, "textures/sky/wastelandcloudhorizon01.dds"],
		["sunset", Color(0.28, 0.33, 0.5), Color(0.95, 0.6, 0.35), Color(1.0, 0.62, 0.32), Vector3(0.0, 0.06, -1.0), 0.45, "textures/sky/wastelandcloudhorizon02.dds"],
		["storm", Color(0.3, 0.32, 0.36), Color(0.45, 0.45, 0.47), Color(0.8, 0.82, 0.85), Vector3(0.4, 0.6, -0.6), 1.0, "textures/nvdlc02/sky/nvdlc02_stomclouds.dds"],
	]
	for c in cases:
		mat.set_shader_parameter("sky_top_color", c[1]); mat.set_shader_parameter("sky_horizon_color", c[2])
		mat.set_shader_parameter("ground_horizon_color", c[2]); mat.set_shader_parameter("sun_tint", c[3])
		mat.set_shader_parameter("cloud0", nif.get_texture(c[6])); mat.set_shader_parameter("cloud_enabled", Vector4(1, 0, 0, 0))
		mat.set_shader_parameter("cloud_speed", Vector4(20, 0, 0, 0))
		RenderingServer.global_shader_parameter_set("fnv_cloudiness", c[5])
		var sd: Vector3 = (c[4] as Vector3).normalized()
		sun.look_at_from_position(Vector3.ZERO, -sd, Vector3.UP); sun.light_color = c[3]; sun.light_energy = 2.2 * 2.0
		cam.look_at_from_position(Vector3.ZERO, Vector3(sd.x, 0.28, sd.z).normalized(), Vector3.UP)
		for k in 12: await process_frame
		await RenderingServer.frame_post_draw
		get_root().get_texture().get_image().save_png("%s_%s.png" % [out, c[0]])
		print("saved ", c[0])
	quit()

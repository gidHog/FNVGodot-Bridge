extends SceneTree
func _init() -> void:
	var nif := NifLoader.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	var w := Node3D.new(); root.add_child(w)
	var env := WorldEnvironment.new(); var e := Environment.new(); e.background_mode = Environment.BG_SKY
	e.sky = Sky.new(); e.sky.sky_material = ProceduralSkyMaterial.new(); e.ssr_enabled = true; e.tonemap_mode = Environment.TONE_MAPPER_AGX
	e.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.environment = e; w.add_child(env)
	var sun := DirectionalLight3D.new(); sun.rotation_degrees = Vector3(-40, 30, 0); sun.light_energy = 1.8; sun.shadow_enabled = true; w.add_child(sun)
	# sloped sand ground
	var g := MeshInstance3D.new(); var pm := PlaneMesh.new(); pm.size = Vector2(60, 60); pm.subdivide_depth = 10; g.mesh = pm
	g.rotation_degrees = Vector3(8, 0, 0); g.position = Vector3(0, -0.6, -6)
	var gm := StandardMaterial3D.new(); gm.albedo_texture = nif.get_texture("textures/landscape/dirt01.dds"); gm.uv1_scale = Vector3(12, 12, 1); g.material_override = gm
	w.add_child(g)
	# rock in the water
	var r := MeshInstance3D.new(); var sm := SphereMesh.new(); sm.radius = 1.2; r.mesh = sm; r.position = Vector3(2.5, -0.3, -10); r.material_override = gm; w.add_child(r)
	var wm := ShaderMaterial.new(); wm.shader = load("res://shaders/fnv_water.gdshader")
	var nt := nif.get_texture("textures/water/wastelandwaternoise.dds")
	if nt == null: nt = nif.get_texture("textures/water/defaultwater.dds")
	if nt: wm.set_shader_parameter("noise_tex", nt); wm.set_shader_parameter("has_noise", true)
	var wp := MeshInstance3D.new(); var wpm := PlaneMesh.new(); wpm.size = Vector2(80, 80); wp.mesh = wpm; wp.material_override = wm; w.add_child(wp)
	var cam := Camera3D.new(); w.add_child(cam)
	await process_frame
	cam.look_at_from_position(Vector3(0, 2.2, 4), Vector3(0, -0.5, -10))
	for k in 12: await process_frame
	root.get_texture().get_image().save_png(OS.get_cmdline_user_args()[0])
	quit()

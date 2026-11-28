extends SceneTree
## Close-up of a model with the modern material layer on/off (side by side). Args: out.png, model
func _init() -> void:
	var a := OS.get_cmdline_user_args()
	var nif := NifLoader.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	var w := Node3D.new(); root.add_child(w)
	var sun := DirectionalLight3D.new(); sun.rotation_degrees = Vector3(-35, -50, 0); sun.light_energy = 1.6; sun.shadow_enabled = true; w.add_child(sun)
	var env := WorldEnvironment.new(); env.environment = Environment.new()
	env.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR; env.environment.ambient_light_color = Color(0.45, 0.45, 0.5)
	env.environment.tonemap_mode = Environment.TONE_MAPPER_AGX; w.add_child(env)
	var size := Vector3.ZERO
	for i in 2:
		var m := nif.instantiate_model(a[1], true)
		w.add_child(m)
		var bb := AABB(); var first := true
		for mi: MeshInstance3D in m.find_children("*", "MeshInstance3D", true, false):
			var b := mi.global_transform * mi.get_aabb() if mi.is_inside_tree() else mi.get_aabb()
			bb = b if first else bb.merge(b); first = false
			if i == 0:
				var mat := mi.get_active_material(0)
				if mat is ShaderMaterial:
					var d: ShaderMaterial = mat.duplicate()
					d.set_shader_parameter("auto_parallax", 0.0); d.set_shader_parameter("detail_strength", 0.0); d.set_shader_parameter("cavity_strength", 0.0)
					mi.set_surface_override_material(0, d)
		size = bb.size
		m.position = Vector3((i - 0.5) * size.x * 1.15, -bb.get_center().y, -bb.get_center().z)
	var cam := Camera3D.new(); w.add_child(cam)
	await process_frame
	cam.look_at_from_position(Vector3(0, size.y * 0.25, size.length() * 0.9), Vector3.ZERO)
	for k in 8: await process_frame
	root.get_texture().get_image().save_png(a[0])
	quit()

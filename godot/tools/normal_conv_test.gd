extends SceneTree
## Which normal-map convention does the lit shader need? A raised dome encoded DirectX-style
## (green = -dz/dy_up), lit from the image's top edge. Correct reading: the dome's top half is
## brighter than its bottom half. Prints top/bottom brightness with flip_normal_green off and on.
func _init() -> void:
	await process_frame
	var n := 256
	var img := Image.create(n, n, false, Image.FORMAT_RGBA8)
	for y in n:
		for x in n:
			var dx := (x - n / 2) / 60.0; var dy := (y - n / 2) / 60.0
			var h := exp(-(dx * dx + dy * dy))
			var gx := -2.0 * dx * h / 60.0 * 40.0      # dz/dx (scaled)
			var gr := -2.0 * dy * h / 60.0 * 40.0      # dz/drow
			var nv := Vector3(-gx, -gr, 1.0).normalized()   # DirectX: y = -(dz/dy_up) = dz/drow * -1... (green down)
			# DirectX green: +y points DOWN the image -> component along image-down = -dz/drow
			img.set_pixel(x, y, Color(nv.x * 0.5 + 0.5, nv.y * 0.5 + 0.5, nv.z * 0.5 + 0.5, 1.0))
	img.generate_mipmaps()
	var tex := ImageTexture.create_from_image(img)
	var w := Node3D.new(); get_root().add_child(w)
	var cam := Camera3D.new(); cam.projection = Camera3D.PROJECTION_ORTHOGONAL; cam.size = 2.0
	cam.position = Vector3(0, 0, 3); w.add_child(cam)
	var env := WorldEnvironment.new(); env.environment = Environment.new()
	env.environment.background_mode = Environment.BG_COLOR; env.environment.background_color = Color.BLACK
	env.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR; env.environment.ambient_light_color = Color.BLACK
	env.environment.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	w.add_child(env)
	var sun := DirectionalLight3D.new(); w.add_child(sun)
	sun.look_at_from_position(Vector3.ZERO, Vector3(0, -1.0, -0.35), Vector3.FORWARD)   # light coming from the top (+y), grazing
	var quad := MeshInstance3D.new(); var qm := QuadMesh.new(); qm.size = Vector2(2, 2); quad.mesh = qm; w.add_child(quad)
	var sm := ShaderMaterial.new(); sm.shader = load("res://shaders/fnv_lit_opaque.gdshader")
	var white := Image.create(4, 4, false, Image.FORMAT_RGBA8); white.fill(Color(0.8, 0.8, 0.8))
	sm.set_shader_parameter("tex_diffuse", ImageTexture.create_from_image(white))
	sm.set_shader_parameter("tex_normal", tex); sm.set_shader_parameter("has_normal", true)
	quad.material_override = sm
	for flip in ["default", false, true]:
		if flip is bool: sm.set_shader_parameter("flip_normal_green", flip)
		for k in 6: await process_frame
		await RenderingServer.frame_post_draw
		var shot := get_root().get_texture().get_image()
		var W := shot.get_width(); var H := shot.get_height()
		var top := 0.0; var bot := 0.0
		for yy in range(int(H * 0.30), int(H * 0.45)):
			for xx in range(int(W * 0.45), int(W * 0.55)): top += shot.get_pixel(xx, yy).get_luminance()
		for yy in range(int(H * 0.55), int(H * 0.70)):
			for xx in range(int(W * 0.45), int(W * 0.55)): bot += shot.get_pixel(xx, yy).get_luminance()
		print("flip_normal_green=%s  dome top %.1f  bottom %.1f  -> %s" % [flip, top, bot, "reads correctly" if top > bot else "INVERTED"])
	quit()

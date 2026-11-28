extends SceneTree
## First-person arms from a report, rendered like the bridge (transparent SubViewport over the
## world) -> how see-through are the hands? Args: report dir, out png, [noglow] [nossao] [nosss]
func _init() -> void:
	var a := OS.get_cmdline_user_args()
	var nif := NifLoader.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	var ab := ActorBuilder.new(nif)
	var f := FileAccess.open(a[0] + "/actors_raw.bin", FileAccess.READ)
	var n := f.get_32(); var actor: Node3D = null
	for i in n:
		var id := f.get_32(); var base := f.get_32()
		var def := f.get_buffer(f.get_32()); var pose := f.get_buffer(f.get_32())
		if id != 0xFF000014: continue
		actor = ab.build(def, 0, base)[1]
		root.add_child(actor)
		ActorBuilder.apply_pose(actor, pose, 0)
	var sk: Skeleton3D = actor.get_node("Skeleton3D")
	for mi in sk.get_children():
		if mi is MeshInstance3D:
			var nm := String(mi.name).to_lower()
			mi.visible = nm.contains("hand") or nm.contains("glove") or nm.contains("pipboy") or nm == "arms"
	var bg := ColorRect.new(); bg.color = Color(0.95, 0.8, 0.2); bg.size = Vector2(1600, 900); root.add_child(bg)
	var box := SubViewportContainer.new(); box.stretch = true; box.size = Vector2(1600, 900); root.add_child(box)
	var vp := SubViewport.new(); vp.transparent_bg = true; vp.msaa_3d = Viewport.MSAA_2X; box.add_child(vp)
	vp.world_3d = root.world_3d
	var sun := DirectionalLight3D.new(); sun.rotation_degrees = Vector3(-30, 60, 0); sun.light_energy = 2.2; sun.shadow_enabled = true; root.add_child(sun)
	var e := Environment.new()
	e.background_mode = Environment.BG_CLEAR_COLOR
	e.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR; e.ambient_light_color = Color(0.5, 0.55, 0.6)
	e.tonemap_mode = Environment.TONE_MAPPER_AGX
	e.glow_enabled = not a.has("noglow"); e.glow_intensity = 0.6; e.glow_bloom = 0.05
	e.ssao_enabled = not a.has("nossao"); e.ssao_intensity = 1.5
	e.adjustment_enabled = true; e.adjustment_saturation = 0.95
	var cam := Camera3D.new(); cam.environment = e; cam.near = 0.01; cam.fov = 55; vp.add_child(cam)
	if a.has("nosss"):
		for mi in sk.get_children():
			if mi is MeshInstance3D and mi.get_active_material(0) is ShaderMaterial:
				var m: ShaderMaterial = mi.get_active_material(0).duplicate(); m.set_shader_parameter("sss_strength", 0.0); mi.set_surface_override_material(0, m)
	var j = JSON.parse_string(FileAccess.get_file_as_string(a[0] + "/report.json"))
	var pm: Array = j.camera.pos_m; var fw: Array = j.camera.forward
	await process_frame
	var cp := Vector3(pm[0], pm[1], pm[2])
	cam.look_at_from_position(cp, cp + Vector3(fw[0], fw[1], fw[2]))
	for k in 8: await process_frame
	var vimg := vp.get_texture().get_image()
	# alpha statistics over pixels the arms cover (alpha > 0.02)
	var cov := 0; var part := 0
	for y in range(0, vimg.get_height(), 2):
		for x in range(0, vimg.get_width(), 2):
			var al := vimg.get_pixel(x, y).a
			if al > 0.02:
				cov += 1
				if al < 0.97: part += 1
	print("arms pixels ", cov, "  partially transparent ", part, " (%.1f%%)" % (100.0 * part / maxf(1, cov)))
	root.get_texture().get_image().save_png(a[1])
	quit()

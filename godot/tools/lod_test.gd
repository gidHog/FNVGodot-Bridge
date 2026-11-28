extends SceneTree
## Offline render of the distant-land system (no game): args: out.png, game x, game y, eye z, yaw deg, pitch deg
func _init() -> void:
	var a := OS.get_cmdline_user_args()
	var data := "C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"
	var vfs := FNVFileSystem.new(data)
	var nif := NifLoader.new(vfs)
	var esm := EsmIndex.new(vfs); esm._build()
	var w := Node3D.new(); root.add_child(w)
	var env := WorldEnvironment.new(); var e := Environment.new()
	e.background_mode = Environment.BG_SKY; e.sky = Sky.new(); e.sky.sky_material = ProceduralSkyMaterial.new()
	e.ambient_light_source = Environment.AMBIENT_SOURCE_SKY; e.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	e.fog_enabled = OS.get_environment("NOFOG") == ""; e.fog_density = 0.0004; e.fog_light_color = Color(0.75, 0.7, 0.62)
	env.environment = e; w.add_child(env)
	var sun := DirectionalLight3D.new(); sun.shadow_enabled = true; sun.rotation_degrees = Vector3(-35, -40, 0); sun.light_energy = 1.4
	sun.directional_shadow_max_distance = 600; w.add_child(sun)
	var mc := ModelCache.new(data, nif); w.add_child(mc)
	var lod := LodManager.new(nif); lod.esm = esm; lod.model_cache = mc; w.add_child(lod)
	var cam := Camera3D.new(); cam.far = 20000; cam.fov = 70; w.add_child(cam)
	var pos := FNVSpace.point(Vector3(float(a[1]), float(a[2]), float(a[3])))
	cam.position = pos
	cam.rotation_degrees = Vector3(float(a[5]), float(a[4]), 0)
	var t0 := Time.get_ticks_msec()
	for f in 2400:
		mc.poll()
		lod.update(OS.get_environment("FNV_WS").hex_to_int() if OS.get_environment("FNV_WS") != "" else 0xDA726, false, cam.global_position)
		await process_frame
		if f > 60 and lod._pending.is_empty() and lod._obj_pending.is_empty() and lod._block_pending.is_empty(): break
	print("lod nodes: ", lod._nodes.size(), " models ", lod._templates.size(), " objects pending ", lod._obj_pending.size(), " blocks pending ", lod._block_pending.size(), " build ms: ", Time.get_ticks_msec() - t0)
	for k in 8: await process_frame
	RenderingServer.viewport_set_measure_render_time(root.get_viewport_rid(), true)
	for k in 30: await process_frame
	var per := {}
	for k in lod._nodes:
		var t := String(k).split(":")[0]
		var nmm := 0
		if is_instance_valid(lod._nodes[k]): nmm = lod._nodes[k].find_children("*", "MultiMeshInstance3D", true, false).size()
		per[t] = int(per.get(t, 0)) + nmm
	print("MMIs per tier (cells): ", per)
	print("PERF draws %d  prims %dk  objects %d  gpu %.2f ms  cpu %.2f ms" % [Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME),
		Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME) / 1000, Performance.get_monitor(Performance.RENDER_TOTAL_OBJECTS_IN_FRAME),
		RenderingServer.viewport_get_measured_render_time_gpu(root.get_viewport_rid()), RenderingServer.viewport_get_measured_render_time_cpu(root.get_viewport_rid())])
	root.get_texture().get_image().save_png(a[0])
	var cat := {}
	for n in lod.find_children("*", "GeometryInstance3D", true, false):
		if not (n as Node3D).is_visible_in_tree(): continue
		var tris := 0; var k := "?"
		if n is MultiMeshInstance3D:
			var mm := (n as MultiMeshInstance3D).multimesh
			if mm and mm.mesh:
				for si in mm.mesh.get_surface_count(): tris += mm.mesh.surface_get_array_index_len(si) / 3 * mm.visible_instance_count if mm.visible_instance_count >= 0 else mm.mesh.surface_get_array_index_len(si) / 3 * mm.instance_count
			k = "objects (multimesh)"
		elif n is MeshInstance3D and (n as MeshInstance3D).mesh:
			var m := (n as MeshInstance3D).mesh
			for si in m.get_surface_count(): tris += m.surface_get_array_index_len(si) / 3
			k = "hlod block" if m.resource_path.ends_with(".res") else ("terrain" if String(n.name).begins_with("") and m.get_surface_count() > 0 and (n as MeshInstance3D).material_override != null else "mesh")
		cat[k] = int(cat.get(k, 0)) + tris
	print("triangles by category (k): ", cat.keys().map(func(x): return "%s=%d" % [x, cat[x] / 1000]))
	print("prims %dk  draws %d  objects %d" % [RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME) / 1000, RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME), RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_OBJECTS_IN_FRAME)])
	lod._quit = true; lod._sem.post()
	quit()

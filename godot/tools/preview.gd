extends SceneTree
## Offline check: loads NIFs straight from the game's archives and saves a screenshot.
## Usage: godot --path godot -s res://tools/preview.gd -- <out.png> <meshes\path1.nif> [path2 ...]
## With --headless it only parses (prints stats) and skips the screenshot.

func _init() -> void:
	var args := OS.get_cmdline_user_args()
	var data := OS.get_environment("FNV_DATA")
	if data == "": data = "C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"
	var t0 := Time.get_ticks_msec()
	var vfs := FNVFileSystem.new(data)
	print("vfs mount ms: ", Time.get_ticks_msec() - t0)
	if args.size() >= 1 and args[0] == "--list":
		var needle := args[1] if args.size() > 1 else ""
		var c := 0
		for a in vfs.archives:
			for k in a.entries:
				if needle in k and c < 40: print(k); c += 1
		quit(); return
	var nif := NifLoader.new(vfs)
	var root := Node3D.new()
	get_root().add_child.call_deferred(root)
	await process_frame
	var aabb := AABB()
	var first := true
	var x := 0.0
	for i in range(1, args.size()):
		t0 = Time.get_ticks_msec()
		var n := nif.instantiate_model(args[i])
		if n == null:
			print("FAILED ", args[i]); continue
		root.add_child(n)
		n.position.x = x
		var meshes := n.find_children("*", "MeshInstance3D", true, false)
		var b := AABB()
		var f2 := true
		for mi: MeshInstance3D in meshes:
			var bb: AABB = mi.global_transform * mi.get_aabb()
			b = bb if f2 else b.merge(bb); f2 = false
		x += b.size.x + 1.0
		aabb = b if first else aabb.merge(b); first = false
		var textured := 0
		if OS.get_environment("NO_NORMALS") == "1":
			for mi: MeshInstance3D in meshes:
				var mm := mi.mesh.surface_get_material(0) as StandardMaterial3D
				if mm: mm.normal_enabled = false
		for mi: MeshInstance3D in meshes:
			var m := mi.mesh.surface_get_material(0) as StandardMaterial3D
			if m and m.albedo_texture: textured += 1
		print("%s: %d meshes (%d textured), aabb %s, %d ms" % [args[i], meshes.size(), textured, b, Time.get_ticks_msec() - t0])
	if DisplayServer.get_name() == "headless":
		quit(); return
	root.add_child(_env())
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50, -30, 0); sun.shadow_enabled = true
	root.add_child(sun)
	var cam := Camera3D.new()
	var c := aabb.get_center(); var r := aabb.size.length() * 0.75 + 0.5
	cam.position = c + Vector3(r * 0.6, r * 0.45, r * 0.8)
	root.add_child(cam)
	cam.look_at(c)
	cam.current = true
	for i in 8: await process_frame
	await RenderingServer.frame_post_draw
	var img := get_root().get_texture().get_image()
	img.save_png(args[0])
	print("saved ", args[0])
	quit()


func _rel(top: Node3D, n: Node3D) -> Transform3D:
	var t := Transform3D.IDENTITY
	var cur: Node = n
	while cur and cur != top:
		t = (cur as Node3D).transform * t
		cur = cur.get_parent()
	return t


func _env() -> WorldEnvironment:
	var we := WorldEnvironment.new()
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.25, 0.3, 0.35)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.5, 0.5, 0.5)
	we.environment = env
	return we

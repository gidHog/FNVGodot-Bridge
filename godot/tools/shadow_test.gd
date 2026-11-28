extends SceneTree
## Renders models on a plane under a low sun to check that they cast shadows.
## Args after "--": output png, then model paths.
func _init() -> void:
	var args := OS.get_cmdline_user_args()
	var nif := NifLoader.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	var w := Node3D.new(); root.add_child(w)
	var pl := MeshInstance3D.new(); var pm := PlaneMesh.new(); pm.size = Vector2(20, 20); pl.mesh = pm; w.add_child(pl)
	var sun := DirectionalLight3D.new(); sun.shadow_enabled = true
	sun.rotation_degrees = Vector3(-25, -60, 0); w.add_child(sun)
	var x := -1.5
	for i in range(1, args.size()):
		var n := nif.instantiate_model(args[i])
		if n:
			n.position = Vector3(x, 0, 0); w.add_child(n); x += 2.5
			if OS.get_environment("STD_MAT") != "":
				for mi: MeshInstance3D in n.find_children("*", "MeshInstance3D", true, false): mi.material_override = StandardMaterial3D.new()
	var cam := Camera3D.new(); cam.position = Vector3(0.5, 3, 6); w.add_child(cam)
	await process_frame
	cam.look_at(Vector3(0.5, 0.5, 0))
	for k in 20: await process_frame
	root.get_texture().get_image().save_png(args[0])
	quit()

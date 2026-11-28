extends SceneTree
## Offline skinning check: poses a flat skeleton from skeleton.nif's own bone world transforms
## and attaches body parts the same way ActorBuilder does. Output should be a body in rest pose.
## godot --path godot -s res://tools/skin_test.gd -- <out.png> [part.nif ...]

func _init() -> void:
	var a := OS.get_cmdline_user_args()
	var vfs := FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data")
	var nif := NifLoader.new(vfs)
	var builder := ActorBuilder.new(nif)
	var root := Node3D.new()
	get_root().add_child.call_deferred(root)
	await process_frame
	var skel_model := nif.instantiate_model("characters/_male/skeleton.nif")
	root.add_child(skel_model)
	skel_model.visible = false
	var skel := Skeleton3D.new()
	root.add_child(skel)
	var bones := {}
	for n: Node in skel_model.find_children("Bip01*", "Node3D", true, false):
		bones[String(n.name)] = (n as Node3D).global_transform
	for bn in bones:
		var i := skel.get_bone_count()
		skel.add_bone(bn)
		skel.set_bone_pose(i, bones[bn])
	print("bones: ", skel.get_bone_count())
	var parts := a.slice(1) if a.size() > 1 else PackedStringArray(["characters/_male/upperbody.nif", "characters/_male/lefthand.nif", "characters/_male/righthand.nif"])
	for p in parts:
		builder._attach_skinned(skel, p)
	print("skinned meshes: ", skel.get_child_count())
	var we := WorldEnvironment.new(); var env := Environment.new()
	env.background_mode = Environment.BG_COLOR; env.background_color = Color(0.25, 0.3, 0.35)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR; env.ambient_light_color = Color(0.5, 0.5, 0.5)
	we.environment = env; root.add_child(we)
	var sun := DirectionalLight3D.new(); sun.rotation_degrees = Vector3(-40, 30, 0); root.add_child(sun)
	var cam := Camera3D.new(); root.add_child(cam)
	cam.position = Vector3(0, 1.0, 2.6); cam.look_at(Vector3(0, 0.9, 0)); cam.current = true
	for i in 8: await process_frame
	await RenderingServer.frame_post_draw
	get_root().get_texture().get_image().save_png(a[0])
	print("saved")
	quit()

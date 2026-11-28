extends SceneTree
## Skin a part onto a skeleton posed like the bridge does (parentless bones, world transforms).
## Args: out.png, skeleton nif, part nif
func _wt(n: Node, root: Node) -> Transform3D:
	var t := Transform3D.IDENTITY
	while n != null and n != root:
		if n is Node3D: t = (n as Node3D).transform * t
		n = n.get_parent()
	return t

func _init() -> void:
	var a := OS.get_cmdline_user_args()
	var nif := NifLoader.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	var w := Node3D.new(); root.add_child(w)
	var sk_src := nif.instantiate_model(a[1], true)
	var skel := Skeleton3D.new(); w.add_child(skel)
	var used := {}
	for c in sk_src.find_children("*", "Node3D", true, false):
		if c is MeshInstance3D: continue
		var bn := String(c.name)
		if used.has(bn): continue
		used[bn] = true
		var bi := skel.get_bone_count(); skel.add_bone(bn)
		skel.set_bone_pose(bi, _wt(c, sk_src))
	var part := nif.instantiate_model(a[2], true)
	var miss := 0; var hand_pos := Vector3.ZERO
	for mi: MeshInstance3D in part.find_children("*", "MeshInstance3D", true, false):
		if mi.skin == null: continue
		for b in mi.skin.get_bind_count():
			if skel.find_bone(String(mi.skin.get_bind_name(b))) < 0: miss += 1; print("missing bone: ", mi.skin.get_bind_name(b))
		mi.get_parent().remove_child(mi); mi.transform = Transform3D.IDENTITY
		skel.add_child(mi); mi.skeleton = NodePath("..")
		hand_pos = mi.get_aabb().get_center()
	print("bones ", skel.get_bone_count(), " missing ", miss)
	if OS.get_environment("CURL") != "":
		var hb0 := skel.find_bone("Bip01 R Hand")
		var piv := skel.get_bone_pose(hb0).origin
		var rot := Transform3D(Basis(Vector3(0, 0, 1), deg_to_rad(60.0)), Vector3.ZERO)
		var R := Transform3D(Basis(), piv) * rot * Transform3D(Basis(), -piv)
		for bi in skel.get_bone_count():
			var bn := skel.get_bone_name(bi)
			if bn == "Bip01 R Hand" or bn.begins_with("Bip01 R Finger") or bn.begins_with("Bip01 R Thumb"):
				skel.set_bone_pose(bi, R * skel.get_bone_pose(bi))
	skel.force_update_all_bone_transforms()
	if OS.get_environment("CURL") != "":
		for mi: MeshInstance3D in skel.get_children().filter(func(c): return c is MeshInstance3D):
			var arr := mi.mesh.surface_get_arrays(0)
			var vs: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]; var bs: PackedInt32Array = arr[Mesh.ARRAY_BONES]; var ws: PackedFloat32Array = arr[Mesh.ARRAY_WEIGHTS]
			var stat := {}
			for v in vs.size():
				var key := ""
				for k in 4:
					if ws[v * 4 + k] > 0.001: key += "%s=%.2f " % [mi.skin.get_bind_name(bs[v * 4 + k]), ws[v * 4 + k]]
				for k2 in 4:
					if ws[v * 4 + k2] > 0.001: stat[mi.skin.get_bind_name(bs[v * 4 + k2])] = int(stat.get(mi.skin.get_bind_name(bs[v * 4 + k2]), 0)) + 1
			var ks := stat.keys(); ks.sort()
			for k in ks.slice(0, 25): print(stat[k], "  ", k)
	var hb := skel.find_bone("Bip01 R Hand")
	var center := skel.get_bone_global_pose(hb).origin if hb >= 0 else hand_pos
	var sun := DirectionalLight3D.new(); sun.rotation_degrees = Vector3(-40, 30, 0); w.add_child(sun)
	var env := WorldEnvironment.new(); env.environment = Environment.new(); env.environment.ambient_light_color = Color(0.4, 0.4, 0.45); env.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR; w.add_child(env)
	var cam := Camera3D.new(); w.add_child(cam)
	await process_frame
	cam.look_at_from_position(center + Vector3(0.25, 0.15, 0.3), center)
	for k in 8: await process_frame
	root.get_texture().get_image().save_png(a[0])
	quit()

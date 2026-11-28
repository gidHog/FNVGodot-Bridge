extends SceneTree
## Which first-person bones sit exactly in their rest pose (not animated) in a report?
func _wt(n: Node, root: Node) -> Transform3D:
	var t := Transform3D.IDENTITY
	while n != null and n != root:
		if n is Node3D: t = (n as Node3D).transform * t
		n = n.get_parent()
	return t
func _init() -> void:
	var a := OS.get_cmdline_user_args()
	var nif := NifLoader.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	var target := (a[1] if a.size() > 1 else "FF000014").hex_to_int()
	var skn := nif.instantiate_model("meshes/characters/_1stperson/skeleton.nif" if target == 0xFF000014 else "meshes/characters/_male/skeleton.nif", true)
	var rest_local := {}; var parent_of := {}
	for c in skn.find_children("Bip01*", "Node3D", true, false):
		rest_local[String(c.name)] = (c as Node3D).transform
		parent_of[String(c.name)] = String(c.get_parent().name)
	var ab := ActorBuilder.new(nif)
	var f := FileAccess.open(a[0] + "/actors_raw.bin", FileAccess.READ)
	var n := f.get_32()
	for i in n:
		var id := f.get_32(); var base := f.get_32()
		var def := f.get_buffer(f.get_32()); var pose := f.get_buffer(f.get_32())
		if id != target: continue
		var actor: Node3D = ab.build(def, 0, base)[1]
		ActorBuilder.apply_pose(actor, pose, 0)
		var sk: Skeleton3D = actor.get_node("Skeleton3D")
		var at_rest := []; var animated := []
		for bn in rest_local:
			var bi := sk.find_bone(bn); var pi := sk.find_bone(parent_of[bn])
			if bi < 0 or pi < 0: continue
			var loc := sk.get_bone_pose(pi).affine_inverse() * sk.get_bone_pose(bi)
			var r: Transform3D = rest_local[bn]
			var d := (loc.basis.x - r.basis.x).length() + (loc.basis.y - r.basis.y).length() + (loc.basis.z - r.basis.z).length()
			if d < 0.01: at_rest.append(bn)
			elif bn.contains("Finger") or bn.contains("Thumb") or bn.contains("Hand") or bn.contains("Forearm") or bn.contains("UpperArm"): animated.append("%s(%.2f)" % [bn, d])
		var fingers := at_rest.filter(func(x): return x.contains("Finger") or x.contains("Thumb"))
		print("fingers/thumbs AT REST: ", fingers.size(), " ", fingers)
		print("animated arm/hand bones: ", animated)
	quit()

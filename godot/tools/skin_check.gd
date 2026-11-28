extends SceneTree
## Bind-pose check: skinned vertices must land where the unskinned mesh sits in the file.
## Prints the mean error (m) for candidate formulas per skinned mesh.
func _world(n: Node, root: Node) -> Transform3D:
	var t := Transform3D.IDENTITY
	while n != null and n != root:
		if n is Node3D: t = (n as Node3D).transform * t
		n = n.get_parent()
	return t

func _init() -> void:
	var nif := NifLoader.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	for path in OS.get_cmdline_user_args():
		var root := nif.instantiate_model(path, true)
		var byname := {}
		for c in root.find_children("*", "Node3D", true, false): if not byname.has(String(c.name)): byname[String(c.name)] = c
		for mi: MeshInstance3D in root.find_children("*", "MeshInstance3D", true, false):
			if mi.skin == null: continue
			var arr := mi.mesh.surface_get_arrays(0)
			var vs: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
			var bs: PackedInt32Array = arr[Mesh.ARRAY_BONES]; var ws: PackedFloat32Array = arr[Mesh.ARRAY_WEIGHTS]
			var st: Transform3D = mi.skin.get_meta("skin_transform")
			var bw := []; var missing := 0
			for b in mi.skin.get_bind_count():
				var bn := String(mi.skin.get_bind_name(b)).validate_node_name()
				if byname.has(bn): bw.append(_world(byname[bn], root))
				else: bw.append(Transform3D.IDENTITY); missing += 1
			var mw := _world(mi, root)
			var e := [0.0, 0.0, 0.0, 0.0]; var n := 0
			for v in range(0, vs.size(), maxi(1, vs.size() / 400)):
				var tgt := mw * vs[v]
				var c := [Vector3.ZERO, Vector3.ZERO, Vector3.ZERO, Vector3.ZERO]
				for k in 4:
					var w := ws[v * 4 + k]
					if w <= 0.0: continue
					var bi := bs[v * 4 + k]
					var bind := mi.skin.get_bind_pose(bi)
					c[0] += (bw[bi] * bind * vs[v]) * w
					c[1] += (bw[bi] * bind * st * vs[v]) * w
					c[2] += (bw[bi] * st * bind * vs[v]) * w
					c[3] += (bw[bi] * bind * st.affine_inverse() * vs[v]) * w
				for k in 4: e[k] += (c[k] - tgt).length()
				n += 1
			print(path.get_file(), " | ", mi.name, " bones=", mi.skin.get_bind_count(), " missing=", missing, " st_ident=", st.is_equal_approx(Transform3D.IDENTITY),
				" err: bind=%.4f bind*st=%.4f st*bind=%.4f bind*inv(st)=%.4f" % [e[0] / n, e[1] / n, e[2] / n, e[3] / n])
		root.free()
	quit()

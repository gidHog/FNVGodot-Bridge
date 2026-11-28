extends SceneTree
## Vertex -> dominant bone plausibility: a vertex must lie near the bone it mostly follows.
## Scrambled weights (wrong vertex order) show up as large distances.
func _init() -> void:
	var nif := NifLoader.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	for path in OS.get_cmdline_user_args():
		var m := nif.instantiate_model(path, true)
		for mi: MeshInstance3D in m.find_children("*", "MeshInstance3D", true, false):
			if mi.skin == null: continue
			var a := mi.mesh.surface_get_arrays(0)
			var vs: PackedVector3Array = a[Mesh.ARRAY_VERTEX]; var bs: PackedInt32Array = a[Mesh.ARRAY_BONES]; var ws: PackedFloat32Array = a[Mesh.ARRAY_WEIGHTS]
			var far := 0; var worst := 0.0; var sum := 0.0
			for v in vs.size():
				var best := 0
				for k in 4: if ws[v * 4 + k] > ws[v * 4 + best]: best = k
				var bone_pos := mi.skin.get_bind_pose(bs[v * 4 + best]).affine_inverse().origin   # bone origin in mesh space
				var d := vs[v].distance_to(bone_pos)
				sum += d; worst = maxf(worst, d)
				if d > 0.25: far += 1
			print(path.get_file(), " | ", mi.name, " verts ", vs.size(), " mean dist to dominant bone %.3fm, worst %.3fm, >25cm: %d" % [sum / vs.size(), worst, far])
		m.free()
	quit()

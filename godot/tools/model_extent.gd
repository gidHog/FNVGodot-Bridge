extends SceneTree
## Vertex extents of a NIF in its own (game-unit, Z-up) coordinates, root transform zeroed like
## the actor builder does. Args: <model path>
func _init() -> void:
	var nif := NifLoader.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	var path := OS.get_cmdline_user_args()[0]
	var root := nif.instantiate_model(path)
	if root == null: print("not found"); quit(); return
	var S := FNVSpace.UNITS_TO_METERS
	var lo := Vector3(1e9, 1e9, 1e9); var hi := -lo
	for mi: MeshInstance3D in root.find_children("*", "MeshInstance3D", true, false):
		var xf := LandBuilder._rel_xf(root, mi)
		var v: PackedVector3Array = mi.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
		var mlo := Vector3(1e9, 1e9, 1e9); var mhi := -mlo
		for p in v:
			var w: Vector3 = xf * p
			var g := Vector3(w.x / S, -w.z / S, w.y / S)   # back to game axes (x, y, z-up)
			mlo = mlo.min(g); mhi = mhi.max(g)
		lo = lo.min(mlo); hi = hi.max(mhi)
		print("  %-24s x %.1f..%.1f  y %.1f..%.1f  z %.1f..%.1f" % [mi.name, mlo.x, mhi.x, mlo.y, mhi.y, mlo.z, mhi.z])
	print("model x %.1f..%.1f  y %.1f..%.1f  z %.1f..%.1f (game units)" % [lo.x, hi.x, lo.y, hi.y, lo.z, hi.z])
	root.free()
	quit()

extends SceneTree
func _init() -> void:
	var nif := NifLoader.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	var n := nif.instantiate_model("meshes/landscape/lod/wastelandnv/wastelandnv.level4.x-20.y0.nif", true)
	for mi: MeshInstance3D in n.find_children("*", "MeshInstance3D", true, false):
		var a := mi.mesh.surface_get_arrays(0)
		var v: PackedVector3Array = a[Mesh.ARRAY_VERTEX]; var uv: PackedVector2Array = a[Mesh.ARRAY_TEX_UV]
		var xf := mi.global_transform if mi.is_inside_tree() else mi.transform
		var p := n
		var w := Transform3D.IDENTITY
		var cur: Node = mi
		while cur != null:
			if cur is Node3D: w = (cur as Node3D).transform * w
			cur = cur.get_parent()
		# least squares: uv = A * (x, z) + c   (godot units)
		var sxx := 0.0; var sxz := 0.0; var szz := 0.0; var sx := 0.0; var sz := 0.0
		var sux := 0.0; var suz := 0.0; var su := 0.0; var svx := 0.0; var svz := 0.0; var sv := 0.0
		var m := float(v.size())
		for i in v.size():
			var g := w * v[i] / FNVSpace.UNITS_TO_METERS
			var x := g.x; var z := g.z
			sxx += x * x; sxz += x * z; szz += z * z; sx += x; sz += z
			sux += uv[i].x * x; suz += uv[i].x * z; su += uv[i].x
			svx += uv[i].y * x; svz += uv[i].y * z; sv += uv[i].y
		var M := Basis(Vector3(sxx, sxz, sx), Vector3(sxz, szz, sz), Vector3(sx, sz, m))
		var inv := M.inverse()
		print("u coeffs (x,z,c): ", inv * Vector3(sux, suz, su))
		print("v coeffs (x,z,c): ", inv * Vector3(svx, svz, sv))
		print("verts ", v.size())
	quit()

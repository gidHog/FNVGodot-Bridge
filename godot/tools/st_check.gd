extends SceneTree
## Does SurfaceTool (create_from_arrays + generate_tangents + commit) keep bones/weights per vertex?
func _init() -> void:
	var nv := 300
	var arrays := []; arrays.resize(Mesh.ARRAY_MAX)
	var v := PackedVector3Array(); var n := PackedVector3Array(); var uv := PackedVector2Array()
	var b := PackedInt32Array(); var w := PackedFloat32Array(); var idx := PackedInt32Array()
	for i in nv:
		v.append(Vector3(i, i % 7, i % 13)); n.append(Vector3.UP); uv.append(Vector2(i * 0.01, i * 0.02))
		b.append_array([i % 50, (i + 1) % 50, (i + 2) % 50, (i + 3) % 50]); w.append_array([0.4, 0.3, 0.2, 0.1])
	for i in range(0, nv - 2, 3): idx.append_array([i, i + 1, i + 2])
	arrays[Mesh.ARRAY_VERTEX] = v; arrays[Mesh.ARRAY_NORMAL] = n; arrays[Mesh.ARRAY_TEX_UV] = uv
	arrays[Mesh.ARRAY_BONES] = b; arrays[Mesh.ARRAY_WEIGHTS] = w; arrays[Mesh.ARRAY_INDEX] = idx
	var st := SurfaceTool.new(); st.create_from_arrays(arrays); st.generate_tangents()
	var out := st.commit_to_arrays()
	var ov: PackedVector3Array = out[Mesh.ARRAY_VERTEX]; var ob: PackedInt32Array = out[Mesh.ARRAY_BONES]; var ow: PackedFloat32Array = out[Mesh.ARRAY_WEIGHTS]
	var bad := 0
	for i in ov.size():
		var src := int(ov[i].x)
		for k in 4:
			if ob[i * 4 + k] != b[src * 4 + k] or absf(ow[i * 4 + k] - w[src * 4 + k]) > 0.01: bad += 1; break
	print("verts in ", nv, " out ", ov.size(), " bones/w size ", ob.size(), "/", ow.size(), " mismatched verts ", bad)
	quit()

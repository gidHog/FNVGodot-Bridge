extends SceneTree
func _init() -> void:
	var nif := NifLoader.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	var n := nif.instantiate_model("meshes/architecture/goodsprings/nv_prospectorsaloon.nif", true)
	for mi: MeshInstance3D in n.find_children("*", "MeshInstance3D", true, false):
		var am := mi.mesh as ArrayMesh
		var im := ImporterMesh.new()
		for si in am.get_surface_count():
			im.add_surface(am.surface_get_primitive_type(si), am.surface_get_arrays(si), [], {}, am.surface_get_material(si), am.surface_get_name(si), am.surface_get_format(si))
		var t := Time.get_ticks_msec()
		im.generate_lods(25.0, 60.0, [])
		var out := im.get_mesh()
		var lods := []
		for si in im.get_surface_count():
			lods.append(im.get_surface_lod_count(si))
		print(mi.name, " verts ", (am.surface_get_arrays(0)[Mesh.ARRAY_VERTEX] as PackedVector3Array).size(), " lods per surface ", lods, " ms ", Time.get_ticks_msec() - t, " mat kept ", out.surface_get_material(0) != null)
	quit()

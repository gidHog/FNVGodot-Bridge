extends SceneTree
func _init():
	var vfs := FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data")
	var nif := NifLoader.new(vfs)
	var n := nif.instantiate_model("clutter/jukebox/jukeboxDirtyNV.nif")
	for mi: MeshInstance3D in n.find_children("*", "MeshInstance3D", true, false):
		var m = mi.mesh.surface_get_material(0)
		if m is ShaderMaterial and m.get_shader_parameter("uv_scroll") != Vector2.ZERO and m.get_shader_parameter("uv_scroll") != null:
			print(mi.name, " scroll ", m.get_shader_parameter("uv_scroll"))
	print("standard scroll materials: ", nif.scroll_materials.map(func(x): return x[1]))
	quit()

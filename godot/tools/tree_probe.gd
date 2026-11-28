extends SceneTree
func _init() -> void:
	var nif := NifLoader.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	for path in OS.get_cmdline_user_args():
		var n := nif.instantiate_model(path)
		for mi: MeshInstance3D in n.find_children("*", "MeshInstance3D", true, false):
			print(path.get_file(), " | ", n.get_path_to(mi), " skinned=", mi.has_meta("fnv_skinned"), " pos=", mi.transform.origin)
		n.free()
	quit()

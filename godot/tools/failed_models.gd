extends SceneTree
## Lists model paths from a file that fail to instantiate or produce no visible meshes.
func _init():
	var vfs := FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data")
	var nif := NifLoader.new(vfs)
	for path in FileAccess.get_file_as_string(OS.get_cmdline_user_args()[0]).split("\n"):
		path = path.strip_edges()
		if path == "": continue
		var n := nif.instantiate_model(path)
		if n == null:
			print("NULL   ", path, "  exists=", vfs.exists("meshes\\" + path))
			continue
		var meshes := n.find_children("*", "MeshInstance3D", true, false)
		if meshes.is_empty(): print("EMPTY  ", path)
		n.free()
	quit()

extends SceneTree
func _init():
	var vfs := FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data")
	var nif := NifLoader.new(vfs)
	var n := nif.instantiate_model(OS.get_cmdline_user_args()[0])
	for c: Node3D in n.find_children("*", "Node3D", true, false):
		print(c.name, " local det=", snappedf(c.transform.basis.determinant(), 0.001), " pos=", c.transform.origin)
	quit()

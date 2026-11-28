extends SceneTree
func _init() -> void:
	var fs := FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data")
	var pat := OS.get_cmdline_user_args()[0]
	for a in fs.archives:
		for k in a.entries:
			if String(k).match(pat): print(k)
	quit()

extends SceneTree
func _init() -> void:
	var fs := FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data")
	var pat := OS.get_cmdline_user_args()[0]
	var n := 0
	for a in fs.archives:
		for k in a.entries:
			if String(k).match(pat):
				n += 1
				if n <= 8: print(k, "  [", a.path.get_file() if "path" in a else "", "]")
	print("count ", n)
	quit()

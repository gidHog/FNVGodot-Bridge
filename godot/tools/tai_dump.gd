extends SceneTree
## Lists texture-atlas index files (.tai) and prints the first lines of each.
func _init() -> void:
	var vfs := FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data")
	var found := 0
	for a in vfs.archives:
		for k in a.entries:
			if k.ends_with(".tai"):
				found += 1
				var t := vfs.read(k).get_string_from_ascii()
				print("== ", k, "  lines ", t.split("\n").size())
				for l in t.split("\n").slice(4, 10): print("   ", l)
	print("found ", found)
	quit()

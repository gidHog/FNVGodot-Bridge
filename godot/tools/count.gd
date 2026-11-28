extends SceneTree
func _init():
	var vfs := FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data")
	var counts := {}
	var sample := {}
	for a in vfs.archives:
		for k in a.entries:
			if "lod" + char(92) + "wastelandnv" + char(92) in k:
				var pat: String = k.get_base_dir() + " " + k.get_extension() + " " + k.get_file().split(".")[1] if k.get_file().split(".").size() > 2 else k.get_base_dir()
				counts[pat] = counts.get(pat, 0) + 1
				sample[pat] = k
	for p in counts: print(counts[p], "  ", p, "   e.g. ", sample[p])
	quit()

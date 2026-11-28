extends SceneTree
func _init() -> void:
	var vfs := FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data")
	var esm := EsmIndex.new(vfs)
	esm._build()
	var ws := 0xDA726   # WastelandNV
	var total := 0; var wet := 0; var sample := []
	for k in esm._cell_water.keys():
		if not String(k).begins_with(str(ws) + ":"): continue
		total += 1
		var parts := String(k).split(":")
		var w := esm.cell_water(ws, int(parts[1]), int(parts[2]))
		if not w.is_empty():
			wet += 1
			if sample.size() < 3: sample.append([k, w])
	print("WastelandNV cells %d, with water %d, WATR %d" % [total, wet, esm._watr.size()])
	for s in sample:
		var tex := esm.water_noise_texture(int(s[1].type))
		print("  ", s, " noise=", tex, " exists=", vfs.read(NifLoader._tex_path(tex)).size() > 0 if tex != "" else false)
	quit()

extends SceneTree
## Prints the distant-land source worldspace for the given worldspace ids (hex).
func _init() -> void:
	var esm := EsmIndex.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data")); esm._build()
	for a in OS.get_cmdline_user_args():
		var ws := a.hex_to_int()
		var src := esm.lod_source_ws(ws)
		print("%08X %s -> %08X %s" % [ws, esm.worldspace_edid(ws), src, esm.worldspace_edid(src)])
	quit()

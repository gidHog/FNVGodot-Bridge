extends SceneTree
## Lists worldspaces that have landscape: id, editor id, number of LAND records.
func _init() -> void:
	var esm := EsmIndex.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data")); esm._build()
	for ws in esm._wrld.keys():
		var b := esm.land_bounds(ws)
		if b.size != Vector2i.ZERO: print("%08X %s bounds %s" % [ws, esm.worldspace_edid(ws), b])
	quit()

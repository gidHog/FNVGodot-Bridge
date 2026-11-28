extends SceneTree
## Interior index check: counts, and one cell's contents. Args: [edid substring]
func _init() -> void:
	var esm := EsmIndex.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	esm.index_interiors = true
	var t0 := Time.get_ticks_msec()
	esm._build()
	var cells := esm.interior_cells()
	print("interiors: %d cells with objects, index %.1f s" % [cells.size(), (Time.get_ticks_msec() - t0) / 1000.0])
	var key := OS.get_cmdline_user_args()[0].to_lower() if OS.get_cmdline_user_args().size() > 0 else "saloon"
	for c in cells:
		var e := esm.interior_edid(c)
		if not e.to_lower().contains(key): continue
		var refs: Dictionary = esm._int_refs[c]
		var lights := 0
		for r in refs.values(): if not esm.light_data(r[0]).is_empty(): lights += 1
		print("%08X %s: %d objects, %d lights, lighting %s" % [c, e, refs.size(), lights, esm.interior_lighting(c)])
	quit()

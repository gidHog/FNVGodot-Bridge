extends SceneTree
func _init() -> void:
	var esm := EsmIndex.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	var t := Time.get_ticks_msec()
	esm._build()
	print("index ms ", Time.get_ticks_msec() - t, " cells with land: ", esm._cell_land.size())
	var ws := 0xDA726
	print("bounds ", esm.land_bounds(ws), " edid ", esm.worldspace_edid(ws))
	var id := esm.land_at(ws, -17, 1)
	var g := esm.land_grid(id)
	var h: PackedFloat32Array = g.get("h", PackedFloat32Array())
	var mn := 1e9; var mx := -1e9
	for v in h: mn = minf(mn, v); mx = maxf(mx, v)
	print("cell -17,2 land ", "%X" % id, " h min/max ", mn, " ", mx, " at local (-69220+69632, 8486-8192)=", h[int(round((4906.0 - 4096.0) / 128.0)) * 33 + int(round((-69220.0 + 69632.0) / 128.0))], " base ", g.get("base"))
	quit()

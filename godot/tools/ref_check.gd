extends SceneTree
func _init() -> void:
	var esm := EsmIndex.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	var t := Time.get_ticks_msec(); esm._build()
	var n := 0; var vwd := 0
	for k in esm._cell_refs:
		var e: Array = esm._cell_refs[k]; n += (e[0] as PackedInt32Array).size()
		var xf: PackedFloat32Array = e[1]
		for i in range(7, xf.size(), 8): if xf[i] > 0.0: vwd += 1
	print("index ms ", Time.get_ticks_msec() - t, " bases ", esm._bases.size(), " cells with refs ", esm._cell_refs.size(), " refs ", n, " vwd ", vwd)
	var c := esm.cell_refs(0xDA726, -17, 1)
	if not c.is_empty():
		for i in mini(5, (c[0] as PackedInt32Array).size()): print("  ", esm.base_model(c[0][i]), " ", (c[1] as PackedFloat32Array).slice(i * 8, i * 8 + 8))
	quit()

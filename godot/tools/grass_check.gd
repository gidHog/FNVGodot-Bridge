extends SceneTree
func _init() -> void:
	var data := OS.get_environment("FNV_DATA")
	if data == "": data = "C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"
	var esm := EsmIndex.new(FNVFileSystem.new(data))
	esm._build()
	var layers_total := 0; var with_grass := 0; var models := {}
	var n := 0
	for land_id in esm._land.keys():
		n += 1
		if n > 3000: break
		for q in esm.land_layers(land_id):
			for L in q:
				layers_total += 1
				if not L.grass.is_empty():
					with_grass += 1
					for g in L.grass: models[g[0]] = models.get(g[0], 0) + 1
	print("layers %d with grass %d, distinct grass models %d, GRAS records %d" % [layers_total, with_grass, models.size(), esm._gras.size()])
	var ks := models.keys(); ks.sort_custom(func(a, b): return models[a] > models[b])
	for k in ks.slice(0, 6): print("  ", k, "  x", models[k])
	quit()

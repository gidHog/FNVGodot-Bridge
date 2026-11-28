extends SceneTree
## Influences per vertex in a model's NiSkinData (before our top-4 cut).
func _init() -> void:
	var nif := NifLoader.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	for path in OS.get_cmdline_user_args():
		nif.instantiate_model(path, true)
		for bi in nif._block_types.size():
			if nif._type_of(bi) != "NiSkinData": continue
			var sd: Dictionary = nif._block(bi)
			var per := {}; var lost := {}
			var nv := 0
			for b in sd.weights.size():
				var wl: PackedFloat32Array = sd.weights[b]
				for k in range(0, wl.size(), 2):
					var v := int(wl[k]); nv = maxi(nv, v + 1)
					if not per.has(v): per[v] = []
					per[v].append(wl[k + 1])
			var hist := {}; var max_lost := 0.0
			for v in per:
				var ws: Array = per[v]; ws.sort(); ws.reverse()
				hist[ws.size()] = int(hist.get(ws.size(), 0)) + 1
				var l := 0.0
				for i in range(4, ws.size()): l += ws[i]
				max_lost = maxf(max_lost, l)
			print(path.get_file(), " skin ", bi, " verts ", nv, " influences/vertex histogram ", hist, " max weight lost by top-4: ", snappedf(max_lost, 0.001))
	quit()

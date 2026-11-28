extends SceneTree
func _init():
	var vfs := FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data")
	var e := EsmIndex.new(vfs)
	var t0 := Time.get_ticks_msec()
	e._build()
	print("ms ", Time.get_ticks_msec() - t0)
	var ids := e._land.keys().slice(5000, 5003)
	var n_with := 0
	for id in e._land.keys().slice(0, 400):
		var types := EsmIndex._fields(e._land[id]).map(func(f): return f[0])
		if "ATXT" in types: n_with += 1
	print("records with ATXT in first 400: ", n_with, " sample fields: ", EsmIndex._fields(e._land[ids[0]]).map(func(f): return f[0]))
	for id in ids:
		var q := e.land_layers(id)
		print("%08X" % id, " quad layers ", q.map(func(x): return x.map(func(l): return [l.tex, snappedf(l.alpha.reduce(func(a, b): return max(a, b), 0.0), 0.01)])))
	quit()

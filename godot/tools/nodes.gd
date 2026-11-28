extends SceneTree
func _init():
	var vfs := FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data")
	var nif := NifLoader.new(vfs)
	var key := "meshes/" + OS.get_cmdline_user_args()[0]
	nif._parse(vfs.read(key), key)
	for i in nif._block_types.size():
		var d := nif._block(i)
		if d.has("transform"):
			print(i, " ", d.type, " '", d.name, "' origin=", d.transform.origin, " basis=", d.transform.basis, " flags=", d.flags)
		if d.has("verts") and not d.verts.is_empty():
			var mn := Vector3.INF; var mx := -Vector3.INF
			for v in d.verts: mn = mn.min(v); mx = mx.max(v)
			print(i, " data bounds ", mn, " .. ", mx)
	quit()

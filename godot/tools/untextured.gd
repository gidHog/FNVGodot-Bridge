extends SceneTree
## Lists meshes whose material ended up without an albedo texture, with their property types.
func _init():
	var vfs := FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data")
	var nif := NifLoader.new(vfs)
	var list := FileAccess.get_file_as_string(OS.get_cmdline_user_args()[0]).split("\n")
	var reasons := {}
	for path in list:
		if path == "": continue
		var key := "meshes/" + path
		var bytes := vfs.read(key)
		if bytes.is_empty(): continue
		nif._parse(bytes, key)
		for i in nif._block_types.size():
			var d := nif._block(i)
			if not (d.has("data") and d.has("properties")): continue
			var info := nif._material_info(d.properties)
			if info.get("diffuse", "") != "" and nif.get_texture(info.diffuse) != null: continue
			var types := []
			for p in d.properties: types.append(nif._block(p).get("type", "?"))
			var why := "no diffuse in props" if info.get("diffuse", "") == "" else "texture missing: " + str(info.diffuse)
			var k := why + " | " + str(types)
			if not reasons.has(k): reasons[k] = []
			reasons[k].append(path)
	for k in reasons: print(reasons[k].size(), "x  ", k, "   e.g. ", reasons[k].slice(0, 3))
	quit()

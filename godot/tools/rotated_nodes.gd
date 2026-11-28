extends SceneTree
## Lists NIF nodes/shapes (from a path list file) whose own rotation is not identity, with their
## translation — the cases where a transposed rotation convention would move geometry.
func _init():
	var vfs := FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data")
	var nif := NifLoader.new(vfs)
	var seen := {}
	for path in FileAccess.get_file_as_string(OS.get_cmdline_user_args()[0]).split("\n"):
		path = path.strip_edges()
		if path == "" or seen.has(path.to_lower()): continue
		seen[path.to_lower()] = true
		var key := "meshes\\" + path
		var bytes := vfs.read(key)
		if bytes.is_empty(): continue
		nif._parse(bytes, key)
		for i in nif._block_types.size():
			var d := nif._block(i)
			if not d.has("transform"): continue
			var t: Transform3D = d.transform
			if t.basis.is_equal_approx(Basis.IDENTITY): continue
			var rot_deg := t.basis.get_euler() * 180.0 / PI
			print("%s | %s '%s' rot=%s pos=%s" % [path, d.type, d.name, rot_deg.round(), t.origin])
	quit()

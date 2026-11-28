extends SceneTree
## Prints block types and per-geometry property info for NIFs.
## godot --headless --path godot -s res://tools/nifinfo.gd -- <meshes path> ...

func _init() -> void:
	var data := OS.get_environment("FNV_DATA")
	if data == "": data = "C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"
	var vfs := FNVFileSystem.new(data)
	var nif := NifLoader.new(vfs)
	for p in OS.get_cmdline_user_args():
		var key := FNVFileSystem.normalize(p)
		if not key.begins_with("meshes\\"): key = "meshes\\" + key
		var bytes := vfs.read(key)
		if bytes.is_empty():
			print("missing ", key); continue
		nif._parse(bytes, key)
		print("== ", key, "  bsver ", nif._bsver)
		var counts := {}
		for i in nif._block_types.size():
			var t := nif._type_of(i)
			counts[t] = counts.get(t, 0) + 1
		print("  blocks: ", counts)
		for i in nif._block_types.size():
			var d := nif._block(i)
			if d.has("data") and d.has("properties"):
				var props := []
				for pi in d.properties:
					var pd := nif._block(pi)
					var info: String = pd.get("type", "?")
					for k in ["shader_type", "sf1", "sf2", "flags", "threshold", "file", "alpha", "emissive"]:
						if pd.has(k): info += " %s=%s" % [k, pd[k]]
					if pd.has("texture_set"):
						info += " tex=" + str(nif._block(pd.texture_set).get("textures", []))
					props.append(info)
				print("  geom '%s' %s props: %s" % [d.name, d.type, props])
	quit()

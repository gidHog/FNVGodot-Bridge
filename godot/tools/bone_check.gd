extends SceneTree
## Lists skin bone names of meshes that a skeleton NIF doesn't contain. Args: skeleton, meshes...
func _init() -> void:
	var a := OS.get_cmdline_user_args()
	var nif := NifLoader.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	var sk := nif.instantiate_model(a[0], true)
	var names := {}
	for c in sk.find_children("*", "Node3D", true, false): names[String(c.name)] = true
	print(a[0].get_file(), ": ", names.size(), " nodes")
	for i in range(1, a.size()):
		var m := nif.instantiate_model(a[i], true)
		var miss := {}
		for mi: MeshInstance3D in m.find_children("*", "MeshInstance3D", true, false):
			if mi.skin == null: continue
			for b in mi.skin.get_bind_count():
				var bn := String(mi.skin.get_bind_name(b))
				if not names.has(bn.validate_node_name()) and not names.has(bn): miss[bn] = true
		print("  ", a[i].get_file(), " missing: ", miss.keys())
		m.free()
	quit()

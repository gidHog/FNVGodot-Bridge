extends SceneTree
func _init() -> void:
	var nif := NifLoader.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	for path in OS.get_cmdline_user_args():
		var n := nif.instantiate_model(path, true)
		if n == null: print(path, " null"); continue
		var cnt := 0; var ab := AABB()
		for mi: MeshInstance3D in n.find_children("*", "MeshInstance3D", true, false):
			var a := mi.transform * mi.get_aabb()
			ab = a if cnt == 0 else ab.merge(a); cnt += 1
			if cnt <= 3:
				var m := mi.get_active_material(0)
				var t = m.get_shader_parameter("tex_diffuse") if m is ShaderMaterial else null
				print("  ", mi.name, " ", m.get_meta("fnv_diffuse", "?") if m else "", " tex=", t.get_size() if t else null)
		print(path.get_file(), " meshes=", cnt, " aabb=", ab, " root=", n.position)
		n.free()
	quit()

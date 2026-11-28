extends SceneTree
func _init() -> void:
	var nif := NifLoader.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	for path in OS.get_cmdline_user_args():
		var n := nif.instantiate_model(path)
		for mi: MeshInstance3D in n.find_children("*", "MeshInstance3D", true, false):
			var sm := mi.get_active_material(0) as ShaderMaterial
			var ps := {}
			for u in sm.shader.get_shader_uniform_list():
				var v = sm.get_shader_parameter(u.name)
				if v != null and not (v is Texture): ps[u.name] = v
			print(mi.name, " aabb=", mi.get_aabb(), " custom=", mi.custom_aabb, " gi=", mi.gi_mode, " layers=", mi.layers, " xf=", mi.global_transform if mi.is_inside_tree() else mi.transform, " fmt=", mi.mesh.surface_get_format(0))
			print("   ", ps)
		n.free()
	quit()

extends SceneTree
## Prints each mesh's shadow setting and material for the models given after "--".
func _init() -> void:
	var nif := NifLoader.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	for path in OS.get_cmdline_user_args():
		var n := nif.instantiate_model(path)
		if n == null: print(path, ": null"); continue
		for mi: MeshInstance3D in n.find_children("*", "MeshInstance3D", true, false):
			var m := mi.get_active_material(0)
			var desc := str(m)
			if m is ShaderMaterial: desc = (m as ShaderMaterial).shader.resource_path
			elif m is BaseMaterial3D: desc = "Std transp=%d blend=%d" % [(m as BaseMaterial3D).transparency, (m as BaseMaterial3D).blend_mode]
			print(path, " | ", mi.name, " cast=", mi.cast_shadow, " vis=", mi.visible, " ", desc, " meta=", m.get_meta_list() if m else [])
		n.free()
	quit()

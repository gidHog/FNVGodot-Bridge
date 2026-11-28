extends SceneTree
## Alpha-test settings of each mesh material in a model. Args: <model>
func _init() -> void:
	var nif := NifLoader.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	var root := nif.instantiate_model(OS.get_cmdline_user_args()[0])
	for mi: MeshInstance3D in root.find_children("*", "MeshInstance3D", true, false):
		var m := mi.get_active_material(0)
		if m is ShaderMaterial:
			var sm := m as ShaderMaterial
			print(mi.name, " ", sm.shader.resource_path.get_file(), " cutoff=", sm.get_shader_parameter("alpha_cutoff"), " alpha_mult=", sm.get_shader_parameter("alpha_mult"), " tint=", sm.get_shader_parameter("albedo_tint"), " wind=", sm.get_shader_parameter("wind_amount"))
	root.free()
	quit()

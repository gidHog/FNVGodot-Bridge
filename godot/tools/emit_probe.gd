extends SceneTree
## Prints each mesh's glow / external-emittance / window-light material settings. Args: <model>
func _init() -> void:
	var nif := NifLoader.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	var root := nif.instantiate_model(OS.get_cmdline_user_args()[0])
	if root == null: print("not found"); quit(); return
	for mi: MeshInstance3D in root.find_children("*", "MeshInstance3D", true, false):
		var m := mi.get_active_material(0)
		if m is ShaderMaterial:
			var sm := m as ShaderMaterial
			print("%s shader=%s has_glow=%s use_emittance=%s window_light=%s" % [mi.name, sm.shader.resource_path.get_file(),
				sm.get_shader_parameter("has_glow"), sm.get_shader_parameter("use_emittance"), sm.get_shader_parameter("window_light")], " soft=", sm.get_shader_parameter("soft_fade_m"), " emit_mult=", sm.get_shader_parameter("emit_mult"), " falloff=", sm.get_shader_parameter("use_falloff"), sm.get_shader_parameter("falloff"), " vcol=", sm.get_shader_parameter("use_vertex_color"), " tint=", sm.get_shader_parameter("tint"), " day_fade=", sm.get_shader_parameter("day_fade"), " emissive=", sm.get_shader_parameter("emissive_color"), " x", sm.get_shader_parameter("emissive_mult"))
		else:
			print(mi.name, " ", m)
	root.free()
	quit()

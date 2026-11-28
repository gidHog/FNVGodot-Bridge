extends SceneTree
## Checks the material upgrade on one model: texture size/format and attached height/roughness. Args: <model>
func _init() -> void:
	var nif := NifLoader.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	var root := nif.instantiate_model(OS.get_cmdline_user_args()[0])
	for mi: MeshInstance3D in root.find_children("*", "MeshInstance3D", true, false):
		var m := mi.get_active_material(0)
		if not (m is ShaderMaterial): continue
		var sm := m as ShaderMaterial
		var t: Texture2D = sm.get_shader_parameter("tex_diffuse")
		var img := t.get_image() if t else null
		print(mi.name, " diffuse ", t.get_size() if t else "-", " fmt ", img.get_format() if img else -1, " mips ", img.has_mipmaps() if img else false,
			" height ", sm.get_shader_parameter("has_height"), " rough ", sm.get_shader_parameter("has_roughness"))
	root.free()
	quit()

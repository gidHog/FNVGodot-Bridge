extends SceneTree
func _init() -> void:
	var nif := NifLoader.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	var n := nif.instantiate_model("meshes/PipBoy3000/PipBoyArm.NIF")
	for mi: MeshInstance3D in n.find_children("*", "MeshInstance3D", true, false):
		var nm := String(mi.name).to_lower()
		if not (nm.contains("light") or nm.contains("screen") or nm.contains("glare")): continue
		var arr := mi.mesh.surface_get_arrays(0)
		var cols = arr[Mesh.ARRAY_COLOR]
		var amin := 9.0; var amax := -1.0; var cmax := 0.0
		if cols: for c in cols: amin = minf(amin, c.a); amax = maxf(amax, c.a); cmax = maxf(cmax, c.g)
		var m := mi.get_active_material(0)
		var ps := {}
		if m is ShaderMaterial:
			for u in m.shader.get_shader_uniform_list():
				var v = m.get_shader_parameter(u.name)
				if v != null and not (v is Texture): ps[u.name] = v
		print(mi.name, " colors=", cols != null, " a=[", amin, ",", amax, "] gmax=", cmax, " shader=", m.shader.resource_path if m is ShaderMaterial else m, "\n   ", ps)
	n.free(); quit()

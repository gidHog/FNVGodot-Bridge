extends SceneTree
## Compiles every renderer shader; a shader that fails to compile exposes no parameters.
func _init():
	var bad := 0
	for f in DirAccess.get_files_at("res://shaders"):
		if not f.ends_with(".gdshader"): continue
		var s := load("res://shaders/" + f) as Shader
		var n := s.get_shader_uniform_list().size() if s else -1
		print("%-28s %s" % [f, ("uniforms %d" % n) if n > 0 else "FAILED"])
		if n <= 0: bad += 1
	print("shaders failing: ", bad)
	quit()

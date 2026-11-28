extends SceneTree
func _init() -> void:
	var vfs := FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data")
	var esm := EsmIndex.new(vfs); esm._build(); esm.ready = true
	var ab := ActorBuilder.new(NifLoader.new(vfs)); ab.esm = esm
	var t := Time.get_ticks_msec()
	print("Rake -> ", ab.anim_object_model("Rake"), "  (", Time.get_ticks_msec() - t, " ms, ", ActorBuilder._anio_by_mesh.size(), " meshes)")
	quit()

extends SceneTree
func _init() -> void:
	var vfs := FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data")
	for p in ["textures/fonts/monofonto_large_0_lod_a.tex", "textures/fonts/monofonto_large_0_lod_a.dds", "textures/fonts/glow_monofonto_large_0_lod_a.tex"]:
		var b: PackedByteArray = vfs.read(p)
		var img := Image.new()
		var err := img.load_dds_from_buffer(b) if b.size() > 0 else -1
		print(p, " bytes=", b.size(), " err=", err, " size=", img.get_size() if err == OK else Vector2i.ZERO, " fmt=", img.get_format() if err == OK else -1)
	quit()

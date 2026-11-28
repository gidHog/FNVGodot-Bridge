extends SceneTree
func _init() -> void:
	var img := Image.create(256, 256, false, Image.FORMAT_RGB8); img.fill(Color(0.3, 0.6, 0.2))
	img.generate_mipmaps(); var e := img.compress(Image.COMPRESS_S3TC, Image.COMPRESS_SOURCE_SRGB)
	var p := ProjectSettings.globalize_path("user://dds_test.dds")
	print("compress ", e, " fmt ", img.get_format(), " save ", img.save_dds(p))
	var back := Image.new(); back.load_dds_from_buffer(FileAccess.get_file_as_bytes(p))
	print("load fmt ", back.get_format() if back else -1, " mips ", back.has_mipmaps() if back else false, " px ", back.get_size() if back else Vector2i.ZERO)
	quit()

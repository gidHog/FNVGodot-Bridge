extends SceneTree
## Format and alpha of a cached texture resource. Args: <user:// path>
func _init() -> void:
	var t: Texture2D = load(OS.get_cmdline_user_args()[0])
	var img := t.get_image()
	print("format ", img.get_format(), " size ", img.get_size())
	if img.is_compressed(): img.decompress()
	var n0 := 0; var n1 := 0
	for y in range(0, img.get_height(), 4):
		for x in range(0, img.get_width(), 4):
			var a := img.get_pixel(x, y).a
			if a < 0.1: n0 += 1
			elif a > 0.9: n1 += 1
	print("alpha: transparent %d opaque %d" % [n0, n1])
	quit()

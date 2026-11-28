extends SceneTree
## Texture format and alpha statistics of a game texture. Args: <texture path>
func _init() -> void:
	var nif := NifLoader.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	var p := OS.get_cmdline_user_args()[0]
	var raw := nif.vfs.read(p)
	if raw.size() > 128: print("DDS fourcc: ", raw.slice(84, 88).get_string_from_ascii(), " flags ", raw.decode_u32(80))
	var t: Texture2D = nif.get_texture(p)
	var img := t.get_image()
	print("format ", img.get_format(), " size ", img.get_size(), " mipmaps ", img.has_mipmaps())
	if img.is_compressed(): img.decompress()
	var n0 := 0; var n1 := 0; var mid := 0
	for y in range(0, img.get_height(), 4):
		for x in range(0, img.get_width(), 4):
			var a := img.get_pixel(x, y).a
			if a < 0.1: n0 += 1
			elif a > 0.9: n1 += 1
			else: mid += 1
	print("alpha: transparent %d opaque %d partial %d" % [n0, n1, mid])
	quit()

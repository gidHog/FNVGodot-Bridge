extends SceneTree
## Saves a game texture's RGB and alpha as PNGs: -- <tex path> <out prefix>
func _init():
	var a := OS.get_cmdline_user_args()
	var vfs := FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data")
	var img := Image.new()
	img.load_dds_from_buffer(vfs.read(a[0]))
	img.decompress()
	img.clear_mipmaps()
	print("size ", img.get_size(), " fmt ", img.get_format())
	var rgb := img.duplicate() as Image
	rgb.convert(Image.FORMAT_RGB8)
	rgb.save_png(a[1] + "_rgb.png")
	var al := Image.create(img.get_width(), img.get_height(), false, Image.FORMAT_L8)
	var sum := 0.0
	for y in img.get_height():
		for x in img.get_width():
			var c := img.get_pixel(x, y)
			al.set_pixel(x, y, Color(c.a, c.a, c.a))
			sum += c.a
	al.save_png(a[1] + "_a.png")
	print("mean alpha ", sum / (img.get_width() * img.get_height()))
	quit()

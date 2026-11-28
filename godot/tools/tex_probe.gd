extends SceneTree
## Prints size/format of a game texture and its UI atlas entry, and saves it as PNG. Args: <texture path> <out.png>
func _init() -> void:
	var a := OS.get_cmdline_user_args()
	var vfs := FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data")
	var nif := NifLoader.new(vfs)
	var t: Texture2D = nif.get_texture(a[0])
	if t == null:
		print("not found: ", a[0])
	else:
		var img := t.get_image()
		if img.is_compressed(): img.decompress()
		print("size ", t.get_size(), " format ", img.get_format(), " mipmaps ", img.has_mipmaps())
		img.save_png(a[1])
	var ui := TileUI.new(nif)
	print("atlas entry: ", ui._atlas_entry(a[0]))
	ui.free()
	quit()

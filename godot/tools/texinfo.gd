extends SceneTree
func _init():
	var vfs := FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data")
	for p in OS.get_cmdline_user_args():
		var b := vfs.read(p)
		print(p, " bytes=", b.size(), " fourcc=", b.slice(84, 88).get_string_from_ascii(), " pfflags=", b.decode_u32(80) if b.size() > 84 else -1, " bpp=", b.decode_u32(88) if b.size() > 92 else -1)
		var img := Image.new()
		print("  load err=", img.load_dds_from_buffer(b), " fmt=", img.get_format(), " size=", img.get_size())
	quit()

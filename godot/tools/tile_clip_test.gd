extends SceneTree
## TileUI clipping check: two list entries, one inside the list's clip rectangle and one below it
## (clip computed like the plugin: item rect intersected with the list rect -> zero height).
## Prints which texts were drawn. Arg: out.png
func _item(kind: int, f: Array, ex: Array, text: String) -> PackedByteArray:
	var b := PackedByteArray([kind, 2, 1, 1])
	b.append_array(PackedFloat32Array(f).to_byte_array())
	b.append_array(PackedByteArray([255, 255, 255, 0]))
	b.append_array(PackedFloat32Array(ex).to_byte_array())
	var t := text.to_ascii_buffer()
	var l := PackedByteArray([0, 0]); l.encode_u16(0, t.size())
	b.append_array(l); b.append_array(t)
	return b

func _init() -> void:
	var nif := NifLoader.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	var ui := TileUI.new(nif); ui.size = Vector2(1707, 960); root.add_child(ui)
	root.size = Vector2i(1707, 960)
	await process_frame
	var items := [
		# inside: item rect (378,160,425,52) within list (346,160,462,365)
		_item(2, [418, 180, 182, 32, 1.0, 10, 0], [-1.0, 0.0, 0.0, 0.0, 378, 160, 425, 52], "INSIDE"),
		# below: item rect (378,732,425,52) -> clip (378,732,425,0)
		_item(2, [418, 752, 125, 32, 1.0, 10, 0], [-1.0, 0.0, 0.0, 0.0, 418, 752, 125, 0], "OUTSIDE"),
	]
	var msg := PackedByteArray(); msg.resize(16)
	msg.encode_u32(0, items.size()); msg.encode_float(4, 1706.7); msg.encode_float(8, 960.0); msg.encode_u32(12, 0)
	for it in items: msg.append_array(it)
	ui.apply(msg, 0)
	for it in ui.items: print("item ", it[11], " clip ", it[16])
	for k in 3: await process_frame
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png(OS.get_cmdline_user_args()[0])
	quit()

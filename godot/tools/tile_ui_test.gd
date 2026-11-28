extends SceneTree
## Renders TileUI with the HUD HP meter + its bracket exactly as the plugin sends them (report
## 2026-11-18T15-42-18), at the given resolution. Args: out.png [glow 0/1]
func _item(kind: int, sys: int, f: Array, glow: bool, ex: Array, text: String) -> PackedByteArray:
	var b := PackedByteArray([kind, 0, 1, sys])
	b.append_array(PackedFloat32Array(f).to_byte_array())
	b.append_array(PackedByteArray([255, 255, 255, 1 if glow else 0]))
	b.append_array(PackedFloat32Array(ex).to_byte_array())
	var t := text.to_ascii_buffer()
	var l := PackedByteArray([0, 0]); l.encode_u16(0, t.size())
	b.append_array(l); b.append_array(t)
	return b

func _init() -> void:
	var a := OS.get_cmdline_user_args()
	var glow := a.size() > 1 and a[1] == "1"
	var vfs := FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data")
	var nif := NifLoader.new(vfs)
	var bg := ColorRect.new(); bg.color = Color(0.15, 0.15, 0.17); bg.size = Vector2(3840, 2160); root.add_child(bg)
	var ui := TileUI.new(nif); ui.size = Vector2(3840, 2160); root.add_child(ui)
	root.size = Vector2i(3840, 2160)
	await process_frame
	var noclip := [-1.0, 0.0, 0.0, 0.0, 0.0, 0.0, -1.0, -1.0]
	var items := [
		_item(1, 1, [60, 844, 296, 20, 1.0, 10, 0], glow, noclip.duplicate(), "Interface\\HUD\\hud_tick_mark.dds"),
		_item(1, 1, [40, 803, 512, 256, 1.0, 11, 0], glow, noclip.duplicate(), "interface\\HUD\\glow_hud_left_seperatorglow.dds"),
	]
	items[0] = _item(1, 1, [60, 844, 296, 20, 1.0, 10, 0], glow, [-1.0, 1.0, 0.0, 0.0, 0.0, 0.0, -1.0, -1.0], "Interface\\HUD\\hud_tick_mark.dds")
	var msg := PackedByteArray(); msg.resize(16)
	msg.encode_u32(0, items.size()); msg.encode_float(4, 1706.7); msg.encode_float(8, 960.0); msg.encode_u32(12, 0)
	for it in items: msg.append_array(it)
	ui.apply(msg, 0)
	for k in 4: await process_frame
	await RenderingServer.frame_post_draw
	var img := root.get_texture().get_image()
	img.get_region(Rect2i(100, 1820, 800, 180)).save_png(a[0])
	quit()

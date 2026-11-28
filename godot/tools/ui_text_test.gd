extends SceneTree
## Renders a few TileUI items (bitmap-font text, atlas icon) to check UI drawing offline.
func _init() -> void:
	var nif := NifLoader.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	var bg := ColorRect.new(); bg.color = Color(0.15, 0.13, 0.1); bg.size = Vector2(960, 540); root.add_child(bg)
	var ui := TileUI.new(nif); root.add_child(ui)
	await process_frame
	ui.size = Vector2(960, 540); ui.ui_size = Vector2(1706.7, 960)
	var amber := Color(1.0, 0.71, 0.26)
	var no_clip := Rect2(0, 0, -1, -1)
	ui.items = [
		[2, 2, 2, 853.0, 500.0, 0.0, 0.0, 1.0, 0.0, 400.0, amber, "E) Open\nDoor to Goodsprings", -1.0, 0.0, 0.0, 0.0, no_clip],
		[2, 1, 1, 80.0, 80.0, 0.0, 0.0, 1.0, 0.0, 0.0, amber, "HP  AP  Glow_Monofonto_Large 1234567890", -1.0, 0.0, 0.0, 0.0, no_clip],
		[2, 3, 1, 80.0, 160.0, 0.0, 0.0, 1.0, 0.0, 0.0, amber, "Font 3 medium: The quick brown fox jumps", -1.0, 0.0, 0.0, 0.0, no_clip],
		[1, 0, 0, 821.0, 380.0, 64.0, 64.0, 1.0, 0.0, 0.0, amber, "Interface\\HUD\\glow_crosshair.dds", -1.0, 0.0, 0.0, 0.0, no_clip],
	]
	ui.queue_redraw()
	var sys := Label.new(); sys.text = "system font (old): E)Open Door to Goodsprings"; sys.position = Vector2(40, 420)
	sys.add_theme_color_override("font_color", amber); root.add_child(sys)
	for k in 6: await process_frame
	root.get_texture().get_image().save_png(OS.get_cmdline_user_args()[0])
	quit()

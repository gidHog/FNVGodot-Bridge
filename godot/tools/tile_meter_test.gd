extends SceneTree
## Draws the HUD HP meter (hud_tick_mark.dds tiled over 296x20) with clip_uv on (top) and off (bottom). Arg: out.png
class Drawer extends Control:
	var tex: Texture2D
	func _draw() -> void:
		draw_rect(Rect2(Vector2.ZERO, size), Color(0.1, 0.1, 0.1))
		var src := Rect2(0, 0, 296, 20)
		draw_texture_rect_region(tex, Rect2(10, 10, 592, 40), src, Color(1, 0.75, 0.2))
		draw_texture_rect_region(tex, Rect2(10, 70, 592, 40), src, Color(1, 0.75, 0.2), false, false)

func _init() -> void:
	var vfs := FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data")
	var nif := NifLoader.new(vfs)
	var d := Drawer.new(); d.tex = nif.get_texture("Interface/HUD/hud_tick_mark.dds")
	d.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
	d.texture_repeat = CanvasItem.TEXTURE_REPEAT_ENABLED
	d.size = Vector2(612, 120)
	root.size = Vector2i(612, 120)
	root.add_child(d)
	await process_frame
	await process_frame
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png(OS.get_cmdline_user_args()[0])
	quit()

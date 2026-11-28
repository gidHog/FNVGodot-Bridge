extends SceneTree
## Crops and scales a PNG. Args: in.png out.png x y w h scale
func _init() -> void:
	var a := OS.get_cmdline_user_args()
	var img := Image.load_from_file(a[0])
	var r := img.get_region(Rect2i(int(a[2]), int(a[3]), int(a[4]), int(a[5])))
	var s := float(a[6])
	r.resize(int(r.get_width() * s), int(r.get_height() * s), Image.INTERPOLATE_NEAREST)
	r.save_png(a[1])
	quit()

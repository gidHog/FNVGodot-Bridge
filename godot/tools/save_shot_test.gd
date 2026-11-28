extends SceneTree
## Writes a test image into a copied .fos and reads it back (SaveShot offline check).
func _init() -> void:
	var a := OS.get_cmdline_user_args()
	var before := SaveShot.texture_for(a[0])
	print("read before: ", before.get_size() if before else "null")
	var img := Image.create(1920, 1080, false, Image.FORMAT_RGBA8); img.fill(Color(1, 0, 0.85))
	var ss := SaveShot.new()
	print("write: ", ss._write(SaveShot.resolve(a[0]), img))
	var after := SaveShot.texture_for(a[0])
	print("read after: ", after.get_size(), " px=", after.get_image().get_pixel(10, 10))
	ss.free()
	quit()

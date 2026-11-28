extends SceneTree
## Copies files from the game's data (BSA or loose) to the given output directory.
func _init() -> void:
	var a := OS.get_cmdline_user_args()
	var fs := FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data")
	for i in range(1, a.size()):
		var b: PackedByteArray = fs.read(a[i])
		if b.is_empty(): print("missing ", a[i]); continue
		var f := FileAccess.open(a[0] + "/" + a[i].get_file(), FileAccess.WRITE); f.store_buffer(b); f.close()
		print("wrote ", a[i].get_file(), " ", b.size())
	quit()

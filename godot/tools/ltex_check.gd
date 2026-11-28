extends SceneTree
func _init() -> void:
	var esm := EsmIndex.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	esm._build()
	print("default ltex 0xA0D: ", esm.ltex_texture(0xA0D))
	quit()

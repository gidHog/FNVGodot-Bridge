extends SceneTree
func _init():
	var vfs := FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data")
	var e := EsmIndex.new(vfs); e._build()
	print("grading WastelandNV: ", e.worldspace_grading(0xDA726), " imgs ", e._imgs.size(), " wrld ", e._wrld.size())
	quit()

extends SceneTree
## Lists the first N placed models whose cache entry is empty (conversion produced nothing). Args: N
func _init() -> void:
	var vfs := FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data")
	var esm := EsmIndex.new(vfs); esm._build()
	var n := int(OS.get_cmdline_user_args()[0]); var i := 0
	for base in esm._bases.keys():
		var m: String = esm.base_model(base)[0]
		if m == "": continue
		i += 1
		if i > n: break
		var f := FileAccess.open(ModelCache.file_of(ModelCache.key_of(m)), FileAccess.READ)
		if f != null and f.get_length() == 0: print("EMPTY ", m, " exists=", vfs.exists(ModelCache.key_of(m)))
	quit()

extends SceneTree
## Dumps the subrecords of a WRLD record (hex id).
func _init() -> void:
	var esm := EsmIndex.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data")); esm._build()
	var ws := OS.get_cmdline_user_args()[0].hex_to_int()
	for fld in esm._fields(esm._wrld[ws]):
		var b: PackedByteArray = fld[1]
		print(fld[0], " ", b.size(), " ", b.slice(0, 16).hex_encode())
	quit()

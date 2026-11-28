extends SceneTree
## Hex-dumps every block of a given type: godot ... -- <meshes path> <BlockType>
func _init():
	var a := OS.get_cmdline_user_args()
	var vfs := FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data")
	var nif := NifLoader.new(vfs)
	var key := "meshes/" + a[0]
	var raw := vfs.read(key)
	nif._parse(raw, key)
	for i in nif._block_types.size():
		if nif._type_of(i) == a[1]:
			var o := nif._block_offsets[i]
			var sz := nif._block_sizes[i]
			print("block ", i, " size ", sz, ": ", raw.slice(o, o + sz).hex_encode())
	quit()

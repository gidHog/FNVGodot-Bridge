extends SceneTree
## Prints nodes of a NIF whose name contains a substring, with their position in game units
## (model space, root zeroed). Args: <model> <substring>
func _init() -> void:
	var nif := NifLoader.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	var a := OS.get_cmdline_user_args()
	var root := nif.instantiate_model(a[0])
	if root == null: print("not found"); quit(); return
	var S := FNVSpace.UNITS_TO_METERS
	var all := root.find_children("*", "Node3D", true, false)
	print("nodes: ", all.size())
	for n in all:
		if a.size() < 2 or String(n.name).to_lower().contains(a[1].to_lower()):
			var w := LandBuilder._rel_xf(root, n).origin
			print("%s at game (%.2f %.2f %.2f)" % [n.name, w.x / S, -w.z / S, w.y / S])
	root.free()
	quit()

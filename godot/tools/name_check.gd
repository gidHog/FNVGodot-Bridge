extends SceneTree
## Checks that geometry names from the game ("NVPoster01:1") map onto the loader's mesh node names.
func _init() -> void:
	var nif := NifLoader.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	var n := nif.instantiate_model("meshes/clutter/signnv/nvposter01.nif")
	var names := []
	for mi: MeshInstance3D in n.find_children("*", "MeshInstance3D", true, false): names.append(String(mi.name))
	print("mesh nodes: ", names)
	for g in ["NVPoster01:0", "NVPoster01:1", "NVPoster01:2"]:
		print(g, " -> ", g.validate_node_name(), " found: ", names.has(g.validate_node_name()))
	n.free()
	quit()

extends SceneTree
func _init():
	var e := Environment.new()
	var out := []
	for p in e.get_property_list():
		var n: String = p.name
		if n.begins_with("sdfgi") or n.begins_with("ssil") or n.contains("gi") or n.begins_with("ssao") or n.contains("hddagi") or n.contains("ray"):
			out.append(n)
	print(", ".join(out))
	print("VoxelGI: ", ClassDB.class_exists("VoxelGI"), "  LightmapGI: ", ClassDB.class_exists("LightmapGI"))
	quit()

extends SceneTree
func _init():
	var vfs := FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data")
	var nif := NifLoader.new(vfs)
	var key := "meshes/clutter/jukebox/jukeboxDirtyNV.nif"
	nif._buf = vfs.read(key)
	nif._parse(nif._buf, key)
	for i in nif._block_types.size():
		var t := nif._type_of(i)
		if t in ["NiTextureTransformController", "NiControllerSequence", "BSShaderPPLightingProperty", "BSShaderNoLightingProperty", "NiTexturingProperty"]:
			var d := nif._block(i)
			print(i, " ", t, " ", {"ctrl": d.get("controller"), "interp": d.get("interp"), "slot": d.get("slot"), "op": d.get("op"), "map": d.get("ctrl_map")})
	quit()

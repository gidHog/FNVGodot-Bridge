extends SceneTree
func _init() -> void:
	var nif := NifLoader.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	var n := nif.instantiate_model(OS.get_cmdline_user_args()[0], true)
	for bi in nif._block_types.size():
		var t := nif._type_of(bi)
		if t in ["NiTextureTransformController", "NiFloatInterpolator", "NiFloatData", "NiTexturingProperty"]:
			var d: Dictionary = nif._block(bi)
			var s := {}
			for k in d: s[k] = d[k] if not (d[k] is PackedFloat32Array) else (d[k] as PackedFloat32Array).slice(0, 12)
			print(bi, " ", t, " ", s)
	quit()

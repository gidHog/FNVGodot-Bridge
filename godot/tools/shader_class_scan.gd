extends SceneTree
## Counts which BSShaderProperty classes occur in NIF files (block type table), per class with examples.
func _init() -> void:
	var vfs := FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data")
	var names := ["BeamShaderProperty", "BoltShaderProperty", "ParticleShaderProperty", "PrecipitationShaderProperty",
		"VolumetricFogShaderProperty", "GeometryDecalShaderProperty", "DistantLODShaderProperty",
		"BSDistantTreeShaderProperty", "WaterShaderProperty", "SkyShaderProperty", "HairShaderProperty",
		"Lighting30ShaderProperty", "TileShaderProperty", "BSShaderLightingProperty"]
	var hits := {}
	var scanned := 0
	for a in vfs.archives:
		for k in a.entries:
			if not (k.begins_with("meshes\\") and k.ends_with(".nif")): continue
			var b: PackedByteArray = vfs.read(k)
			scanned += 1
			var head := b.slice(0, mini(b.size(), 4096)).get_string_from_ascii()
			# block type names live in the header; read it as latin text without stopping at NULs
			var txt := ""
			for i in mini(b.size(), 6000):
				var c := b[i]
				txt += char(c) if c >= 32 and c < 127 else " "
			for n in names:
				if txt.contains(n):
					if not hits.has(n): hits[n] = []
					hits[n].append(k)
	print("scanned ", scanned)
	for n in names:
		var l: Array = hits.get(n, [])
		print("%-30s %5d  %s" % [n, l.size(), ", ".join(l.slice(0, 3))])
	quit()

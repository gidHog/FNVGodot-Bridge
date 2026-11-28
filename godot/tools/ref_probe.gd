extends SceneTree
## Lists exterior refs (WastelandNV) whose model path contains a substring, within a radius of a
## point, with the object's z against the terrain height under it. Args: substring x y radius
func _init() -> void:
	var a := OS.get_cmdline_user_args()
	var vfs := FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data")
	var esm := EsmIndex.new(vfs); esm._build()
	var key := a[0].to_lower(); var px := float(a[1]); var py := float(a[2]); var rad := float(a[3])
	var ws := 0xDA726
	var c0x := floori((px - rad) / 4096.0); var c1x := floori((px + rad) / 4096.0)
	var c0y := floori((py - rad) / 4096.0); var c1y := floori((py + rad) / 4096.0)
	for cx in range(c0x, c1x + 1):
		for cy in range(c0y, c1y + 1):
			var c := esm.cell_refs(ws, cx, cy)
			if c.is_empty(): continue
			var bases: PackedInt32Array = c[0]; var xf: PackedFloat32Array = c[1]
			for i in bases.size():
				var model: String = esm.base_model(bases[i])[0]
				if not model.to_lower().contains(key): continue
				var x := xf[i * 8]; var y := xf[i * 8 + 1]; var z := xf[i * 8 + 2]
				if a.size() > 5:   # optional view direction (dx dy): only refs within 1.5 degrees of it
					var dv := Vector2(x - px, y - py)
					if dv.length() < 2000.0 or absf(rad_to_deg(dv.angle_to(Vector2(float(a[4]), float(a[5]))))) > 1.5: continue
				var th := _terrain(esm, ws, x, y)
				print("%s base %08X at (%.0f %.0f %.0f) scale %.2f  terrain %.0f  above %.0f  dist %.0f" % [model, bases[i], x, y, z, xf[i * 8 + 6], th, z - th, Vector2(x - px, y - py).length()])
	quit()


func _terrain(esm: EsmIndex, ws: int, x: float, y: float) -> float:
	var cx := floori(x / 4096.0); var cy := floori(y / 4096.0)
	var id := esm.land_at(ws, cx, cy)
	if id == 0: return NAN
	var g := esm.land_grid(id)
	if g.is_empty(): return NAN
	var lx := clampi(roundi((x - cx * 4096.0) / 128.0), 0, 32); var ly := clampi(roundi((y - cy * 4096.0) / 128.0), 0, 32)
	return (g.h as PackedFloat32Array)[ly * 33 + lx]

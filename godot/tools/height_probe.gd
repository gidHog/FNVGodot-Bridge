extends SceneTree
## Terrain heights around a point (game units): the true 33x33 grid values near it and what a
## coarse LOD chunk (vertices every 'step' grid points) interpolates there. Args: x y step
func _init() -> void:
	var a := OS.get_cmdline_user_args()
	var vfs := FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data")
	var esm := EsmIndex.new(vfs); esm._build()
	var x := float(a[0]); var y := float(a[1]); var step := int(a[2])
	var ws := 0xDA726
	var gx := x / 128.0; var gy := y / 128.0   # global grid coordinates
	print("true heights (5x5 around the point, 128-unit spacing):")
	for j in range(2, -3, -1):
		var row := ""
		for i in range(-2, 3): row += "%7.0f" % _h(esm, ws, roundi(gx) + i, roundi(gy) + j)
		print(row)
	# coarse chunk: vertices at multiples of step (global grid), bilinear in between
	var x0 := floori(gx / step) * step; var y0 := floori(gy / step) * step
	var fx := (gx - x0) / step; var fy := (gy - y0) / step
	var h00 := _h(esm, ws, x0, y0); var h10 := _h(esm, ws, x0 + step, y0)
	var h01 := _h(esm, ws, x0, y0 + step); var h11 := _h(esm, ws, x0 + step, y0 + step)
	var coarse := lerpf(lerpf(h00, h10, fx), lerpf(h01, h11, fx), fy)
	print("coarse corners %.0f %.0f %.0f %.0f -> interpolated %.0f at the point" % [h00, h10, h01, h11, coarse])
	quit()


func _h(esm: EsmIndex, ws: int, gx: int, gy: int) -> float:
	var cx := floori(gx / 32.0); var cy := floori(gy / 32.0)
	var lx := gx - cx * 32; var ly := gy - cy * 32
	var id := esm.land_at(ws, cx, cy)
	if id == 0: return NAN
	var g := esm.land_grid(id)
	if g.is_empty(): return NAN
	return (g.h as PackedFloat32Array)[ly * 33 + lx]

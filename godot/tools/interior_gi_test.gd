extends SceneTree
## Offline look at an interior with and without its pre-computed lighting: rebuilds the cell from
## the plugins (runtime materials, the cell's lights and ambient like the renderer) and renders
## one view with SDFGI (today) and one with the baked VoxelGI.
##   Args: <cell EDID> <out prefix> <x> <y> <z (game units)> <yaw deg> <pitch deg> [energy]
const DATA := "C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"

func _init() -> void:
	var a := OS.get_cmdline_user_args()
	await process_frame
	var esm := EsmIndex.new(FNVFileSystem.new(DATA)); esm.index_interiors = true; esm._build()
	var cell := 0
	for c in esm.interior_cells(): if esm.interior_edid(c).to_lower() == a[0].to_lower(): cell = c
	if cell == 0: print("cell not found"); quit(); return
	var w := Node3D.new(); get_root().add_child(w)
	var light := esm.interior_lighting(cell)
	var we := WorldEnvironment.new()
	var ms: Node = load("res://main.tscn").instantiate()
	for x: WorldEnvironment in ms.find_children("*", "WorldEnvironment", true, false): we.environment = x.environment.duplicate()
	ms.free()
	var e := we.environment
	e.background_mode = Environment.BG_COLOR; e.background_color = light.get("fog", Color.BLACK)
	e.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR; e.ambient_light_color = light.get("ambient", Color(0.1, 0.1, 0.1)); e.ambient_light_energy = 1.0
	e.sdfgi_read_sky_light = false; e.sdfgi_cascades = 4; e.sdfgi_min_cell_size = 0.1; e.sdfgi_energy = 1.0
	e.volumetric_fog_enabled = false; e.fog_enabled = false
	w.add_child(we)
	var refs: Dictionary = esm._int_refs[cell]
	var lights := []
	for r in refs.values():
		var p := FNVSpace.point(Vector3(r[1], r[2], r[3]))
		var ld := esm.light_data(r[0])
		if not ld.is_empty() and (int(ld[2]) & 0x400) == 0 and int(ld[0]) > 0:
			var l := OmniLight3D.new(); l.position = p; l.light_color = ld[1]; l.light_energy = 2.0
			l.omni_range = float(ld[0]) * FNVSpace.UNITS_TO_METERS; l.omni_attenuation = 1.0
			l.light_volumetric_fog_energy = 0.0
			w.add_child(l); lights.append(l)
		var model: String = esm.base_model(r[0])[0]
		if model == "": continue
		var fp := ModelCache.file_of(ModelCache.key_of(model))
		var fz := FileAccess.open(fp, FileAccess.READ)
		if fz == null or fz.get_length() == 0: continue
		fz = null
		var inst := (load(fp) as PackedScene).instantiate() as Node3D
		var b := EsmIndex.placement_basis(r[4], r[5], r[6])
		var r9 := PackedFloat32Array([b.x.x, b.y.x, b.z.x, b.x.y, b.y.y, b.z.y, b.x.z, b.y.z, b.z.z])
		inst.transform = FNVSpace.ni_to_godot(r9, Vector3(r[1], r[2], r[3]), r[7])
		w.add_child(inst)
	var cam := Camera3D.new(); cam.fov = 60.0; cam.near = 0.05; w.add_child(cam)
	cam.position = FNVSpace.point(Vector3(float(a[2]), float(a[3]), float(a[4])))
	cam.rotation_degrees = Vector3(float(a[6]), float(a[5]), 0)
	lights.sort_custom(func(l1, l2): return l1.position.distance_to(cam.position) < l2.position.distance_to(cam.position))
	for i in lights.size(): lights[i].shadow_enabled = i < 16
	# 1) today: SDFGI
	e.sdfgi_enabled = true
	for k in 90: await process_frame
	get_root().get_texture().get_image().save_png(a[1] + "_sdfgi.png")
	# 2) the bake
	e.sdfgi_enabled = false
	var gi := (load("user://fnv_cache/interior_gi/%08X.scn" % cell) as PackedScene).instantiate() as VoxelGI
	if a.size() > 7: gi.data.energy = float(a[7])
	w.add_child(gi)
	for k in 60: await process_frame
	get_root().get_texture().get_image().save_png(a[1] + "_baked.png")
	print("saved ", a[1])
	quit()

extends SceneTree
## Pre-computed lighting for interiors: rebuilds every interior cell from the plugins (placed
## architecture, furniture, doors, containers, lamps) out of the model cache, voxelizes it with
## Godot's VoxelGI and saves the result. In game, entering that interior loads it: the game's
## lights (still real-time) then bounce off walls, floors and ceilings, corners darken softly
## and glossy surfaces reflect the room.
##
##   Godot --resolution 320x180 --path godot -s res://tools/interior_gi_bake.gd -- [--cell EDID] [--force] [--limit N]
##
## Needs the model cache (cache_scene.bat). Resumable: cells already baked are skipped (--force
## rebakes). Output: user://fnv_cache/interior_gi/<cell form id>.scn

const DATA := "C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"
const OUT := "user://fnv_cache/interior_gi"
const VERSION := 2   # bump when the bake changes (runtime ignores older bakes)
const VOXEL_TARGET_M := 0.2   # wanted voxel size; big interiors get coarser voxels (max 512 per axis)

var _mats := {}   # original material -> bake material (StandardMaterial3D the voxelizer can read)


func _init() -> void:
	var a := OS.get_cmdline_user_args()
	var only := a[a.find("--cell") + 1].to_lower() if "--cell" in a else ""
	var force := "--force" in a
	var limit := int(a[a.find("--limit") + 1]) if "--limit" in a else 0
	DirAccess.make_dir_recursive_absolute(OUT)
	await process_frame   # the scene tree must be running before nodes are placed and baked
	var esm := EsmIndex.new(FNVFileSystem.new(DATA))
	esm.index_interiors = true
	esm._build()
	var cells := esm.interior_cells()
	cells.sort()
	print("[gi] %d interior cells" % cells.size())
	var t0 := Time.get_ticks_msec()
	var done := 0; var skipped := 0; var empty := 0
	for c in cells:
		var edid := esm.interior_edid(c)
		if only != "" and not edid.to_lower().contains(only): continue
		var out := "%s/%08X.scn" % [OUT, c]
		if not force and FileAccess.file_exists(out): skipped += 1; continue
		if limit > 0 and done >= limit: break
		var tc := Time.get_ticks_msec()
		var r := await _bake_cell(esm, c, out)
		if r == "": empty += 1
		else:
			done += 1
			print("[gi] %08X %-40s %s  (%.1f s)" % [c, edid, r, (Time.get_ticks_msec() - tc) / 1000.0])
	print("[gi] done in %.1f min: %d baked, %d already baked, %d without geometry" % [(Time.get_ticks_msec() - t0) / 60000.0, done, skipped, empty])
	quit()


func _bake_cell(esm: EsmIndex, cell: int, out_path: String) -> String:
	var root := Node3D.new()
	get_root().add_child(root)
	var nif := NifLoader.new(esm.vfs)
	var box := AABB(); var first := true; var n := 0
	var refs: Dictionary = esm._int_refs[cell]
	for r in refs.values():
		var model: String = esm.base_model(r[0])[0]
		if model == "": continue
		var ml := model.to_lower()
		if ml.contains("marker") or ml.begins_with("fx") or ml.contains("effects" + char(92)): continue
		var inst: Node3D = null
		var key := ModelCache.key_of(model)
		var fp := ModelCache.file_of(key)
		if FileAccess.file_exists(fp):
			var fz := FileAccess.open(fp, FileAccess.READ)
			if fz and fz.get_length() > 0:
				fz = null
				var ps := load(fp) as PackedScene
				if ps: inst = ps.instantiate() as Node3D
		if inst == null:
			inst = nif.instantiate_model(model)
		if inst == null: continue
		var b := EsmIndex.placement_basis(r[4], r[5], r[6])
		var r9 := PackedFloat32Array([b.x.x, b.y.x, b.z.x, b.x.y, b.y.y, b.z.y, b.x.z, b.y.z, b.z.z])
		inst.transform = FNVSpace.ni_to_godot(r9, Vector3(r[1], r[2], r[3]), r[7])
		root.add_child(inst)
		for mi: MeshInstance3D in inst.find_children("*", "MeshInstance3D", true, false):
			if not _prepare(mi): continue
			var wb := mi.global_transform * mi.get_aabb()
			box = wb if first else box.merge(wb); first = false
			n += 1
	if n == 0:
		root.queue_free(); await process_frame
		return ""
	box = box.grow(0.5)
	var vgi := VoxelGI.new()
	var longest := maxf(box.size.x, maxf(box.size.y, box.size.z))
	vgi.subdiv = VoxelGI.SUBDIV_512 if longest / 256.0 > VOXEL_TARGET_M else (VoxelGI.SUBDIV_256 if longest / 128.0 > VOXEL_TARGET_M else VoxelGI.SUBDIV_128)
	vgi.position = box.get_center()
	vgi.size = box.size
	root.add_child(vgi)
	await process_frame
	vgi.bake(root)
	var data := vgi.data
	if data == null:
		root.queue_free(); await process_frame
		return ""
	data.energy = 2.0   # (the renderer applies its interior_gi_energy setting on load)
	data.propagation = 0.7
	data.use_two_bounces = true
	data.interior = true          # no sky light inside
	# save a lone VoxelGI node (with its data) that the renderer adds while in this cell
	var keep := VoxelGI.new()
	keep.name = "InteriorGI"
	keep.subdiv = vgi.subdiv
	keep.position = vgi.position
	keep.size = vgi.size
	keep.data = data
	keep.set_meta("fnv_gi_version", VERSION)
	var ps2 := PackedScene.new()
	ps2.pack(keep)
	ResourceSaver.save(ps2, out_path, ResourceSaver.FLAG_COMPRESS)
	keep.free()
	var voxels: int = [64, 128, 256, 512][vgi.subdiv]
	root.queue_free()
	_mats.clear()
	await process_frame
	return "%d meshes, %.0f x %.0f x %.0f m, %d voxels" % [n, box.size.x, box.size.y, box.size.z, voxels]


## Bake material for one mesh: the voxelizer reads albedo/emission only from standard materials,
## so the custom FNV shaders get a StandardMaterial3D twin (colour texture, glow, alpha test).
## Effect meshes (halos, light shafts, glass) are left out: they would light the room themselves.
func _prepare(mi: MeshInstance3D) -> bool:
	if mi.mesh == null or not mi.visible: return false
	var any := false
	for si in mi.mesh.get_surface_count():
		var m := mi.get_active_material(si)
		var bm := _bake_material(m)
		if bm == null:
			mi.set_surface_override_material(si, _invisible())
			continue
		mi.set_surface_override_material(si, bm)
		any = true
	mi.gi_mode = GeometryInstance3D.GI_MODE_STATIC if any else GeometryInstance3D.GI_MODE_DISABLED
	return any


func _bake_material(m: Material) -> Material:
	if m == null: return null
	if _mats.has(m): return _mats[m]
	var out: StandardMaterial3D = null
	if m is ShaderMaterial:
		var sm := m as ShaderMaterial
		var sp := sm.shader.resource_path if sm.shader else ""
		if not (sp.contains("effect") or sp.contains("glass") or sp.contains("particle") or sp.contains("water")):
			out = StandardMaterial3D.new()
			var t = sm.get_shader_parameter("tex_diffuse")
			if t is Texture2D: out.albedo_texture = t
			var tint = sm.get_shader_parameter("albedo_tint")
			if tint is Color: out.albedo_color = tint
			if sm.get_shader_parameter("use_vertex_color") == true:
				out.vertex_color_use_as_albedo = true
				out.vertex_color_is_srgb = true
			if sp.contains("cutout"):
				out.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
				var cut = sm.get_shader_parameter("alpha_cutoff")
				out.alpha_scissor_threshold = float(cut) if cut is float and float(cut) > 0.01 else 0.4
			if sm.get_shader_parameter("has_glow") == true and sm.get_shader_parameter("tex_glow") is Texture2D:
				# Respect switched-off glow maps (e.g. NVPoster10/11 marquee frames with emissive=(0,0,0) and
				# emissive_mult=15.0: black with raised multiplier means OFF, matching fnv_lit.gdshaderinc).
				var ec_v = sm.get_shader_parameter("emissive_color")
				var ec: Color = ec_v if ec_v is Color else Color.BLACK
				var em_v = sm.get_shader_parameter("emissive_mult")
				var em: float = float(em_v) if (em_v is float or em_v is int) else 1.0
				var etint := Vector3(maxf(ec.r, 0.0), maxf(ec.g, 0.0), maxf(ec.b, 0.0)) * em
				var unset := (etint.x + etint.y + etint.z) < 0.01 and em <= 1.01
				var final_e := Color.WHITE if unset else Color(etint.x, etint.y, etint.z)
				if unset or (etint.x + etint.y + etint.z) > 0.01:
					out.emission_enabled = true
					out.emission_texture = sm.get_shader_parameter("tex_glow")
					out.emission = Color(minf(final_e.r, 2.0), minf(final_e.g, 2.0), minf(final_e.b, 2.0))
					out.emission_energy_multiplier = 1.0
	elif m is BaseMaterial3D:
		out = (m as BaseMaterial3D).duplicate()
	_mats[m] = out
	return out


var _inv: StandardMaterial3D
func _invisible() -> Material:
	if _inv == null:
		_inv = StandardMaterial3D.new()
		_inv.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		_inv.albedo_color = Color(0, 0, 0, 0)
	return _inv

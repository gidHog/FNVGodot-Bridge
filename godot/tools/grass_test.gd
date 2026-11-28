extends SceneTree
## Original grass (left) vs procedural grass (right) for the game's grass forms. Args: out.png [index]
func _init() -> void:
	var a := OS.get_cmdline_user_args()
	var vfs := FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data")
	var nif := NifLoader.new(vfs)
	var esm := EsmIndex.new(vfs); esm._build(); esm.ready = true
	var models := {}
	for gid in esm._gras:
		for f in esm._fields(esm._gras[gid]):
			if f[0] == "MODL": models[(f[1] as PackedByteArray).get_string_from_ascii()] = true
	var names := models.keys(); names.sort()
	print("grass models: ", names.size())
	var pick: String = names[int(a[1]) % names.size()] if a.size() > 1 else names[0]
	print("model: ", pick)
	var w := Node3D.new(); root.add_child(w)
	var env := WorldEnvironment.new(); var e := Environment.new(); e.background_mode = Environment.BG_SKY
	e.sky = Sky.new(); e.sky.sky_material = ProceduralSkyMaterial.new(); e.tonemap_mode = Environment.TONE_MAPPER_AGX
	e.ambient_light_source = Environment.AMBIENT_SOURCE_SKY; e.ssao_enabled = true
	if OS.get_environment("MAINENV") != "":
		var ms: Node = load("res://main.tscn").instantiate()
		for we: WorldEnvironment in ms.find_children("*", "WorldEnvironment", true, false):
			e = we.environment.duplicate(); e.background_mode = Environment.BG_SKY; e.sky = Sky.new(); e.sky.sky_material = ProceduralSkyMaterial.new()
		ms.free()
		e.volumetric_fog_enabled = true; e.volumetric_fog_density = 0.0015; e.volumetric_fog_anisotropy = 0.65
		var off := OS.get_environment("DISABLE")
		if off.contains("ssr"): e.ssr_enabled = false
		if off.contains("glow"): e.glow_enabled = false
		if off.contains("vol"): e.volumetric_fog_enabled = false
		if off.contains("ssil"): e.ssil_enabled = false
		if off.contains("ssao"): e.ssao_enabled = false
		if off.contains("sdfgi"): e.sdfgi_enabled = false
	env.environment = e; w.add_child(env)
	var sun := DirectionalLight3D.new(); sun.rotation_degrees = Vector3(-30, 150 if OS.get_environment("BACKSUN") == "" else -30, 0); sun.light_energy = 1.8; sun.shadow_enabled = true; w.add_child(sun)
	var g := MeshInstance3D.new(); var pm := PlaneMesh.new(); pm.size = Vector2(160, 160); g.mesh = pm
	var gm := StandardMaterial3D.new(); gm.albedo_texture = nif.get_texture("textures/landscape/dirt01.dds"); gm.uv1_scale = Vector3(10, 10, 1); g.material_override = gm; w.add_child(g)
	var n := nif.instantiate_model(pick)
	var parts := []
	for mi: MeshInstance3D in n.find_children("*", "MeshInstance3D", true, false): parts.append([mi.mesh, LandBuilder._rel_xf(n, mi)])
	var gen := GrassGen.from_original(parts, pick.hash()) if OS.get_environment("PROC") != "" else GrassGen.modernize(parts)
	var rng := RandomNumberGenerator.new(); rng.seed = 7
	for side in 2:
		var src: Array = parts if side == 0 else gen
		var xfs := []
		for i in (260 if OS.get_environment("FIELD") == "" else 6000):
			var p := Vector3(rng.randf_range(-3.2, 3.2) + (side - 0.5) * 7.0, 0, rng.randf_range(-4.0, 3.0)) if OS.get_environment("FIELD") == "" else Vector3(rng.randf_range(-40, 40), 0, rng.randf_range(-70, 3))
			xfs.append(Transform3D(Basis(Vector3.UP, rng.randf() * TAU).scaled(Vector3.ONE * rng.randf_range(0.8, 1.2)), p))
		for part in src:
			var mm := MultiMesh.new(); mm.transform_format = MultiMesh.TRANSFORM_3D; mm.mesh = part[0]; mm.instance_count = xfs.size()
			for i in xfs.size(): mm.set_instance_transform(i, xfs[i] * part[1])
			var mmi := MultiMeshInstance3D.new(); mmi.multimesh = mm; w.add_child(mmi)
	var cam := Camera3D.new(); w.add_child(cam)
	await process_frame
	cam.look_at_from_position(Vector3(0, 1.4, 5.5), Vector3(0, 0.2, -1))
	for k in 10: await process_frame
	root.get_texture().get_image().save_png(a[0])
	quit()

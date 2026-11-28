extends SceneTree
## Replays the characters of an F6 report offline (reports/<ts>/actors_raw.bin, written by
## issue_reporter.gd) exactly as the bridge built and posed them, checks every bone against the
## game's skeleton (bone lengths can't change through animation) and renders close-ups.
## Args after "--": <report dir> <out dir>

func _init() -> void:
	var a := OS.get_cmdline_user_args()
	var data := "C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"
	var nif := NifLoader.new(FNVFileSystem.new(data))
	var ab := ActorBuilder.new(nif)
	var f := FileAccess.open(a[0] + "/actors_raw.bin", FileAccess.READ)
	if f == null: print("no actors_raw.bin"); quit(); return
	var w := Node3D.new(); root.add_child(w)
	var sun := DirectionalLight3D.new(); sun.rotation_degrees = Vector3(-40, 30, 0); w.add_child(sun)
	if OS.get_environment("SUNSHADOW") != "":
		# same sun settings as main.tscn
		sun.shadow_enabled = true; sun.directional_shadow_max_distance = 600.0; sun.shadow_blur = 1.0
		sun.directional_shadow_split_1 = 0.06; sun.directional_shadow_split_2 = 0.18; sun.directional_shadow_split_3 = 0.45
		sun.light_energy = 2.2
		if OS.get_environment("BIAS") != "": sun.shadow_normal_bias = float(OS.get_environment("BIAS"))
	var env := WorldEnvironment.new(); env.environment = Environment.new()
	env.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR; env.environment.ambient_light_color = Color(0.5, 0.5, 0.55)
	w.add_child(env)
	var cam := Camera3D.new(); cam.near = 0.01; w.add_child(cam)
	var refs := {}
	for sk_path in ["meshes/characters/_male/skeleton.nif", "meshes/characters/_1stperson/skeleton.nif"]:
		refs[sk_path] = _rest_lengths(nif, sk_path)
	var n := f.get_32()
	for i in n:
		var id := f.get_32(); var base := f.get_32()
		var def := f.get_buffer(f.get_32()); var pose := f.get_buffer(f.get_32())
		var r := ab.build(def, 0, base)
		var actor: Node3D = r[1]
		w.add_child(actor)
		ActorBuilder.apply_pose(actor, pose, 0)
		var sk: Skeleton3D = actor.get_node("Skeleton3D")
		sk.force_update_all_bone_transforms()
		var tag := "%08X" % id
		print("== actor ", tag, " bones ", sk.get_bone_count(), " parts ", actor.get_meta("parts").map(func(x): return x[1]))
		# unbound skin names
		for mi in sk.get_children():
			if mi is MeshInstance3D and (mi as MeshInstance3D).skin:
				var skin: Skin = mi.skin
				for b in skin.get_bind_count():
					if sk.find_bone(String(skin.get_bind_name(b))) < 0: print("   UNBOUND ", skin.get_bind_name(b), " in ", mi.name)
		# bone length check against the matching game skeleton
		var rest: Dictionary = refs["meshes/characters/_1stperson/skeleton.nif" if id == 0xFF000014 else "meshes/characters/_male/skeleton.nif"]
		var bad := 0
		for bn in rest:
			var bi := sk.find_bone(bn); var pi := sk.find_bone(rest[bn][0])
			if bi < 0 or pi < 0: continue
			var d := sk.get_bone_global_pose(bi).origin.distance_to(sk.get_bone_global_pose(pi).origin)
			var want: float = rest[bn][1]
			if absf(d - want) > maxf(0.005, want * 0.05):
				bad += 1
				if bad <= 25: print("   BONE LENGTH ", bn, " -> ", rest[bn][0], ": got %.4f m, skeleton %.4f m" % [d, want])
		print("   bones off: ", bad)
		# mirrored bones (negative determinant) can't be stored as rotation+scale in a Godot bone pose
		var raw := pose
		var nb := raw.decode_u16(0)
		var mir := []
		for bi in mini(nb, sk.get_bone_count()):
			var fm := raw.slice(2 + bi * 52, 2 + bi * 52 + 52).to_float32_array()
			var det := fm[0] * (fm[4] * fm[8] - fm[5] * fm[7]) - fm[1] * (fm[3] * fm[8] - fm[5] * fm[6]) + fm[2] * (fm[3] * fm[7] - fm[4] * fm[6])
			if det < 0.0: mir.append(sk.get_bone_name(bi))
			var g := FNVSpace.ni_to_godot(fm.slice(0, 9), Vector3(fm[9], fm[10], fm[11]), fm[12])
			var back := sk.get_bone_pose(bi)
			if not g.basis.is_equal_approx(back.basis) and (g.basis.x - back.basis.x).length() + (g.basis.y - back.basis.y).length() + (g.basis.z - back.basis.z).length() > 0.01:
				mir.append("ROUNDTRIP:" + sk.get_bone_name(bi))
		print("   mirrored/lossy bones: ", mir)
		var dups := []
		for bi in sk.get_bone_count():
			if sk.get_bone_name(bi).contains("#"): dups.append(sk.get_bone_name(bi))
		print("   duplicate bone names: ", dups)
		for mi in sk.get_children():
			if not (mi is MeshInstance3D) or (mi as MeshInstance3D).skin == null: continue
			if not (String(mi.name).to_lower().contains("glove") or String(mi.name).to_lower().contains("hand")): continue
			var skin: Skin = mi.skin
			var vs: PackedVector3Array = mi.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
			var c := Vector3.ZERO
			for v in vs: c += v
			c /= maxf(1.0, vs.size())
			var ref := Vector3.ZERO; var have := false
			var rows := []
			for b in skin.get_bind_count():
				var bn := String(skin.get_bind_name(b))
				var bi := sk.find_bone(bn)
				if bi < 0: continue
				var m := sk.get_bone_global_pose(bi) * skin.get_bind_pose(b)
				var p2 := m * c
				if bn.ends_with("Hand"): ref = p2; have = true
				rows.append([bn, p2])
			if have:
				var out := []
				for r2 in rows:
					var d := (r2[1] as Vector3).distance_to(ref)
					if d > 0.04: out.append("%s %.2fm" % [r2[0], d])
				print("   ", mi.name, ": bones moving the part away from the hand: ", out)
		if id == 0xFF000014 and OS.get_environment("GAMECAM") != "":
			# the report's camera (first person: the hands as the player saw them)
			var j = JSON.parse_string(FileAccess.get_file_as_string(a[0] + "/report.json"))
			var pm: Array = j.camera.pos_m; var fw: Array = j.camera.forward
			for other in actor.get_parent().get_children():
				if other is Node3D and other != actor and other.has_node("Skeleton3D"): other.visible = false
			actor.visible = true
			cam.fov = 55.0
			await process_frame
			var cp := Vector3(pm[0], pm[1], pm[2])
			for mi in sk.get_children():
				if mi is MeshInstance3D:
					var nm := String(mi.name).to_lower()
					mi.visible = nm.contains("hand") or nm.contains("glove") or nm.contains("pipboy") or nm == "arms"
			cam.look_at_from_position(cp, cp + Vector3(fw[0], fw[1], fw[2]))
			if OS.get_environment("FPVP") != "":
				# exactly like bridge._setup_first_person: own transparent SubViewport, layer 20
				for g: GeometryInstance3D in actor.find_children("*", "GeometryInstance3D", true, false):
					g.layers = 1 << 19; g.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				var vp := SubViewport.new(); vp.size = root.size; vp.transparent_bg = true
				vp.world_3d = root.world_3d; vp.msaa_3d = root.msaa_3d; vp.use_taa = false
				vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_SMAA
				vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
				root.add_child(vp)
				var fc := Camera3D.new(); fc.cull_mask = 1 << 19; fc.near = 0.01
				fc.environment = env.environment.duplicate(); fc.environment.background_mode = Environment.BG_CLEAR_COLOR
				vp.add_child(fc); fc.global_transform = cam.global_transform; fc.fov = cam.fov; fc.current = true
				for k in 6: await process_frame
				vp.get_texture().get_image().save_png(a[1] + "/%s_gamecam_fpvp.png" % tag)
			for k in 4: await process_frame
			root.get_texture().get_image().save_png(a[1] + "/%s_gamecam.png" % tag)
			cam.fov = 75.0
		# close-ups of both hands
		for hand in ["Bip01 R Hand", "Bip01 L Hand"]:
			var hb := sk.find_bone(hand)
			if hb < 0: continue
			var c := (sk.global_transform * sk.get_bone_global_pose(hb)).origin
			for other in actor.get_parent().get_children():
				if other is Node3D and other != actor and other.has_node("Skeleton3D"): other.visible = false
			actor.visible = true
			await process_frame
			cam.look_at_from_position(c + Vector3(float(OS.get_environment("CX")) if OS.get_environment("CX") != "" else 0.3, 0.25, float(OS.get_environment("CZ")) if OS.get_environment("CZ") != "" else 0.35), c)
			for k in 4: await process_frame
			root.get_texture().get_image().save_png(a[1] + "/%s_%s.png" % [tag, hand.replace(" ", "_")])
		actor.visible = false
	quit()


## child bone name -> [parent bone name, rest distance (m)] from a skeleton NIF
func _rest_lengths(nif: NifLoader, path: String) -> Dictionary:
	var out := {}
	var sk := nif.instantiate_model(path, true)
	if sk == null: return out
	for c in sk.find_children("Bip01*", "Node3D", true, false):
		var p := c.get_parent()
		if p == null or not String(p.name).begins_with("Bip01"): continue
		out[String(c.name)] = [String(p.name), (c as Node3D).position.length()]
	sk.free()
	return out

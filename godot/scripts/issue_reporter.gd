class_name IssueReporter
extends Node
## F6 issue reporter: asks for a description, then saves everything needed to debug the view:
##   reports/<timestamp>/screen.png   what the player sees (desktop capture of the game window area)
##   reports/<timestamp>/godot.png    Godot's own frame
##   reports/<timestamp>/report.json  description, camera, cell, picked + nearby objects, lights, actors, env
##   reports/<timestamp>/GodotBridge.log  plugin log
## Triggered by F6 in the Godot window, or by F6 in the game (plugin EVENT chunk).

static func _report_dir() -> String:
	return ProjectSettings.globalize_path("res://..").path_join("reports")

func _game_dir() -> String:
	if bridge and "data_dir" in bridge and String(bridge.data_dir) != "":
		return String(bridge.data_dir).replace("\\", "/").trim_suffix("/").get_base_dir()
	return "C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas"

var bridge: Node3D
var _dialog: ConfirmationDialog
var _text: TextEdit
var _pending_dir := ""
var _busy := false


func _init(p_bridge: Node3D) -> void:
	bridge = p_bridge
	name = "IssueReporter"


func _ready() -> void:
	# a real OS window: the render window never takes focus or clicks (input goes to the game)
	bridge.get_viewport().gui_embed_subwindows = false
	_dialog = ConfirmationDialog.new()
	_dialog.transient = true
	_dialog.unfocusable = false
	_dialog.title = "Report an issue (F6)"
	_dialog.ok_button_text = "Save report"
	_dialog.min_size = Vector2i(560, 260)
	var box := VBoxContainer.new()
	var lbl := Label.new()
	lbl.text = "Describe what looks wrong (what, where on screen, compared to the game):"
	box.add_child(lbl)
	_text = TextEdit.new()
	_text.custom_minimum_size = Vector2(520, 160)
	_text.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	box.add_child(_text)
	_dialog.add_child(box)
	_dialog.confirmed.connect(_on_confirmed)
	_dialog.canceled.connect(_restore_window)
	add_child(_dialog)
	if OS.get_environment("FNV_TEST_REPORT") != "":  # automated test: report after 20 s and confirm
		get_tree().create_timer(20.0).timeout.connect(func():
			await request()
			_text.text = "automated test report"
			_dialog.hide()
			_on_confirmed())


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_F6:
		request()


## Captures the screens immediately (so the popup isn't in them), then asks for the description.
func request() -> void:
	if _busy: return
	_busy = true
	var stamp := Time.get_datetime_string_from_system().replace(":", "-")
	_pending_dir = _report_dir() + "/" + stamp
	DirAccess.make_dir_recursive_absolute(_pending_dir)
	await RenderingServer.frame_post_draw
	bridge.get_viewport().get_texture().get_image().save_png(_pending_dir + "/godot.png")
	_save_actor_raw()   # the characters exactly as in the screenshot (later the game is paused)
	# everything the game has around the player (lights, refs, node trees, shaders) -> scene dump
	if bridge._tcp.get_status() == StreamPeerTCP.STATUS_CONNECTED:
		bridge._tcp.put_data("SCENEDUMP
".to_utf8_buffer())
	_write_info("")  # write the data now (the scene may change while typing)
	get_tree().create_timer(1.5).timeout.connect(_copy_scene_dump)
	_text.text = ""
	_dialog.popup_centered()
	_text.grab_focus()


func _on_confirmed() -> void:
	_write_info(_text.text)
	_copy_scene_dump()
	print("[report] saved ", _pending_dir)
	_restore_window()


func _restore_window() -> void:
	_busy = false


## Exact character data as received from the game (definition + latest pose), so a report can be
## replayed offline (tools/actor_replay.gd): u32 count, then per actor u32 id, u32 base,
## u32 def size, def bytes, u32 pose size, pose bytes.
func _save_actor_raw() -> void:
	var f := FileAccess.open(_pending_dir + "/actors_raw.bin", FileAccess.WRITE)
	if f == null: return
	var items := []
	for id in bridge.actor_raw:
		var e: Array = bridge.actor_raw[id]
		if e[1] != null and e[2] != null: items.append([id, e])
	f.store_32(items.size())
	for it in items:
		var e: Array = it[1]
		f.store_32(it[0]); f.store_32(e[0])
		f.store_32((e[1] as PackedByteArray).size()); f.store_buffer(e[1])
		f.store_32((e[2] as PackedByteArray).size()); f.store_buffer(e[2])
	f.close()


## Skin bind names with no matching skeleton bone (those vertices can't follow the animation).
static func _unbound(sk: Skeleton3D) -> Array:
	var miss := {}
	for mi in sk.get_children():
		if not (mi is MeshInstance3D) or (mi as MeshInstance3D).skin == null: continue
		var skin: Skin = (mi as MeshInstance3D).skin
		for b in skin.get_bind_count():
			var n := String(skin.get_bind_name(b))
			if sk.find_bone(n) < 0: miss[n + " (" + String(mi.name) + ")"] = true
	return miss.keys()


## Pose of selected bones (global, meters/degrees) for diagnosing warped hands.
static func _bone_dump(sk: Skeleton3D, keys: Array) -> Dictionary:
	var out := {}
	for i in sk.get_bone_count():
		var n := sk.get_bone_name(i)
		for k in keys:
			if n.contains(k):
				var t := sk.global_transform * sk.get_bone_global_pose(i)
				out[n] = [snappedf(t.origin.x, 0.001), snappedf(t.origin.y, 0.001), snappedf(t.origin.z, 0.001),
					snappedf(t.basis.get_scale().x, 0.001), str(t.basis.get_euler().snappedf(0.01))]
				break
	return out


func _copy_scene_dump() -> void:
	var gdir := _game_dir()
	var ui := gdir + "/GodotBridge_ui.txt"   # UI as it was when F6 was pressed
	if FileAccess.file_exists(ui): DirAccess.copy_absolute(ui, _pending_dir + "/ui_dump.txt")
	var fpb := gdir + "/GodotBridge_fpbones.txt"   # first-person bones: game world vs composed
	if FileAccess.file_exists(fpb): DirAccess.copy_absolute(fpb, _pending_dir + "/fp_bones.txt")
	var src := gdir + "/GodotBridge_scene.txt"
	if _pending_dir != "" and FileAccess.file_exists(src):
		DirAccess.copy_absolute(src, _pending_dir + "/scene_dump.txt")


func _write_info(description: String) -> void:
	var path := _pending_dir + "/report.json"
	var info := {}
	if FileAccess.file_exists(path):
		info = JSON.parse_string(FileAccess.get_file_as_string(path))
	if info == null or info.is_empty():
		info = _collect()
	info.description = description
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(JSON.stringify(info, "  "))
	f.close()
	var log_src := _game_dir() + "/GodotBridge.log"
	if FileAccess.file_exists(log_src):
		DirAccess.copy_absolute(log_src, _pending_dir + "/GodotBridge.log")


func _collect() -> Dictionary:
	var cam: Camera3D = bridge.camera
	var info := {
		"time": Time.get_datetime_string_from_system(),
		"status": bridge._status_line(),
		"perf": {"fps": Performance.get_monitor(Performance.TIME_FPS), "draws": Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME),
			"prims_k": int(Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME) / 1000), "objects": Performance.get_monitor(Performance.RENDER_TOTAL_OBJECTS_IN_FRAME),
			"gpu_ms": RenderingServer.viewport_get_measured_render_time_gpu(bridge.get_viewport().get_viewport_rid()),
			"cpu_render_ms": RenderingServer.viewport_get_measured_render_time_cpu(bridge.get_viewport().get_viewport_rid()),
			"process_ms": Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0,
			"vram_mb": int(Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1048576)},
		"frame": bridge._last_frame_no,
		"interior": bridge._interior,
		"cell": "%08X" % bridge._cell_id,
		"worldspace": "%08X" % bridge._ws_id,
		"replace_game_view": bridge.replace_game_view,
		"camera": {"pos_m": _v(cam.global_position), "forward": _v(-cam.global_basis.z), "fov": cam.fov,
			"game_units": _v(cam.global_position / FNVSpace.UNITS_TO_METERS)},
		"sun": {"dir": _v(-bridge.sun.global_basis.z), "color": bridge.sun.light_color.to_html(), "energy": bridge.sun.light_energy},
		"environment": _env(),
		"picked": _pick_grid(cam),
		"nearby": _nearby(cam.global_position, 15.0),
		"lights": _lights(cam.global_position),
		"actors": _actors(cam.global_position),
	}
	return info


static func _v(v: Vector3) -> Array:
	return [snappedf(v.x, 0.01), snappedf(v.y, 0.01), snappedf(v.z, 0.01)]


func _env() -> Dictionary:
	var env: Environment = bridge.world_env.environment
	return {"ambient": env.ambient_light_color.to_html(), "ambient_energy": env.ambient_light_energy,
		"fog": env.fog_enabled, "fog_color": env.fog_light_color.to_html(),
		"fog_begin_m": env.fog_depth_begin, "fog_end_m": env.fog_depth_end, "emittance": bridge.nif.emittance.to_html()}


## Objects under a 3x3 grid of screen points (triangle-accurate), nearest first.
func _pick_grid(cam: Camera3D) -> Array:
	var vp := bridge.get_viewport().get_visible_rect().size
	var out := []
	for fy in [0.25, 0.5, 0.75]:
		for fx in [0.25, 0.5, 0.75]:
			var sp := Vector2(fx * vp.x, fy * vp.y)
			var from := cam.project_ray_origin(sp)
			var dir := cam.project_ray_normal(sp)
			var best := []
			for root in [bridge.refs_root, bridge._actors_root, bridge._land_root]:
				for mi: MeshInstance3D in root.find_children("*", "MeshInstance3D", true, false):
					if not mi.is_visible_in_tree() or mi.mesh == null: continue
					if (mi.global_transform * mi.get_aabb()).intersects_ray(from, dir) == null: continue
					var inv := mi.global_transform.affine_inverse()
					var tm := mi.mesh.generate_triangle_mesh()
					var r := tm.intersect_ray(inv * from, (inv.basis * dir).normalized()) if tm else {}
					if r.is_empty(): continue
					var d := from.distance_to(mi.global_transform * r.position)
					best.append([d, _describe(mi)])
			best.sort_custom(func(a, b): return a[0] < b[0])
			out.append({"screen": [fx, fy], "hits": best.slice(0, 3).map(func(h): return {"dist_m": snappedf(h[0], 0.01), "object": h[1]})})
	return out


## Ref id, model path, mesh name and material summary for a mesh instance.
func _describe(mi: MeshInstance3D) -> Dictionary:
	var owner_node: Node = mi
	while owner_node.get_parent() and owner_node.get_parent() not in [bridge.refs_root, bridge._actors_root, bridge._land_root]:
		owner_node = owner_node.get_parent()
	var id := String(owner_node.name)
	var d := {"node": id, "mesh": String(mi.name), "nif_diffuse": String(mi.get_meta("fnv_diffuse", ""))}
	if id.is_valid_hex_number() and bridge._refs.has(id.hex_to_int()):
		var e: Dictionary = bridge._refs[id.hex_to_int()]
		d.ref = id; d.base = "%08X" % e.base; d.form_type = e.type; d.model = e.path
	var m := mi.get_surface_override_material(0) if mi.get_surface_override_material_count() > 0 else null
	if m == null and mi.mesh: m = mi.mesh.surface_get_material(0)
	if m is ShaderMaterial:
		d.material = {"shader": m.shader.resource_path, "diffuse": _tex_name(m.get_shader_parameter("tex_diffuse")),
			"has_normal": m.get_shader_parameter("has_normal"), "has_glow": m.get_shader_parameter("has_glow")}
	elif m is StandardMaterial3D:
		d.material = {"standard": true, "diffuse": _tex_name(m.albedo_texture), "transparency": m.transparency, "unshaded": m.shading_mode == 0}
	return d


static func _tex_name(t) -> String:
	return "<none>" if t == null else ("<loaded>" if (t as Texture2D).resource_path == "" else (t as Texture2D).resource_path)


func _nearby(center: Vector3, radius: float) -> Array:
	var out := []
	for id in bridge._refs:
		var e: Dictionary = bridge._refs[id]
		var n: Node3D = e.node
		if n == null: continue
		var dist := n.global_position.distance_to(center)
		if dist <= radius:
			out.append({"ref": "%08X" % id, "base": "%08X" % e.base, "type": e.type, "model": e.path,
				"dist_m": snappedf(dist, 0.01), "visible": n.visible})
	out.sort_custom(func(a, b): return a.dist_m < b.dist_m)
	return out.slice(0, 80)


func _lights(center: Vector3) -> Array:
	var out := []
	for k in bridge._lights:
		var l: Light3D = bridge._lights[k]
		out.append({"pos_m": _v(l.global_position), "dist_m": snappedf(l.global_position.distance_to(center), 0.01),
			"color": l.light_color.to_html(), "energy": l.light_energy, "visible": l.visible})
	out.sort_custom(func(a, b): return a.dist_m < b.dist_m)
	return out.slice(0, 20)


func _actors(center: Vector3) -> Array:
	var out := []
	for id in bridge._actors:
		var a: Node3D = bridge._actors[id]
		var sk: Skeleton3D = a.get_node("Skeleton3D")
		var p := (sk.global_transform * sk.get_bone_global_pose(0)).origin if sk.get_bone_count() > 0 else Vector3.ZERO
		out.append({"ref": "%08X" % id, "dist_m": snappedf(p.distance_to(center), 0.01), "bones": sk.get_bone_count(),
			"meshes": sk.get_child_count(), "parts": a.get_meta("parts").map(func(x): return x[1]),
			"unbound_bones": _unbound(sk), "hand_bones": _bone_dump(sk, ["Hand", "Finger", "Thumb", "ForeTwist", "Forearm"])})
	out.sort_custom(func(a, b): return a.dist_m < b.dist_m)
	return out

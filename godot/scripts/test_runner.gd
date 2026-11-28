class_name TestRunner
extends Node
## Automated in-game test (started by tools/fnv_test.py through environment variables that the
## plugin passes on to Godot). Takes screenshots, runs console commands, writes result.json, quits.
##   FNV_TEST_OUT       output folder (required)
##   FNV_TEST_SHOTS     seconds after the world loaded, e.g. "3,10,25"
##   FNV_TEST_CMDS      console commands separated by ';' (run 2 s apart after the world loaded)
##   FNV_TEST_DURATION  seconds in the world before quitting (default 40)
##   FNV_TEST_LOAD_TIMEOUT  seconds to wait for a world (default 150)

var bridge: Node
var out := ""
var shots: Array = []
var cmds: PackedStringArray = []
var duration := 40.0
var load_timeout := 150.0
var _t := 0.0
var _world_t := -1.0
var _menu_shot := false
var _cmd_i := 0
var _next_cmd := 0.0
var _done := false
var _samples: Array = []


func _ready() -> void:
	out = OS.get_environment("FNV_TEST_OUT")
	for s in OS.get_environment("FNV_TEST_SHOTS").split(",", false): shots.append(float(s))
	cmds = OS.get_environment("FNV_TEST_CMDS").split(";", false)
	if OS.get_environment("FNV_TEST_DURATION") != "": duration = float(OS.get_environment("FNV_TEST_DURATION"))
	if OS.get_environment("FNV_TEST_LOAD_TIMEOUT") != "": load_timeout = float(OS.get_environment("FNV_TEST_LOAD_TIMEOUT"))
	DirAccess.make_dir_recursive_absolute(out)
	print("[test] runner active -> ", out)


func _process(delta: float) -> void:
	if _done: return
	_t += delta
	var connected: bool = bridge._last_frame_no > 0
	if connected and not _menu_shot and _t > 12.0:
		_menu_shot = true
		_shot("menu")
	var in_world: bool = connected and (bridge._lands.size() > 0 or bridge._refs.size() > 30)
	if in_world and _world_t < 0.0:
		_world_t = _t
		_next_cmd = _t + 3.0
		print("[test] world loaded at %.1f s" % _t)
	if _world_t >= 0.0:
		var w := _t - _world_t
		while not shots.is_empty() and w >= float(shots[0]):
			_shot("world_%ds" % int(shots.pop_front()))
		if _cmd_i < cmds.size() and _t >= _next_cmd:
			var c := cmds[_cmd_i].strip_edges(); _cmd_i += 1; _next_cmd = _t + 2.0
			bridge._tcp.put_data(("CON " + c + "\n").to_utf8_buffer())
			print("[test] console: ", c)
		if int(w * 2.0) != int((w - delta) * 2.0):
			_samples.append({"t": snappedf(w, 0.1), "fps": Engine.get_frames_per_second(), "prof": bridge.prof_text})
		if w >= duration: _finish(true)
	elif _t > load_timeout:
		_finish(false)


func _shot(name: String) -> void:
	var img := get_viewport().get_texture().get_image()
	if img: img.save_png(out + "/" + name + ".png")
	print("[test] screenshot ", name)


func _finish(world: bool) -> void:
	_done = true
	if not world: _shot("timeout")
	var r := {
		"world_loaded": world, "world_loaded_at_s": _world_t,
		"refs": bridge._refs.size(), "lands": bridge._lands.size(), "actors": bridge._actors.size(),
		"first_person": bridge._actors.has(bridge.FP_ID), "interior": bridge._interior,
		"worldspace": "%08X" % bridge._ws_id, "cell": "%08X" % bridge._cell_id,
		"scene_shaders": bridge.scene_shaders, "samples": _samples,
		"cache": bridge.model_cache.status() if bridge.model_cache else "",
	}
	var f := FileAccess.open(out + "/result.json", FileAccess.WRITE)
	f.store_string(JSON.stringify(r, "  ")); f.close()
	print("[test] done, world=", world)
	bridge._tcp.put_data("QUIT\n".to_utf8_buffer())
	await get_tree().create_timer(1.0).timeout
	get_tree().quit()

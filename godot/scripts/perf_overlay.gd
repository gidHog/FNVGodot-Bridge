class_name PerfOverlay
extends CanvasLayer
## Live in-Godot performance HUD with rolling FPS, 1% Low FPS, 0.1% Low FPS, frametime (ms),
## CPU/GPU render times, 3D internal vs UI resolution, draw calls, primitives, VRAM, and a
## live 180-frame frametime graph. Toggle/cycle with F3 (or from the F10 Graphics Options menu).
## Lives on CanvasLayer 20 at native window resolution, independent of 3D resolution scaling.

enum Mode { OFF = 0, DETAILED = 1, COMPACT = 2 }

const RING_CAP := 1000         # rolling frametime window (~4-16 s depending on framerate)
const GRAPH_LEN := 180         # live frametime sparkline bars
const REFRESH_SEC := 0.20      # text refresh interval so numbers stay readable

var mode: int = Mode.DETAILED:
	set(v):
		mode = clampi(v, 0, 2)
		visible = mode != Mode.OFF
		if _panel: _panel.queue_redraw()

var _panel: _PerfControl
var _ring := PackedFloat32Array()
var _ring_head := 0
var _ring_count := 0
var _graph := PackedFloat32Array()
var _graph_head := 0
var _last_usec := 0
var _warmup_frames := 0
var _accum_t := 0.0

# Computed metrics
var fps_avg := 0.0
var fps_1pct := 0.0
var fps_01pct := 0.0
var ft_ms := 0.0
var cpu_ms := 0.0
var gpu_ms := 0.0
var draws := 0
var prims_k := 0
var vram_mb := 0
var res_text := ""


func _init() -> void:
	layer = 20
	name = "PerfOverlay"


func _ready() -> void:
	_ring.resize(RING_CAP)
	_graph.resize(GRAPH_LEN)
	var vp_rid := get_viewport().get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(vp_rid, true)
	_panel = _PerfControl.new(self)
	add_child(_panel)
	_last_usec = Time.get_ticks_usec()


func cycle_mode() -> int:
	# DETAILED -> COMPACT -> OFF -> DETAILED
	match mode:
		Mode.DETAILED: mode = Mode.COMPACT
		Mode.COMPACT: mode = Mode.OFF
		_: mode = Mode.DETAILED
	return mode


func reset_history() -> void:
	_ring_head = 0
	_ring_count = 0
	_graph.fill(0.0)


func _process(delta: float) -> void:
	var now := Time.get_ticks_usec()
	var dt_ms := float(now - _last_usec) / 1000.0
	_last_usec = now
	if _warmup_frames < 12:
		_warmup_frames += 1
		return
	# Ignore single loading-screen freeze > 350 ms so 1% low reflects live rendering
	if dt_ms > 0.05 and dt_ms < 350.0:
		_ring[_ring_head] = dt_ms
		_ring_head = (_ring_head + 1) % RING_CAP
		if _ring_count < RING_CAP: _ring_count += 1
		_graph[_graph_head] = dt_ms
		_graph_head = (_graph_head + 1) % GRAPH_LEN

	if mode == Mode.OFF: return
	_accum_t += delta
	if _accum_t >= REFRESH_SEC or _ring_count == 1:
		_accum_t = 0.0
		_recompute_stats()
	if mode == Mode.DETAILED or _accum_t == 0.0:
		_panel.queue_redraw()


func _recompute_stats() -> void:
	if _ring_count == 0: return
	# Use a rolling 5-second window (up to RING_CAP frames) for 1% / 0.1% lows, and ~1.0s for avg FPS
	var win_list := PackedFloat32Array()
	var win_ms := 0.0
	var recent_sum := 0.0
	var recent_n := 0
	for i in _ring_count:
		var idx := (_ring_head - 1 - i + RING_CAP) % RING_CAP
		var v := _ring[idx]
		if win_ms < 5000.0 or win_list.size() < 30:
			win_list.append(v)
			win_ms += v
		if recent_sum < 1000.0 or recent_n < 15:
			recent_sum += v
			recent_n += 1
	ft_ms = recent_sum / float(maxi(recent_n, 1))
	fps_avg = 1000.0 / maxf(ft_ms, 0.001)

	var n := win_list.size()
	win_list.sort()
	var k1 := maxi(1, int(ceil(float(n) * 0.01)))
	var sum1 := 0.0
	for i in range(n - k1, n): sum1 += win_list[i]
	fps_1pct = 1000.0 / maxf(sum1 / float(k1), 0.001)

	var k01 := maxi(1, int(ceil(float(n) * 0.001)))
	var sum01 := 0.0
	for i in range(n - k01, n): sum01 += win_list[i]
	fps_01pct = 1000.0 / maxf(sum01 / float(k01), 0.001)

	var vp := get_viewport()
	var vp_rid := vp.get_viewport_rid()
	cpu_ms = RenderingServer.viewport_get_measured_render_time_cpu(vp_rid) + RenderingServer.get_frame_setup_time_cpu()
	gpu_ms = RenderingServer.viewport_get_measured_render_time_gpu(vp_rid)
	draws = RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
	prims_k = RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME) / 1000
	vram_mb = RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_VIDEO_MEM_USED) / (1024 * 1024)

	var win_sz := vp.get_visible_rect().size
	var sc := vp.scaling_3d_scale
	var rw := maxi(1, roundi(win_sz.x * sc))
	var rh := maxi(1, roundi(win_sz.y * sc))
	var up_name := "Native"
	if absf(sc - 1.0) > 0.005 or vp.scaling_3d_mode != Viewport.SCALING_3D_MODE_BILINEAR:
		match vp.scaling_3d_mode:
			Viewport.SCALING_3D_MODE_FSR2: up_name = "FSR2 %d%%" % roundi(sc * 100.0)
			Viewport.SCALING_3D_MODE_FSR: up_name = "FSR1 %d%%" % roundi(sc * 100.0)
			_: up_name = "%d%%" % roundi(sc * 100.0)
	res_text = "%dx%d (%s)" % [rw, rh, up_name]


class _PerfControl extends Control:
	var owner_hud: PerfOverlay
	var _font: SystemFont

	func _init(p_owner: PerfOverlay) -> void:
		owner_hud = p_owner
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		_font = SystemFont.new()
		_font.font_names = PackedStringArray(["Cascadia Mono", "Consolas", "Lucida Console", "Monospace"])
		_font.antialiasing = TextServer.FONT_ANTIALIASING_GRAY

	static func _fps_color(fps: float) -> Color:
		if fps >= 58.0: return Color(0.42, 0.96, 0.52)
		if fps >= 35.0: return Color(1.0, 0.78, 0.28)
		return Color(1.0, 0.36, 0.32)

	func _draw() -> void:
		if owner_hud.mode == PerfOverlay.Mode.OFF: return
		var y0 := 14.0
		var amber := Color(1.0, 0.74, 0.28)
		var dim := Color(0.76, 0.78, 0.82)
		var bg := Color(0.05, 0.06, 0.08, 0.82)
		var border := Color(1.0, 0.72, 0.26, 0.45)

		if owner_hud.mode == PerfOverlay.Mode.COMPACT:
			var txt := "FPS %3.0f  |  1%% Low %3.0f  |  0.1%% %3.0f  |  %.2f ms" % [
				owner_hud.fps_avg, owner_hud.fps_1pct, owner_hud.fps_01pct, owner_hud.ft_ms]
			var sz := _font.get_string_size(txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 14)
			var cw := sz.x + 20.0
			var cx0 := maxf(14.0, size.x - cw - 14.0)
			var r_c := Rect2(cx0, y0, cw, 28.0)
			draw_rect(r_c, bg, true)
			draw_rect(r_c, border, false, 1.0)
			draw_string(_font, Vector2(cx0 + 10.0, y0 + 19.0), txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 14, _fps_color(owner_hud.fps_avg))
			return

		# DETAILED card + frametime graph (top-right corner so FNV top-left notifications stay clear)
		var w := 320.0
		var h := 148.0
		var x0 := maxf(14.0, size.x - w - 14.0)
		var r := Rect2(x0, y0, w, h)
		draw_rect(r, bg, true)
		draw_rect(r, border, false, 1.0)

		# Header row: large FPS + frametime + hotkey hints
		var fps_str := "%d FPS" % roundi(owner_hud.fps_avg)
		draw_string(_font, Vector2(x0 + 10.0, y0 + 23.0), fps_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 18, _fps_color(owner_hud.fps_avg))
		draw_string(_font, Vector2(x0 + 108.0, y0 + 22.0), "%.2f ms" % owner_hud.ft_ms, HORIZONTAL_ALIGNMENT_LEFT, -1, 14, Color(0.92, 0.94, 0.96))
		draw_string(_font, Vector2(x0 + w - 130.0, y0 + 20.0), "[F3 HUD | F10 Opts]", HORIZONTAL_ALIGNMENT_LEFT, -1, 11, amber)

		# Row 2: 1% Low & 0.1% Low
		draw_string(_font, Vector2(x0 + 10.0, y0 + 42.0), "1% Low:", HORIZONTAL_ALIGNMENT_LEFT, -1, 13, dim)
		draw_string(_font, Vector2(x0 + 74.0, y0 + 42.0), "%.1f" % owner_hud.fps_1pct, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, _fps_color(owner_hud.fps_1pct))
		draw_string(_font, Vector2(x0 + 138.0, y0 + 42.0), "0.1% Low:", HORIZONTAL_ALIGNMENT_LEFT, -1, 13, dim)
		draw_string(_font, Vector2(x0 + 218.0, y0 + 42.0), "%.1f" % owner_hud.fps_01pct, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, _fps_color(owner_hud.fps_01pct))

		# Row 3: CPU / GPU / VRAM
		var cg := "CPU %.1f ms   GPU %.1f ms   VRAM %d MB" % [owner_hud.cpu_ms, owner_hud.gpu_ms, owner_hud.vram_mb]
		draw_string(_font, Vector2(x0 + 10.0, y0 + 60.0), cg, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, dim)

		# Row 4: 3D Res + Draws + Prims
		var rd_txt := "3D %s  |  %d draws  %dk tris" % [owner_hud.res_text, owner_hud.draws, owner_hud.prims_k]
		draw_string(_font, Vector2(x0 + 10.0, y0 + 77.0), rd_txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color(0.84, 0.80, 0.70))

		# Frametime sparkline graph (0..50 ms range, 16.67 ms = 60 FPS guide line)
		var gx := x0 + 10.0
		var gy := y0 + 86.0
		var gw := w - 20.0
		var gh := 52.0
		draw_rect(Rect2(gx, gy, gw, gh), Color(0.02, 0.025, 0.035, 0.85), true)
		var y60 := gy + gh - clampf(16.67 / 40.0, 0.0, 1.0) * gh
		var y120 := gy + gh - clampf(8.33 / 40.0, 0.0, 1.0) * gh
		draw_line(Vector2(gx, y60), Vector2(gx + gw, y60), Color(0.4, 0.9, 0.5, 0.28), 1.0)
		draw_line(Vector2(gx, y120), Vector2(gx + gw, y120), Color(0.4, 0.75, 1.0, 0.22), 1.0)

		var bar_w := gw / float(PerfOverlay.GRAPH_LEN)
		for i in PerfOverlay.GRAPH_LEN:
			var idx := (owner_hud._graph_head + i) % PerfOverlay.GRAPH_LEN
			var ms := owner_hud._graph[idx]
			if ms <= 0.0: continue
			var bh := clampf(ms / 40.0, 0.04, 1.0) * gh
			var bc := Color(0.38, 0.92, 0.48, 0.88) if ms <= 17.5 else (Color(1.0, 0.76, 0.25, 0.9) if ms <= 33.4 else Color(1.0, 0.32, 0.28, 0.95))
			draw_rect(Rect2(gx + float(i) * bar_w, gy + gh - bh, maxf(bar_w, 1.0), bh), bc, true)
		draw_rect(Rect2(gx, gy, gw, gh), Color(1.0, 1.0, 1.0, 0.14), false, 1.0)
		draw_string(_font, Vector2(gx + 4.0, gy + 11.0), "16.7ms (60)", HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Color(0.55, 0.9, 0.6, 0.65))

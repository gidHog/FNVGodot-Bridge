class_name FnvHud
extends Control
## Native Godot HUD (no capture): HP + compass bottom-left, AP bottom-right, crosshair and
## activation prompt, from the game's live data (protocol CH_HUD). Restyle freely in Godot.

const AMBER := Color(1.0, 0.71, 0.26)
const AMBER_DIM := Color(1.0, 0.71, 0.26, 0.35)

var hp := 0.0; var hp_max := 1.0
var ap := 0.0; var ap_max := 1.0
var target := ""
var heading_deg := 0.0   # 0 = north, clockwise
var font: Font


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	font = ThemeDB.fallback_font


func apply(p: PackedByteArray, o: int) -> bool:
	hp = p.decode_float(o); hp_max = maxf(p.decode_float(o + 4), 1.0)
	ap = p.decode_float(o + 8); ap_max = maxf(p.decode_float(o + 12), 1.0)
	var menu := p[o + 16] == 1
	var n := p.decode_u16(o + 20)
	target = p.slice(o + 22, o + 22 + n).get_string_from_ascii()
	queue_redraw()
	return menu


func set_heading(cam_forward: Vector3) -> void:
	# Godot -Z = game north (+Y); heading clockwise from north
	heading_deg = fposmod(rad_to_deg(atan2(cam_forward.x, -cam_forward.z)), 360.0)
	queue_redraw()


func _draw() -> void:
	var s := size
	var fs := int(s.y * 0.028)
	# crosshair
	var c := s * 0.5
	for d in [Vector2(1, 0), Vector2(-1, 0), Vector2(0, 1), Vector2(0, -1)]:
		draw_line(c + d * 4.0, c + d * 10.0, AMBER, 2.0)
	if target != "":
		_text_c("E) Talk / Use", c + Vector2(0, s.y * 0.30), fs, AMBER)
		_text_c(target, c + Vector2(0, s.y * 0.30 + fs * 1.2), fs, AMBER)
	# HP (bottom-left) with compass
	var bw := s.x * 0.2
	var hp_pos := Vector2(s.x * 0.035, s.y * 0.88)
	draw_string(font, hp_pos + Vector2(0, -6), "HP", HORIZONTAL_ALIGNMENT_LEFT, -1, fs, AMBER)
	_bar(hp_pos + Vector2(fs * 1.6, -fs * 0.7), bw, fs * 0.55, hp / hp_max)
	_compass(Vector2(hp_pos.x, hp_pos.y + fs * 0.5), bw + fs * 1.6, fs)
	# AP (bottom-right)
	var ap_pos := Vector2(s.x * 0.965 - bw - fs * 1.6, s.y * 0.88)
	_bar(ap_pos + Vector2(0, -fs * 0.7), bw, fs * 0.55, ap / ap_max)
	draw_string(font, ap_pos + Vector2(bw + 6, -6), "AP", HORIZONTAL_ALIGNMENT_LEFT, -1, fs, AMBER)


func _bar(pos: Vector2, w: float, h: float, frac: float) -> void:
	draw_rect(Rect2(pos, Vector2(w, h)), AMBER_DIM, false, 2.0)
	var ticks := 20
	for i in int(clampf(frac, 0.0, 1.0) * ticks):
		draw_rect(Rect2(pos + Vector2(2 + i * (w - 4) / ticks, 2), Vector2((w - 4) / ticks - 2, h - 4)), AMBER)


func _compass(pos: Vector2, w: float, fs: int) -> void:
	draw_line(pos, pos + Vector2(w, 0), AMBER, 2.0)
	var labels := {0: "N", 45: "NE", 90: "E", 135: "SE", 180: "S", 225: "SW", 270: "W", 315: "NW"}
	var span := 90.0   # degrees visible across the strip
	for deg in labels:
		var dd := fposmod(float(deg) - heading_deg + 180.0, 360.0) - 180.0
		if absf(dd) > span * 0.5: continue
		var x := pos.x + w * 0.5 + dd / span * w
		draw_line(Vector2(x, pos.y), Vector2(x, pos.y + fs * 0.4), AMBER, 2.0)
		_text_c(labels[deg], Vector2(x, pos.y + fs * 1.4), int(fs * 0.8), AMBER)
	draw_line(Vector2(pos.x + w * 0.5, pos.y - fs * 0.4), Vector2(pos.x + w * 0.5, pos.y + fs * 0.6), Color.WHITE, 2.0)


func _text_c(t: String, at: Vector2, fs: int, col: Color) -> void:
	var tw := font.get_string_size(t, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
	draw_string(font, at - Vector2(tw * 0.5, 0), t, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, col)

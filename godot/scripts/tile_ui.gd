class_name TileUI
extends Control
## Renders the game's entire UI natively in Godot: HUD, main menu, options, Pip-Boy, dialogue,
## inventory, map, loading screens and mod menus. The plugin mirrors the visible tile tree
## (protocol CH_TILES) and the game keeps running the menu logic and input.

# FNV font ids -> pixel size in the game's 960-high UI space (Monofonto family approximations)
const FONT_PX := {0: 24, 1: 24, 2: 20, 3: 30, 4: 22, 5: 18, 6: 16, 7: 34, 8: 20}
# system colors (Fallout.ini defaults): 1 HUD main, 2 HUD alt, 3 terminal, 4 Pip-Boy, 5 menu
const SYS_COLORS := {1: Color8(255, 182, 66), 2: Color8(255, 67, 42), 3: Color8(26, 255, 128), 4: Color8(255, 182, 66), 5: Color8(255, 182, 66)}

var nif: NifLoader
var items: Array = []      # [kind, font, justify, x, y, w, h, alpha, depth, wrap, color, text]
var game_size := Vector2(1280, 720)   # window size (unused for layout)
var ui_size := Vector2(1706.7, 960)
var ui_flags := 0                      # bit 0: Pip-Boy menus are up; bits 1-3: STATS/ITEMS/DATA page
# Pip-Boy local map (UI units): the map image tile and the player arrow on it
var local_map_shown := false
var map_rect := Rect2()
var map_cursor := Rect2()
var pip_mode := false                  # drawing onto the Pip-Boy screen (UI region 1024x768 at the origin)
const PIP_REGION := Vector2(1024, 768)   # FNV's native Pip-Boy UI canvas (IM_Background wh = 1024x768)
var font: Font


func _init(p_nif: NifLoader) -> void:
	nif = p_nif


var _glow: TileUI   # the game's GLOW_BRANCH copy: drawn soft and additive behind foreground notches
var _has_pinwheel := false


func _process(_dt: float) -> void:
	if _has_pinwheel: queue_redraw()


func _ready() -> void:
	if nif != null and get_meta("is_glow", false) == false:
		_glow = TileUI.new(nif)
		_glow.set_meta("is_glow", true)
		_glow.show_behind_parent = true
		var m := CanvasItemMaterial.new(); m.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD
		_glow.material = m
		_glow.modulate = Color(1, 1, 1, 0.14)
		add_child(_glow)
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR   # crisp: mipmaps blurred UI art scaled to ~0.75x
	texture_repeat = CanvasItem.TEXTURE_REPEAT_ENABLED  # tiled meter segments
	var sf := SystemFont.new()
	sf.font_names = PackedStringArray(["Monofonto", "Share Tech Mono", "Consolas", "Lucida Console"])
	sf.antialiasing = TextServer.FONT_ANTIALIASING_GRAY
	sf.hinting = TextServer.HINTING_NORMAL
	sf.subpixel_positioning = TextServer.SUBPIXEL_POSITIONING_DISABLED
	font = sf


## Texture atlases (textures\interface\*.tai): most UI images are sub-rectangles of a shared
## sheet. Lines: "<image>\t\t<atlas>.dds, <idx>, 2D, <u>, <v>, <depth>, <w>, <h>" (normalized).
static var _atlas := {}   # normalized image path / basename -> [atlas path, Rect2 normalized]
static var _atlas_ready := false


func _load_atlases() -> void:
	_atlas_ready = true
	for a in nif.vfs.archives:
		for k in a.entries:
			if not k.ends_with(".tai"): continue
			var dir: String = String(k).get_base_dir()
			for line in nif.vfs.read(k).get_string_from_ascii().split(char(10)):
				line = line.strip_edges()
				if line == "" or line.begins_with("#"): continue
				var tab := line.find(char(9))
				if tab < 0: continue
				var img := FNVFileSystem.normalize(line.substr(0, tab).strip_edges())
				var f := line.substr(tab).strip_edges().split(",")
				if f.size() < 8: continue
				var atlas_file: String = dir + char(92) + f[0].strip_edges().get_file()
				var r := Rect2(float(f[3]), float(f[4]), float(f[6]), float(f[7]))
				var key := img.trim_prefix("textures" + char(92))
				_atlas[key] = [atlas_file, r]
				if not _atlas.has(key.get_file()): _atlas[key.get_file()] = [atlas_file, r]
	print("[ui] atlas entries: ", _atlas.size())


func _atlas_entry(path: String) -> Array:
	var key := FNVFileSystem.normalize(path).trim_prefix("textures" + char(92))
	if _atlas.has(key): return _atlas[key]
	return _atlas.get(key.get_file(), [])


## Control placeholders in game text ("To enter VATS, &sUActnVats;."): the game substitutes the
## bound key when it draws the text. PC default bindings (rebound keys still show the default).
const ACTION_KEYS := {
	"forward": "W", "back": "S", "slideleft": "A", "slideright": "D", "activate": "E",
	"attack": "Left Mouse", "aim": "Right Mouse", "block": "Right Mouse", "jump": "Space",
	"sneak": "Ctrl", "run": "Shift", "alwaysrun": "Caps Lock", "autorun": "Q", "readyitem": "R",
	"ready": "R", "reload": "R", "togglepov": "F", "menumode": "Tab", "pipboy": "Tab",
	"vats": "V", "wait": "T", "restmenu": "T", "grab": "Z", "quicksave": "F5", "quickload": "F9",
	"ammoswap": "2", "hotkey1": "1", "hotkey2": "2", "hotkey3": "3", "hotkey4": "4",
	"hotkey5": "5", "hotkey6": "6", "hotkey7": "7", "hotkey8": "8", "journal": "Tab",
}
static var _action_re: RegEx


static func _resolve_actions(t: String) -> String:
	if _action_re == null:
		_action_re = RegEx.new(); _action_re.compile("&sUActn([A-Za-z0-9]+);")
	for m in _action_re.search_all(t):
		var key: String = ACTION_KEYS.get(m.get_string(1).to_lower(), m.get_string(1))
		t = t.replace(m.get_string(0), "press " + key)
	return t


func apply(p: PackedByteArray, o: int) -> void:
	if not _atlas_ready: _load_atlases()
	var n := p.decode_u32(o)
	ui_size = Vector2(p.decode_float(o + 4), p.decode_float(o + 8))
	if ui_size.y <= 0.0: ui_size = Vector2(1706.7, 960)
	ui_flags = p.decode_u32(o + 12)
	o += 16
	var out := []
	var glow_out := []
	var has_map := false
	var has_pw := false
	for i in n:
		# bounds-checked: a malformed/mismatched message must never break the UI (black screen)
		if o + 70 > p.size(): break
		var kind := p[o]; var fnt := p[o + 1]; var just := p[o + 2]
		var f := p.slice(o + 4, o + 4 + 28).to_float32_array()
		var col := Color8(p[o + 32], p[o + 33], p[o + 34])
		var glow := (p[o + 35] & 1) != 0
		var screen_space := (p[o + 35] & 2) != 0   # full-screen menu over the open Pip-Boy (travel prompt)
		col *= SYS_COLORS.get(int(p[o + 3]), Color.WHITE)
		var ex := p.slice(o + 36, o + 68).to_float32_array()   # zoom, tile, cropx, cropy, clip x/y/w/h
		o += 68
		var tl := p.decode_u16(o)
		if o + 2 + tl > p.size(): break
		var text := p.slice(o + 2, o + 2 + tl).get_string_from_ascii(); o += 2 + tl
		if text.contains("&sUActn"): text = _resolve_actions(text)
		var item := [kind, fnt, just, f[0], f[1], f[2], f[3], f[4], f[5], f[6], col, text,
			ex[0], ex[1], ex[2], ex[3], Rect2(ex[4], ex[5], ex[6], ex[7]), screen_space]
		if kind == 1 and text == "localmap:": map_rect = Rect2(f[0], f[1], f[2], f[3]); has_map = true
		elif kind == 1 and text == "pinwheel:": has_pw = true
		elif kind == 1 and text.to_lower().ends_with("glow_cursor.dds"): map_cursor = Rect2(f[0], f[1], f[2], f[3])
		# GLOW_BRANCH content (most of the Pip-Boy menus) is drawn normally AND as the soft glow
		# (skip pipboy.dds background and font 7 Baked-in_Monofonto_Large which has its own shadow)
		out.append(item)
		if glow and not (kind == 1 and text.to_lower().ends_with("pipboy.dds")) and not (kind == 2 and fnt == 7):
			glow_out.append(item)
	out.sort_custom(func(a, b): return a[8] < b[8])   # depth
	glow_out.sort_custom(func(a, b): return a[8] < b[8])
	items = out
	local_map_shown = has_map
	_has_pinwheel = has_pw
	_glow.items = glow_out
	_glow.ui_size = ui_size
	_glow.pip_mode = pip_mode
	queue_redraw(); _glow.queue_redraw()


func _draw() -> void:
	var area := PIP_REGION if pip_mode else ui_size
	var sc := minf(size.y / area.y, size.x / area.x)
	var off := (size - area * sc) * 0.5   # centred, uniform scale (Pip-Boy screen and full screen)
	for it in items:
		# Pip-Boy open: the mouse cursor lives in real screen space (the game hit-tests the 3D
		# STATS/ITEMS/DATA buttons below the glass with it) -> drawn by the screen overlay instead
		if pip_mode and it[0] == 1 and String(it[11]).to_lower().ends_with("cursor.dds"):
			continue
		if pip_mode and it.size() > 17 and it[17]: continue   # drawn in screen space (bridge._update_pip_cursor)
		# whole pixels: fractional positions smeared text and UI art
		var rect := Rect2(Vector2(off.x + it[3] * sc, off.y + it[4] * sc).round(), Vector2(it[5] * sc, it[6] * sc).round())
		var col: Color = it[10]
		col.a = clampf(it[7], 0.0, 1.0)
		if it[0] == 1:
			_draw_image(it, off, sc, col)
		else:
			if it.size() > 16:
				var tclip: Rect2 = it[16]
				# an empty clip (entry scrolled out of its list) hides it: a zero-height rectangle lies at
				# the text's own y, so the point test alone let every scrolled-out row through
				if tclip.size.x >= 0.0 and (tclip.size.x <= 0.0 or tclip.size.y <= 0.0 or not tclip.grow(2.0).has_point(Vector2(it[3], it[4]))): continue
			var px := maxi(int(FONT_PX.get(int(it[1]), 20) * sc), 6)
			# x is the anchor: left edge (1), center (2) or right edge (4); never clip
			var wrap := float(it[9]) * sc
			var lines: PackedStringArray = String(it[11]).replace(char(13), "").split(char(10))
			var bf := FnvBitmapFont.get_font(int(it[1]), nif.vfs) if nif else null
			if bf:
				# the game's own font: exact glyph widths, spacing and line height
				var y := rect.position.y
				for line in lines:
					var parts := [line]
					if wrap > 0.0: parts = _wrap_bitmap(line, float(it[9]), bf)
					for l in parts:
						var w := bf.measure(l) * sc
						var x := rect.position.x
						match int(it[2]):
							2: x -= w * 0.5
							4: x -= w
						bf.draw(self, Vector2(x, y), l, sc, col)
						y += bf.line_height * sc
				continue
			var y := rect.position.y + font.get_ascent(px)
			var lh := font.get_height(px)
			for line in lines:
				var parts := [line]
				if wrap > 0.0: parts = _wrap(line, wrap, px)
				for l in parts:
					var w := font.get_string_size(l, HORIZONTAL_ALIGNMENT_LEFT, -1, px).x
					var x := rect.position.x
					match int(it[2]):
						2: x -= w * 0.5
						4: x -= w
					draw_string(font, Vector2(x, y).round(), l, HORIZONTAL_ALIGNMENT_LEFT, -1, px, col)
					y += lh


## UI images like the game: stretched by default; with zoom (percent) or tile set they show the
## texture at that scale, cropped (cropoffset) or repeated - meters reveal only part of their
## segments. A clipping ancestor cuts them off at its rectangle.
## Camera heading in degrees clockwise from north (set by the bridge every frame; < 0: unknown).
## The game turns the HUD compass by editing the strip image's texture coordinates directly - no
## tile trait carries it (the dump says crop=0), so the strip froze at N..E without this.
static var compass_heading := -1.0


func _draw_image(it: Array, off: Vector2, sc: float, col: Color) -> void:
	if String(it[11]) == "pinwheel:":
		# LoadingMenu's 3D spinning roulette wheel (Interface\Circular Loading\loading01.nif)
		var tw := _ui_texture("textures\\interface\\loading\\load_roulette_wheel.dds")
		var tb := _ui_texture("textures\\interface\\loading\\load_roulette_bars.dds")
		var tp := _ui_texture("textures\\interface\\loading\\load_roulette_ball.dds")
		if tw == null: return
		var sz_px := Vector2(maxf(float(it[5]), 54.0), maxf(float(it[6]), 54.0)) * sc
		var ctr := off + Vector2(float(it[3]), float(it[4])) * sc + sz_px * 0.5
		var half := Rect2(-sz_px * 0.5, sz_px)
		var t_sec := float(Time.get_ticks_msec()) * 0.001
		draw_set_transform(ctr, fmod(t_sec * 1.65, TAU), Vector2.ONE)
		draw_texture_rect(tw, half, false, col)
		if tb:
			draw_set_transform(ctr, 0.0, Vector2.ONE)
			draw_texture_rect(tb, half, false, col)
		if tp:
			draw_set_transform(ctr, -fmod(t_sec * 2.9, TAU), Vector2.ONE)
			var bsz := sz_px * Vector2(0.14, 0.52)
			draw_texture_rect(tp, Rect2(Vector2(-bsz.x * 0.5, -bsz.y * 0.92), bsz), false, col)
		draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
		return
	if it.size() < 17: it = it + [-1.0, 0.0, 0.0, 0.0, Rect2(0, 0, -1, -1)]
	var tex: Texture2D = null
	var src := Rect2()
	var ae := _atlas_entry(it[11])
	if not ae.is_empty():
		tex = _ui_texture(ae[0])
		if tex:
			var nr: Rect2 = ae[1]
			src = Rect2(nr.position * Vector2(tex.get_size()), nr.size * Vector2(tex.get_size()))
	elif String(it[11]) == "localmap:":
		tex = LocalMap.instance.get_texture() if LocalMap.instance else null   # Godot's own local map
		if tex: src = Rect2(Vector2.ZERO, Vector2(tex.get_size()))
	elif String(it[11]).begins_with("fos:"):
		tex = SaveShot.texture_for(String(it[11]).substr(4))   # picture of the selected save
		if tex: src = Rect2(Vector2.ZERO, Vector2(tex.get_size()))
	else:
		tex = _ui_texture(it[11])
		if tex: src = Rect2(Vector2.ZERO, Vector2(tex.get_size()))
	if tex == null: return
	var dst := Rect2(it[3], it[4], it[5], it[6])          # UI units
	if dst.size.x <= 0.0 or dst.size.y <= 0.0: dst.size = src.size
	var zoom: float = it[12]; var tiled: bool = float(it[13]) > 0.5
	var crop := Vector2(it[14], it[15])
	if (tiled or zoom > 0.0) and not ae.is_empty():
		# repeating an atlas sub-rectangle would bleed into its neighbours: use the icon alone
		tex = _atlas_sub(tex, src)
		src = Rect2(Vector2.ZERO, Vector2(tex.get_size()))
	if compass_heading >= 0.0 and String(it[11]).to_lower().ends_with("comp_direction_strip.dds"):
		# 1024 px strip = 360 degrees, N at x 0 (N I NE E SE S SW W NW N): heading at the window centre
		var z2 := (zoom / 100.0) if zoom > 0.0 else 1.0
		var tw := src.size.x   # the strip (its own texture or atlas sub-image)
		var span := dst.size.x / z2
		var x0 := fposmod(compass_heading / 360.0 * tw - span * 0.5, tw)
		var first := minf(span, tw - x0)
		var r1 := Rect2(off + dst.position * sc, Vector2(first * z2, dst.size.y) * sc)
		draw_texture_rect_region(tex, Rect2(r1.position.round(), r1.size.round()), Rect2(src.position.x + x0, src.position.y, first, dst.size.y / z2), col)
		if first < span:   # wraps past N: the rest from the strip's start
			var r2 := Rect2(off + (dst.position + Vector2(first * z2, 0.0)) * sc, Vector2((span - first) * z2, dst.size.y) * sc)
			draw_texture_rect_region(tex, Rect2(r2.position.round(), r2.size.round()), Rect2(src.position.x, src.position.y, span - first, dst.size.y / z2), col)
		return
	var tex_bounds := src
	if tiled or zoom > 0.0:
		var z := (zoom / 100.0) if zoom > 0.0 else 1.0
		# In FNV TileImage, cropx/cropy are in scaled UI units (see MapMarkerTemplate in map_menu.xml:
		# zoom = width / 34 * 100, cropx = zoom / 100 * 14 -> crop / z = 14 source texels).
		src = Rect2(src.position + crop / z, dst.size / z)
		if not tiled:
			src = src.intersection(tex_bounds)
			if src.size.x <= 0.0 or src.size.y <= 0.0: return
	elif crop != Vector2.ZERO:
		# zoom < 0 (&scale;): texture is scaled to dst.size (e.g. IM_ItemIcon 256x256 -> 380x380 with
		# cropx=20 UI px). Convert crop to source texels and trim symmetrically without repeating.
		var zx := maxf(dst.size.x / maxf(src.size.x, 1.0), 1e-4)
		var zy := maxf(dst.size.y / maxf(src.size.y, 1.0), 1e-4)
		var c_src := Vector2(crop.x / zx, crop.y / zy).clamp(Vector2.ZERO, src.size * 0.45)
		src = Rect2(src.position + c_src, src.size - c_src * 2.0)
	# clip against the nearest clipping ancestor
	var clip: Rect2 = it[16]
	if clip.size.x >= 0.0:
		var cut := dst.intersection(clip)
		if cut.size.x <= 0.0 or cut.size.y <= 0.0: return
		var k := src.size / dst.size
		src = Rect2(src.position + (cut.position - dst.position) * k, cut.size * k)
		dst = cut
	var r := Rect2(off + dst.position * sc, dst.size * sc)
	r = Rect2(r.position.round(), r.size.round())
	draw_texture_rect_region(tex, r, src, col)


static var _sub_cache := {}
## Strong references to UI textures. NifLoader caches textures only weakly, so a texture that is
## referenced by nothing but a queued draw call was freed before the frame rendered: every UI image
## drew as a solid white (tinted) box. The UI uses a few dozen textures, so keeping them all is cheap.
static var _ui_tex := {}


func _ui_texture(path: String) -> Texture2D:
	if _ui_tex.has(path): return _ui_tex[path]
	var t := nif.get_texture(path)
	_ui_tex[path] = t
	return t


func _atlas_sub(tex: Texture2D, src: Rect2) -> Texture2D:
	var key := str(tex.get_rid()) + str(src)
	if _sub_cache.has(key): return _sub_cache[key]
	var img := tex.get_image()
	if img == null: return tex
	if img.is_compressed(): img.decompress()
	var t := ImageTexture.create_from_image(img.get_region(Rect2i(src)))
	_sub_cache[key] = t
	return t


func _wrap_bitmap(line: String, width: float, bf: FnvBitmapFont) -> Array:
	var out := []
	var cur := ""
	for word in line.split(" "):
		var t := word if cur == "" else cur + " " + word
		if cur != "" and bf.measure(t) > width:
			out.append(cur); cur = word
		else:
			cur = t
	out.append(cur)
	return out


func _wrap(line: String, width: float, px: int) -> Array:
	var out := []
	var cur := ""
	for word in line.split(" "):
		var t := word if cur == "" else cur + " " + word
		if cur != "" and font.get_string_size(t, HORIZONTAL_ALIGNMENT_LEFT, -1, px).x > width:
			out.append(cur); cur = word
		else:
			cur = t
	out.append(cur)
	return out

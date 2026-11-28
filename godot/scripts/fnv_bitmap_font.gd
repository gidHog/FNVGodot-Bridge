class_name FnvBitmapFont
extends RefCounted
## The game's own bitmap fonts (textures\fonts\*.fnt + glyph sheet), so UI text has exactly the
## game's letter widths, spacing and line height. Font ids 1-9 come from Fallout.ini sFontFile_N
## (font mods keep working). .fnt layout (JIP FontInfo::BufferData, 0x3928 bytes):
##   float lineHeight; u32 numTextures; {u32; char name[0x20]} textures[8];
##   glyph[256] of 14 floats: texIdx, uv TL/TR/BL/BR (x,y), width, height, leftMod, widthMod,
##   top-to-baseline (glyph top sits that far above the line's baseline)
## Glyph sheets: <name>.dds, or <name>.tex = u32 w, u32 h + raw RGBA8.

const DEFAULT_FILES := {
	1: "Glow_Monofonto_Large.fnt", 2: "Monofonto_Large.fnt", 3: "Glow_Monofonto_Medium.fnt",
	4: "Monofonto_VeryLarge02_Dialogs2.fnt", 5: "Fixedsys_Comp_uniform_width.fnt",
	6: "Glow_Monofonto_VL_dialogs.fnt", 7: "Baked-in_Monofonto_Large.fnt", 8: "Glow_Futura_Caps_Large.fnt",
	9: "NVFont_Test.fnt",
}

static var _cache := {}       # font id -> FnvBitmapFont (or null when unavailable)
static var _ini_files := {}   # font id -> path from Fallout.ini

var line_height := 0.0
var ascent := 0.0           # top of line -> baseline (largest glyph baseline offset)
var textures: Array[Texture2D] = []
var glyphs := []              # 256 x [tex, Rect2 src (px), w, h, left, advance]


static func get_font(id: int, vfs) -> FnvBitmapFont:
	if _cache.has(id): return _cache[id]
	if _ini_files.is_empty(): _read_ini()
	var path: String = _ini_files.get(id, "")
	if path == "" and DEFAULT_FILES.has(id): path = "textures\\fonts\\" + DEFAULT_FILES[id]
	var f: FnvBitmapFont = null
	if path != "":
		f = FnvBitmapFont.new()
		if not f._load(path, vfs):
			push_warning("[ui] font %d not loadable: %s (system font fallback)" % [id, path])
			f = null
	_cache[id] = f
	return f


static func _read_ini() -> void:
	_ini_files[0] = ""
	var ini := OS.get_environment("USERPROFILE") + "/Documents/My Games/FalloutNV/Fallout.ini"
	if not FileAccess.file_exists(ini): return
	for line in FileAccess.get_file_as_string(ini).split("\n"):
		line = line.strip_edges()
		if not line.to_lower().begins_with("sfontfile_"): continue
		var eq := line.find("=")
		if eq < 0: continue
		var n := int(line.substr(10, eq - 10))
		_ini_files[n] = line.substr(eq + 1).strip_edges()


func _load(path: String, vfs) -> bool:
	var b: PackedByteArray = vfs.read(path)
	if b.size() < 0x3928: return false
	line_height = b.decode_float(0)
	var nt := mini(b.decode_u32(4), 8)
	var dir := path.get_base_dir()
	for i in nt:
		# Bethesda's font compiler overflowed char fileName[0x20] on 38-char names (fonts 4, 5, 6);
		# read up to the NUL terminator just like FalloutNV.exe's C string reader!
		var start := 12 + i * 36
		var raw := b.slice(start, 0x128)
		var z := raw.find(0)
		var nm := (raw.slice(0, z) if z >= 0 else raw).get_string_from_ascii()
		var t := _load_sheet(dir + "\\" + nm, vfs)
		if t == null: return false
		textures.append(t)
	glyphs.resize(256)
	for c in 256:
		var f := b.slice(0x128 + c * 0x38, 0x128 + (c + 1) * 0x38).to_float32_array()
		var ti := clampi(int(f[0]), 0, textures.size() - 1)
		var sz := Vector2(textures[ti].get_size())
		var src := Rect2(Vector2(f[1], f[2]) * sz, Vector2(f[9], f[10]))
		glyphs[c] = [ti, src, f[9], f[10], f[11], f[9] + f[12], f[13]]
		if c >= 32 and c < 127: ascent = maxf(ascent, f[13])
	return true


static func _load_sheet(base: String, vfs) -> Texture2D:
	var img := Image.new()
	var b: PackedByteArray = vfs.read(base + ".dds")
	if b.size() > 0 and img.load_dds_from_buffer(b) == OK:
		if img.is_compressed(): img.decompress()
	else:
		b = vfs.read(base + ".tex")
		if b.size() < 8: return null
		var w := b.decode_u32(0); var h := b.decode_u32(4)
		if w == 0 or h == 0 or b.size() < 8 + w * h * 4: return null
		img = Image.create_from_data(w, h, false, Image.FORMAT_RGBA8, b.slice(8, 8 + w * h * 4))
	return ImageTexture.create_from_image(img)


func _code(ch: String) -> int:
	var u := ch.unicode_at(0)
	match u:
		13: return 32
		145, 146, 8216, 8217: return 39   # Windows-1252 / Unicode smart apostrophes -> '
		147, 148, 8220, 8221: return 34   # smart quotes -> "
		150, 151, 8211, 8212: return 45   # en/em-dash -> -
	return u if u < 256 else 63   # '?' for characters the font doesn't have


func measure(s: String) -> float:
	var w := 0.0
	for i in s.length():
		w += float(glyphs[_code(s[i])][5])
	return w


## Draws s with its line's top-left at pos; scale converts UI units to screen pixels.
func draw(ci: CanvasItem, pos: Vector2, s: String, scale: float, col: Color) -> void:
	var x := pos.x
	for i in s.length():
		var g: Array = glyphs[_code(s[i])]
		var w: float = g[2]
		if w > 0.0:
			var top := pos.y + (ascent - float(g[6])) * scale   # baseline-aligned
			var r := Rect2(Vector2(x + float(g[4]) * scale, top), Vector2(w, float(g[3])) * scale)
			ci.draw_texture_rect_region(textures[g[0]], Rect2(r.position.round(), r.size.round()), g[1], col)
		x += float(g[5]) * scale

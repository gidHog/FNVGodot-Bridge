class_name EsmIndex
extends RefCounted
## Minimal TES4-format (FNV) plugin reader for terrain texture layers.
## Indexes LAND, LTEX and TXST records of every active plugin in load order (later plugins
## override earlier ones, like the game) and returns per-quadrant layer textures + opacity grids.

var vfs: FNVFileSystem
var _load_order := PackedStringArray()
var _land := {}   # global formID -> [file path, offset, masters remap]
var _ltex := {}
var _txst := {}
var _wrld := {}
var _imgs := {}
var _gras := {}
var _watr := {}
var _wthr := {}
var _cell_water := {}   # "ws:x:y" -> [has_water, height or NAN, water type id]
var _cell_land := {}    # "ws:x:y" -> LAND form id (distant terrain)
var _last_ext_cell := ""   # exterior cell whose children are being walked (LAND follows its CELL)
var _grid_cache := {}   # land id -> terrain grid (see land_grid)
var _bases := {}        # STAT/SCOL/TREE/MSTT form id -> [file, offset, remap, type] (distant objects)
var _base_model := {}   # form id -> model path (lazy)
var _anio := {}         # ANIO (animation prop) form id -> record
var _cell_refs := {}    # "ws:x:y" -> [PackedInt32Array base ids, PackedFloat32Array 8 per ref: x y z rx ry rz scale flags]
var ready := false
var _mutex := Mutex.new()
## Interior cells (offline tools only - the game's startup leaves this off): set before _build().
var index_interiors := false
var _int_cells := {}    # interior CELL form id -> [file, offset, remap] (EDID, XCLL lighting)
var _int_refs := {}     # interior CELL form id -> {ref form id: [base, x, y, z, rx, ry, rz, scale]}
var _ligh := {}         # LIGH base form id -> [file, offset, remap]
const INTERIOR_BASES := ["FURN", "DOOR", "CONT", "ACTI", "LIGH", "TACT", "TERM"]


func _init(p_vfs: FNVFileSystem) -> void:
	vfs = p_vfs


func build_async() -> void:
	WorkerThreadPool.add_task(_build)


func _build() -> void:
	_load_order = vfs._load_order()
	for i in _load_order.size():
		var path := vfs.data_dir + "/" + _load_order[i]
		if FileAccess.file_exists(path): _index_file(path, i)
	ready = true
	print("[esm] indexed LAND %d LTEX %d TXST %d from %d plugins" % [_land.size(), _ltex.size(), _txst.size(), _load_order.size()])


func _index_file(path: String, file_idx: int) -> void:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null: return
	# TES4 header: masters -> load-order indices for this file's formIDs
	var remap := PackedInt32Array()
	if f.get_buffer(4).get_string_from_ascii() != "TES4": return
	var hsize := f.get_32()
	f.seek(24)
	var hdr := f.get_buffer(hsize)
	var o := 0
	while o + 6 <= hdr.size():
		var t := hdr.slice(o, o + 4).get_string_from_ascii(); var n := hdr.decode_u16(o + 4)
		if t == "MAST":
			var m := hdr.slice(o + 6, o + 6 + n).get_string_from_ascii()
			remap.append(_load_order.find(m))
		o += 6 + n
	remap.append(file_idx)
	_walk(f, 24 + hsize, f.get_length(), path, remap)


func _walk(f: FileAccess, start: int, end: int, path: String, remap: PackedInt32Array, ws := 0, icell := 0) -> void:
	var pos := start
	while pos + 24 <= end:
		f.seek(pos)
		var t := f.get_buffer(4).get_string_from_ascii()
		var size := f.get_32()
		if t == "GRUP":
			var label_raw := f.get_buffer(4)
			var label := label_raw.get_string_from_ascii()
			var gtype := f.get_32()
			# world children (type 1): label = the worldspace form id -> exterior cells belong to it
			var child_ws := _global(label_raw.decode_u32(0), remap) if gtype == 1 else ws
			# interior cell children (6 cell, 8 persistent, 9 temporary): label = the cell's form id
			var child_cell := _global(label_raw.decode_u32(0), remap) if (ws == 0 and gtype in [6, 8, 9]) else icell
			# descend only where LAND/LTEX/TXST/CELL live
			# (interior cells and their furniture/door/container/light bases only for offline tools)
			if gtype != 0 or label in ["WRLD", "LTEX", "TXST", "IMGS", "GRAS", "WATR", "WTHR", "STAT", "SCOL", "TREE", "MSTT", "ANIO"] 					or (index_interiors and (label == "CELL" or label in INTERIOR_BASES)):
				_walk(f, pos + 24, pos + size, path, remap, child_ws, child_cell)
			pos += size
			continue
		var flags := f.get_32()
		var fid := f.get_32()
		var g := _global(fid, remap)
		if t == "LAND":
			_land[g] = [path, pos, remap]
			if ws != 0 and _last_ext_cell != "":
				_mutex.lock(); _cell_land[_last_ext_cell] = g; _mutex.unlock()
		elif t == "LTEX": _ltex[g] = [path, pos, remap]
		elif t == "TXST": _txst[g] = [path, pos, remap]
		elif t == "WRLD": _wrld[g] = [path, pos, remap]
		elif t == "IMGS": _imgs[g] = [path, pos, remap]
		elif t == "GRAS": _gras[g] = [path, pos, remap]
		elif t == "WATR": _watr[g] = [path, pos, remap]
		elif t == "WTHR": _wthr[g] = [path, pos, remap]
		elif t == "STAT" or t == "SCOL" or t == "TREE" or t == "MSTT": _bases[g] = [path, pos, remap, t]
		elif index_interiors and t in INTERIOR_BASES:
			_bases[g] = [path, pos, remap, t]
			if t == "LIGH": _ligh[g] = [path, pos, remap]
		elif index_interiors and t == "CELL" and ws == 0: _int_cells[g] = [path, pos, remap]
		elif index_interiors and t == "REFR" and ws == 0 and icell != 0: _index_int_ref(f, pos, size, flags, g, icell, remap)
		elif t == "ANIO": _anio[g] = [path, pos, remap]
		elif t == "REFR" and ws != 0 and (flags & 0x820) == 0:   # not deleted / initially disabled
			_index_ref(f, pos, size, flags, ws, remap)
		elif t == "CELL" and ws != 0:
			_index_ext_cell(f, pos, size, ws, remap, (flags & 0x40000) != 0)
		pos += 24 + size


static func _global(fid: int, remap: PackedInt32Array) -> int:
	var mi := fid >> 24
	var li := remap[mi] if mi < remap.size() else remap[remap.size() - 1]
	return (maxi(li, 0) << 24) | (fid & 0xFFFFFF)


## Record fields as [[type, bytes], ...] (decompressed if needed)
static func _fields(entry: Array) -> Array:
	var f := FileAccess.open(entry[0], FileAccess.READ)
	f.seek(entry[1])
	f.get_buffer(4)
	var size := f.get_32(); var flags := f.get_32()
	f.seek(entry[1] + 24)
	var data := f.get_buffer(size)
	if flags & 0x00040000:
		data = data.slice(4).decompress(data.decode_u32(0), FileAccess.COMPRESSION_DEFLATE)
	var out := []
	var o := 0
	while o + 6 <= data.size():
		var n := data.decode_u16(o + 4)
		out.append([data.slice(o, o + 4).get_string_from_ascii(), data.slice(o + 6, o + 6 + n)])
		o += 6 + n
	return out


## Texture path of an LTEX (via its TXST TX00), "" if unknown.
func ltex_texture(ltex_id: int) -> String:
	if not _ltex.has(ltex_id): return ""
	var e: Array = _ltex[ltex_id]
	for fld in _fields(e):
		if fld[0] == "TNAM":
			var txst := _global((fld[1] as PackedByteArray).decode_u32(0), e[2])
			if _txst.has(txst):
				for t2 in _fields(_txst[txst]):
					if t2[0] == "TX00": return (t2[1] as PackedByteArray).get_string_from_ascii()
	return ""


## Exterior CELL: XCLC grid, DATA flags (0x02 has water), XCLW water height, XCWT water type.
func _index_ext_cell(f: FileAccess, pos: int, size: int, ws: int, remap: PackedInt32Array, compressed := false) -> void:
	_last_ext_cell = ""
	f.seek(pos + 24)
	var data := f.get_buffer(size)
	if compressed: data = data.slice(4).decompress(data.decode_u32(0), FileAccess.COMPRESSION_DEFLATE)
	var o := 0
	var gx := 0x7fffffff; var gy := 0; var has_water := false; var h := NAN; var wtype := 0
	while o + 6 <= data.size():
		var st := data.slice(o, o + 4).get_string_from_ascii(); var n := data.decode_u16(o + 4)
		var b := o + 6
		match st:
			"XCLC": gx = data.decode_s32(b); gy = data.decode_s32(b + 4)
			"DATA": has_water = (data[b] & 0x02) != 0
			"XCLW": h = data.decode_float(b)
			"XCWT": wtype = _global(data.decode_u32(b), remap)
		o = b + n
	if gx == 0x7fffffff: return
	_last_ext_cell = "%d:%d:%d" % [ws, gx, gy]
	_mutex.lock()
	_cell_water["%d:%d:%d" % [ws, gx, gy]] = [has_water, h, wtype]
	_mutex.unlock()


## Water of an exterior cell: {"height": game units, "type": WATR id} or {} (no water).
## Cells without XCLW use the worldspace default water height (WRLD DNAM).
func cell_water(ws: int, gx: int, gy: int) -> Dictionary:
	if not ready: return {}
	var c: Array = _cell_water.get("%d:%d:%d" % [ws, gx, gy], [])
	if c.is_empty() or not c[0]: return {}
	var h: float = c[1]
	var def := _ws_water_defaults(ws)
	if is_nan(h) or absf(h) > 1e6: h = def[0]
	if is_nan(h) or absf(h) > 1e6: return {}
	var wtype: int = c[2]
	if wtype == 0: wtype = def[1]   # default water: the worldspace's water type
	return {"height": h, "type": wtype}


var _ws_water := {}
## [default water height (WRLD DNAM), default water type (WRLD NAM2)], cached
func _ws_water_defaults(ws: int) -> Array:
	if _ws_water.has(ws): return _ws_water[ws]
	var h := NAN; var t := 0
	if _wrld.has(ws):
		for fld in _fields(_wrld[ws]):
			var b: PackedByteArray = fld[1]
			if fld[0] == "DNAM" and b.size() >= 8: h = b.decode_float(4)
			elif fld[0] == "NAM2" and b.size() >= 4: t = _global(b.decode_u32(0), _wrld[ws][2])
	_ws_water[ws] = [h, t]
	return _ws_water[ws]


## Weather (WTHR DATA, FNV): wind u8, cloud speeds u8 x2, trans delta, sun glare, sun damage,
## precip fade in/out, thunder fade in/out, lightning frequency, flags (0x01 pleasant, 0x02 cloudy,
## 0x04 rainy, 0x08 snow), lightning color RGB.
func weather_info(wthr_id: int) -> Dictionary:
	if not ready or not _wthr.has(wthr_id): return {}
	for fld in _fields(_wthr[wthr_id]):
		var b: PackedByteArray = fld[1]
		if fld[0] == "DATA" and b.size() >= 15:
			return {"wind": b[0] / 255.0, "flags": b[11], "rain": (b[11] & 0x04) != 0, "snow": (b[11] & 0x08) != 0,
				"thunder": b[10] / 255.0, "lightning": Color8(b[12], b[13], b[14])}
	return {}


## Water type textures: NNAM noise (normal) texture path, "" if unknown.
func water_noise_texture(watr_id: int) -> String:
	if not _watr.has(watr_id): return ""
	for fld in _fields(_watr[watr_id]):
		if fld[0] == "NNAM": return (fld[1] as PackedByteArray).get_string_from_ascii()
	return ""


## Grass forms of an LTEX (GNAM -> GRAS): [[model, density, minSlope, maxSlope, posRange, heightRange], ...]
## GRAS DATA (FNV): density u8, minSlope u8, maxSlope u8, pad, unitsFromWater u16, pad2,
## waterDistApplication u32, positionRange f32, heightRange f32, colorRange f32, wavePeriod f32, flags.
var _ltex_grass_cache := {}
func ltex_grass(ltex_id: int) -> Array:
	if _ltex_grass_cache.has(ltex_id): return _ltex_grass_cache[ltex_id]
	var out := []
	if _ltex.has(ltex_id):
		var e: Array = _ltex[ltex_id]
		for fld in _fields(e):
			if fld[0] != "GNAM": continue
			var gid := _global((fld[1] as PackedByteArray).decode_u32(0), e[2])
			if not _gras.has(gid): continue
			var model := ""; var d := PackedByteArray()
			for g2 in _fields(_gras[gid]):
				if g2[0] == "MODL": model = (g2[1] as PackedByteArray).get_string_from_ascii()
				elif g2[0] == "DATA": d = g2[1]
			if model != "" and d.size() >= 20:
				out.append([model, d[0], d[1], d[2], d.decode_float(12), d.decode_float(16)])
	_ltex_grass_cache[ltex_id] = out
	return out


## Per quadrant (0..3): array of layers [texture path, PackedFloat32Array(289) opacity], in layer order.
func _index_ref(f: FileAccess, pos: int, size: int, flags: int, ws: int, remap: PackedInt32Array) -> void:
	f.seek(pos + 24)
	var data := f.get_buffer(size)
	if flags & 0x40000: data = data.slice(4).decompress(data.decode_u32(0), FileAccess.COMPRESSION_DEFLATE)
	var base := 0; var scale := 1.0
	var px := 0.0; var py := 0.0; var pz := 0.0; var ax := 0.0; var ay := 0.0; var az := 0.0
	var have := false
	var o := 0
	while o + 6 <= data.size():
		var n := data.decode_u16(o + 4)
		var b := o + 6
		match data.slice(o, o + 4).get_string_from_ascii():
			"NAME": base = _global(data.decode_u32(b), remap)
			"XSCL": scale = data.decode_float(b)
			"DATA":
				if n >= 24:
					px = data.decode_float(b); py = data.decode_float(b + 4); pz = data.decode_float(b + 8)
					ax = data.decode_float(b + 12); ay = data.decode_float(b + 16); az = data.decode_float(b + 20)
					have = true
		o = b + n
	if not have or not _bases.has(base): return
	var key := "%d:%d:%d" % [ws, floori(px / 4096.0), floori(py / 4096.0)]
	_mutex.lock()
	var e = _cell_refs.get(key)
	if e == null:
		e = [PackedInt32Array(), PackedFloat32Array()]
		_cell_refs[key] = e
	var bs: PackedInt32Array = e[0]; bs.append(base); e[0] = bs   # packed arrays are values: write back
	var xs: PackedFloat32Array = e[1]; xs.append_array([px, py, pz, ax, ay, az, scale, float(flags & 0x8000)]); e[1] = xs
	_mutex.unlock()


## Interior reference: later plugins override (same ref form id), deleted/disabled ones drop out.
func _index_int_ref(f: FileAccess, pos: int, size: int, flags: int, ref: int, cell: int, remap: PackedInt32Array) -> void:
	var refs: Dictionary = _int_refs.get(cell, {})
	_int_refs[cell] = refs
	if flags & 0x820: refs.erase(ref); return   # deleted / initially disabled
	f.seek(pos + 24)
	var data := f.get_buffer(size)
	if flags & 0x40000: data = data.slice(4).decompress(data.decode_u32(0), FileAccess.COMPRESSION_DEFLATE)
	var base := 0; var scale := 1.0; var d := PackedFloat32Array()
	var o := 0
	while o + 6 <= data.size():
		var n := data.decode_u16(o + 4)
		var b := o + 6
		match data.slice(o, o + 4).get_string_from_ascii():
			"NAME": base = _global(data.decode_u32(b), remap)
			"XSCL": scale = data.decode_float(b)
			"DATA": if n >= 24: d = data.slice(b, b + 24).to_float32_array()
		o = b + n
	if d.size() < 6 or not _bases.has(base): refs.erase(ref); return
	refs[ref] = [base, d[0], d[1], d[2], d[3], d[4], d[5], scale]


## Interior cells with placed objects: [cell form id, ...]
func interior_cells() -> Array:
	var out := []
	for c in _int_refs: if (_int_refs[c] as Dictionary).size() > 0 and _int_cells.has(c): out.append(c)
	return out


func interior_edid(cell: int) -> String:
	if not _int_cells.has(cell): return ""
	for fld in _fields(_int_cells[cell]):
		if fld[0] == "EDID": return (fld[1] as PackedByteArray).get_string_from_ascii()
	return ""


## Interior lighting (XCLL): ambient, directional and fog colours, fog near/far. {} if none.
func interior_lighting(cell: int) -> Dictionary:
	if not _int_cells.has(cell): return {}
	for fld in _fields(_int_cells[cell]):
		if fld[0] == "XCLL" and (fld[1] as PackedByteArray).size() >= 20:
			var b: PackedByteArray = fld[1]
			return {"ambient": Color8(b[0], b[1], b[2]), "directional": Color8(b[4], b[5], b[6]), "fog": Color8(b[8], b[9], b[10]),
				"fog_near": b.decode_float(12), "fog_far": b.decode_float(16)}
	return {}


## Light base data (LIGH DATA): radius (units), colour, flags (0x400 = off by default). [] if none.
func light_data(base: int) -> Array:
	if not _ligh.has(base): return []
	for fld in _fields(_ligh[base]):
		if fld[0] == "DATA" and (fld[1] as PackedByteArray).size() >= 16:
			var b: PackedByteArray = fld[1]
			return [b.decode_u32(4), Color8(b[8], b[9], b[10]), b.decode_u32(12)]
	return []


## Model paths of all animation props (ANIO), mods included.
func anio_models() -> PackedStringArray:
	var out := PackedStringArray()
	for id in _anio:
		for fld in _fields(_anio[id]):
			if fld[0] == "MODL": out.append((fld[1] as PackedByteArray).get_string_from_ascii()); break
	return out


## Placed statics/trees of an exterior cell: [bases, xf (8 floats each)] or [] (none).
func cell_refs(ws: int, gx: int, gy: int) -> Array:
	_mutex.lock()
	var e = _cell_refs.get("%d:%d:%d" % [ws, gx, gy])
	_mutex.unlock()
	return e if e != null else []


## Model path and record type of a base object ("" if none).
func base_model(base: int) -> Array:
	_mutex.lock()
	var c = _base_model.get(base)
	_mutex.unlock()
	if c != null: return c
	var res := ["", ""]
	if _bases.has(base):
		var e: Array = _bases[base]
		res[1] = e[3]
		for fld in _fields(e):
			if fld[0] == "MODL": res[0] = (fld[1] as PackedByteArray).get_string_from_ascii(); break
	_mutex.lock(); _base_model[base] = res; _mutex.unlock()
	return res


## Game placement rotation (REFR DATA / SCOL, radians) -> game-space basis. Verified against the
## pre-built SCOL models (0.5 mm): R = Rx(-x) * Ry(-y) * Rz(-z).
static func placement_basis(ax: float, ay: float, az: float) -> Basis:
	return Basis(Vector3(1, 0, 0), -ax) * Basis(Vector3(0, 1, 0), -ay) * Basis(Vector3(0, 0, 1), -az)


## LAND form id of an exterior cell, 0 if the cell has no landscape.
func land_at(ws: int, gx: int, gy: int) -> int:
	return int(_cell_land.get("%d:%d:%d" % [ws, gx, gy], 0))


## Cell range (x0, y0, x1, y1 inclusive) of a worldspace's landscape.
func land_bounds(ws: int) -> Rect2i:
	var pre := "%d:" % ws
	var x0 := 1 << 30; var y0 := 1 << 30; var x1 := -(1 << 30); var y1 := -(1 << 30)
	for k: String in _cell_land.keys():
		if not k.begins_with(pre): continue
		var a := k.split(":")
		var x := int(a[1]); var y := int(a[2])
		x0 = mini(x0, x); y0 = mini(y0, y); x1 = maxi(x1, x); y1 = maxi(y1, y)
	return Rect2i(x0, y0, x1 - x0, y1 - y0) if x1 >= x0 else Rect2i()


## A cell's terrain from the plugins (the same data the game builds its land from):
## h: 33x33 heights (game units, row-major, rows along +y), n: normals (game space),
## c: vertex colours, base: per-quad base texture (BTXT). {} if the cell has no LAND.
func land_grid(land_id: int) -> Dictionary:
	_mutex.lock()
	var cached = _grid_cache.get(land_id)
	_mutex.unlock()
	if cached != null: return cached
	if not _land.has(land_id): return {}
	var e: Array = _land[land_id]
	var out := {"h": PackedFloat32Array(), "n": PackedVector3Array(), "c": PackedColorArray(), "base": ["", "", "", ""]}
	for fld in _fields(e):
		var b: PackedByteArray = fld[1]
		match fld[0]:
			"VHGT":
				if b.size() < 4 + 1089: continue
				var h := PackedFloat32Array(); h.resize(1089)
				var row := b.decode_float(0) * 8.0
				for r2 in 33:
					row += float(b.decode_s8(4 + r2 * 33)) * 8.0
					var v := row
					h[r2 * 33] = v
					for c2 in range(1, 33):
						v += float(b.decode_s8(4 + r2 * 33 + c2)) * 8.0
						h[r2 * 33 + c2] = v
				out.h = h
			"VNML":
				if b.size() < 1089 * 3: continue
				var n := PackedVector3Array(); n.resize(1089)
				for i in 1089:
					n[i] = Vector3(b.decode_s8(i * 3), b.decode_s8(i * 3 + 1), b.decode_s8(i * 3 + 2)).normalized()
				out.n = n
			"VCLR":
				if b.size() < 1089 * 3: continue
				var c := PackedColorArray(); c.resize(1089)
				for i in 1089: c[i] = Color8(b[i * 3], b[i * 3 + 1], b[i * 3 + 2])
				out.c = c
			"BTXT":
				if b.size() >= 8: out.base[b[4] & 3] = ltex_texture(_global(b.decode_u32(0), e[2]))
	if out.h.is_empty(): return {}
	_mutex.lock()
	if _grid_cache.size() > 6000: _grid_cache.clear()
	_grid_cache[land_id] = out
	_mutex.unlock()
	return out


## Editor ID of a worldspace (vanilla LOD folder names are the lowercase EDID).
## Worldspace whose distant land/objects are shown: the parent (WNAM) when this one uses the
## parent's land or LOD data (PNAM bits 0-1) - Freeside and the Strip show WastelandNV around them.
func lod_source_ws(ws: int) -> int:
	if not _wrld.has(ws): return ws
	var parent := 0; var pflags := 0
	for fld in _fields(_wrld[ws]):
		var b: PackedByteArray = fld[1]
		if fld[0] == "WNAM" and b.size() >= 4: parent = _global(b.decode_u32(0), _wrld[ws][2])
		elif fld[0] == "PNAM" and b.size() >= 2: pflags = b.decode_u16(0)
	return parent if parent != 0 and _wrld.has(parent) and (pflags & 0x3) != 0 else ws


func worldspace_edid(ws: int) -> String:
	if not _wrld.has(ws): return ""
	for fld in _fields(_wrld[ws]):
		if fld[0] == "EDID": return (fld[1] as PackedByteArray).get_string_from_ascii()
	return ""


func land_layers(land_id: int) -> Array:
	var quads := [[], [], [], []]
	if not ready or not _land.has(land_id): return quads
	var e: Array = _land[land_id]
	var cur := {}
	for fld in _fields(e):
		var b: PackedByteArray = fld[1]
		if fld[0] == "ATXT" and b.size() >= 8:
			var tex := ltex_texture(_global(b.decode_u32(0), e[2]))
			var alpha := PackedFloat32Array(); alpha.resize(289)
			var lid := _global(b.decode_u32(0), e[2])
			cur = {"quad": b[4], "layer": b.decode_s16(6), "tex": tex, "alpha": alpha, "grass": ltex_grass(lid)}
			quads[b[4] & 3].append(cur)
		elif fld[0] == "VTXT" and not cur.is_empty():
			for k in range(0, b.size() - 7, 8):
				var p := b.decode_u16(k)
				if p < 289: cur.alpha[p] = b.decode_float(k + 4)
	for q in 4:
		quads[q].sort_custom(func(a, c): return a.layer < c.layer)
	return quads


## Cinematic image-space values of a worldspace (WRLD INAM -> IMGS DNAM), or {} if unknown.
## DNAM layout (FNV): HDR 15 floats, bloom 3, get-hit 3, night-eye 4, then cinematic:
## saturation, contrast avg-lum, contrast, brightness, tint RGB, tint amount.
func worldspace_grading(ws_id: int) -> Dictionary:
	if not ready or not _wrld.has(ws_id): return {}
	var e: Array = _wrld[ws_id]
	for fld in _fields(e):
		if fld[0] == "INAM":
			var im := _global((fld[1] as PackedByteArray).decode_u32(0), e[2])
			if not _imgs.has(im): return {}
			for f2 in _fields(_imgs[im]):
				var b: PackedByteArray = f2[1]
				if f2[0] == "DNAM" and b.size() >= 0x84:
					var g := {"saturation": b.decode_float(0x64), "contrast": b.decode_float(0x6C),
						"brightness": b.decode_float(0x70),
						"tint": Color(b.decode_float(0x74), b.decode_float(0x78), b.decode_float(0x7C)), "tint_amount": b.decode_float(0x80)}
					# sanity: reject values outside plausible ranges (layout mismatch)
					if g.saturation < 0.2 or g.saturation > 3.0 or g.contrast < 0.2 or g.contrast > 3.0: return {}
					return g
	return {}

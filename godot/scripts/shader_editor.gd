class_name ShaderEditorWindow
extends Window
## F8 window: live replacement of shaders, textures, materials and objects, with a Before/After
## view. Everything is saved under res://overrides (FNVGodot\godot\overrides), applied at every
## start and revertable (Revert deletes the override file). See live_overrides.gd for the layout.
##   Shaders       edit the renderer's Godot shaders (override files)
##   Game shaders  every game shader class seen (live + catalog); missing ones can be ported here
##   Textures      replace any texture in use with an image file
##   Materials     tweak material parameters of any material in use
##   Objects       replace a model with a Godot scene / glTF

const SHADER_DIR := "res://shaders/"
const OVERRIDE_DIR := "res://overrides/shaders/"
const CUSTOM_DIR := "res://overrides/shaders/custom/"
const REF_DIR := "res://shader_reference/"

## Game shader property class -> Godot shader that renders it (ported).
const PORTED := {
	"BSShaderPPLightingProperty": "fnv_lit.gdshaderinc", "Lighting30ShaderProperty": "fnv_lit.gdshaderinc",
	"BSShaderLightingProperty": "fnv_lit.gdshaderinc", "BSShaderNoLightingProperty": "fnv_effect.gdshaderinc",
	"TallGrassShaderProperty": "fnv_lit_cutout.gdshader", "SkyShaderProperty": "fnv_sky.gdshader",
	"WaterShaderProperty": "fnv_water.gdshader", "HairShaderProperty": "fnv_hair.gdshader",
	"TileShaderProperty": "",   # UI, drawn by tile_ui.gd
	"GeometryDecalShaderProperty": "fnv_geometry_decal.gdshader",   # runtime blood/impact decals
	"NiShadeProperty": "",   # legacy property without a BS shader: helper geometry, the game never draws it
}
## Game shader property class -> game shader family (shader_reference/<family>.txt)
const FAMILY := {
	"BSShaderPPLightingProperty": "SLS", "Lighting30ShaderProperty": "SLS", "BSShaderNoLightingProperty": "NOLIGHT",
	"TallGrassShaderProperty": "GRASS", "SkyShaderProperty": "SKY", "WaterShaderProperty": "WATER",
	"HairShaderProperty": "HAIR", "TileShaderProperty": "TILE", "DistantLODShaderProperty": "DISTLOD",
	"BSDistantTreeShaderProperty": "DISTTREE", "VolumetricFogShaderProperty": "VolumetricFog",
	"GeometryDecalShaderProperty": "GDECAL", "ParticleShaderProperty": "PARTICLE", "BeamShaderProperty": "BEAM",
	"BoltShaderProperty": "BOLT", "PrecipitationShaderProperty": "PRECIP", "SpeedTreeLeafShaderProperty": "STLEAF",
	"SpeedTreeBranchShaderProperty": "STB", "SpeedTreeFrondShaderProperty": "STFROND", "SkinShaderProperty": "SKIN",
}

static var _custom_cache := {}   # class -> Shader (null = none)

var bridge: Node   # set by bridge.gd

var _tabs: TabContainer
var _before: TextureRect
var _after: TextureRect
var _status: Label
var _work: VBoxContainer          # right-bottom area: code editor or material properties
var _bar: HBoxContainer
var _code: CodeEdit
var _props: VBoxContainer
var _logger: _ShaderLog
# shaders
var _list: ItemList
var _files: PackedStringArray = []
var _current := ""
var _originals := {}
# game shaders
var _scene_list: ItemList
var _scene_rows: Array = []
var _create_btn: Button
# textures / materials / objects
var _tex_list: ItemList
var _tex_keys: PackedStringArray = []
var _mat_list: ItemList
var _mat_keys: PackedStringArray = []
var _mat_edit: Material
var _mat_key := ""
var _obj_list: ItemList
var _obj_paths: PackedStringArray = []
var _filter: LineEdit
var _dialog: FileDialog
var _dialog_target := ""   # "texture" | "object"


# --------------------------------------------------------------------------- static helpers
## Re-applies saved renderer-shader overrides (call once at startup).
static func apply_saved_overrides() -> void:
	if not DirAccess.dir_exists_absolute(OVERRIDE_DIR): return
	for f in DirAccess.get_files_at(OVERRIDE_DIR):
		if not (f.ends_with(".gdshader") or f.ends_with(".gdshaderinc")): continue
		if not FileAccess.file_exists(SHADER_DIR + f): continue
		var res = load(SHADER_DIR + f)
		if res == null: continue
		res.code = FileAccess.get_file_as_string(OVERRIDE_DIR + f)
		print("[shaders] override applied: ", f)


static func custom_shader(cls: String) -> Shader:
	if cls == "": return null
	if not _custom_cache.has(cls):
		var path := CUSTOM_DIR + cls + ".gdshader"
		_custom_cache[cls] = load(path) as Shader if FileAccess.file_exists(path) else null
	return _custom_cache[cls]


## Swaps materials of game shader classes that have a Godot port in overrides/shaders/custom.
static func apply_custom(n: Node) -> void:
	for mi: MeshInstance3D in n.find_children("*", "MeshInstance3D", true, false):
		if mi.mesh == null: continue
		for si in mi.mesh.get_surface_count():
			var m := mi.get_active_material(si)
			if m == null or not m.has_meta("shader_class"): continue
			var sh := custom_shader(String(m.get_meta("shader_class")))
			if sh == null or (m is ShaderMaterial and (m as ShaderMaterial).shader == sh): continue
			var cm := ShaderMaterial.new()
			cm.shader = sh
			for k in ["shader_class", "fnv_diffuse"]: cm.set_meta(k, m.get_meta(k, ""))
			for slot in LiveOverrides.texture_slots(m):
				if slot[0] in ["albedo_texture", "tex_diffuse"]: cm.set_shader_parameter("tex_diffuse", slot[1])
			mi.set_surface_override_material(si, cm)


# --------------------------------------------------------------------------- UI
func _init() -> void:
	title = "FNV Godot - Live Replacement (F8)"
	size = Vector2i(1560, 900)
	transient = true          # owned by the renderer window (the plugin never moves this one)
	unfocusable = false
	wrap_controls = true
	close_requested.connect(hide)


func _ready() -> void:
	var root := HSplitContainer.new()
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(root)

	var left := VBoxContainer.new()
	left.custom_minimum_size = Vector2(420, 0)
	root.add_child(left)
	_filter = LineEdit.new()
	_filter.placeholder_text = "filter..."
	_filter.text_changed.connect(func(_t): _refresh_tab())
	left.add_child(_filter)
	_tabs = TabContainer.new()
	_tabs.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_tabs.tab_changed.connect(func(_i): _refresh_tab())
	left.add_child(_tabs)

	_list = _tab_list("Shaders", _on_pick, [])
	_scene_list = _tab_list("Game shaders", _on_scene_pick, [])
	_create_btn = _button(_scene_list.get_parent(), "Create Godot port for this", _create_custom)
	_create_btn.disabled = true
	_tex_list = _tab_list("Textures", _on_tex_pick, [["Replace with image...", _tex_replace], ["Revert", _tex_revert], ["Refresh", _refresh_tab]])
	_mat_list = _tab_list("Materials", _on_mat_pick, [["Save", _mat_save], ["Revert", _mat_revert], ["Refresh", _refresh_tab]])
	_obj_list = _tab_list("Objects", _on_obj_pick, [["Replace with scene/glTF...", _obj_replace], ["Revert", _obj_revert], ["Refresh", _refresh_tab]])

	var right := VSplitContainer.new()
	right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root.add_child(right)
	var views := HBoxContainer.new()
	views.custom_minimum_size = Vector2(0, 340)
	right.add_child(views)
	_before = _view(views, "Before")
	_after = _view(views, "After (live)")

	_work = VBoxContainer.new()
	right.add_child(_work)
	var bar := HBoxContainer.new()
	_bar = bar
	_work.add_child(bar)
	for b in [["Apply  (Ctrl+Enter)", _apply], ["Revert", _revert], ["Save override", _save], ["Delete override", _delete_override]]:
		_button(bar, b[0], b[1])
	_status = Label.new()
	_status.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_work.add_child(_status)
	_code = CodeEdit.new()
	_code.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_code.gutters_draw_line_numbers = true
	_code.indent_use_spaces = false
	_code.auto_brace_completion_enabled = true
	_code.add_theme_font_size_override("font_size", 15)
	_work.add_child(_code)
	var ps := ScrollContainer.new()
	ps.size_flags_vertical = Control.SIZE_EXPAND_FILL
	ps.visible = false
	_work.add_child(ps)
	_props = VBoxContainer.new()
	_props.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ps.add_child(_props)

	_dialog = FileDialog.new()
	_dialog.use_native_dialog = true
	_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	_dialog.file_selected.connect(_on_file_chosen)
	add_child(_dialog)

	_logger = _ShaderLog.new()
	OS.add_logger(_logger)
	_after.texture = get_tree().root.get_texture()
	_reload_file_list()
	if _files.size() > 0:
		_list.select(0); _on_pick(0)


func _exit_tree() -> void:
	if _logger: OS.remove_logger(_logger)


func _tab_list(tab_name: String, on_pick: Callable, buttons: Array) -> ItemList:
	var box := VBoxContainer.new()
	box.name = tab_name
	_tabs.add_child(box)
	var l := ItemList.new()
	l.size_flags_vertical = Control.SIZE_EXPAND_FILL
	l.item_selected.connect(on_pick)
	box.add_child(l)
	if not buttons.is_empty():
		var hb := HBoxContainer.new()
		box.add_child(hb)
		for b in buttons: _button(hb, b[0], b[1])
	return l


func _button(parent: Node, text: String, cb: Callable) -> Button:
	var btn := Button.new(); btn.text = text; btn.pressed.connect(cb); parent.add_child(btn)
	return btn


func _view(parent: Control, caption: String) -> TextureRect:
	var box := VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parent.add_child(box)
	var l := Label.new(); l.text = caption; box.add_child(l)
	var t := TextureRect.new()
	t.size_flags_vertical = Control.SIZE_EXPAND_FILL
	t.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	t.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	box.add_child(t)
	return t


func _input(e: InputEvent) -> void:
	if e is InputEventKey and e.pressed and e.keycode == KEY_ENTER and e.ctrl_pressed:
		_apply(); get_viewport().set_input_as_handled()


func _show_props(on: bool) -> void:
	_code.visible = not on
	_props.get_parent().visible = on


func _snapshot_before() -> void:
	var img := get_tree().root.get_texture().get_image()
	if img: _before.texture = ImageTexture.create_from_image(img)


func _passes(s: String) -> bool:
	return _filter.text == "" or s.to_lower().contains(_filter.text.to_lower())


func _refresh_tab() -> void:
	if _obj_list == null or _code == null: return   # still building the UI
	var t := _tabs.current_tab
	_bar.visible = t <= 1                            # shader buttons only on shader tabs
	_code.visible = t <= 1
	_props.get_parent().visible = t == 3 and _mat_edit != null
	match t:
		0: _reload_file_list()
		1: refresh_scene(bridge.scene_shaders if bridge else [])
		2: _refresh_textures()
		3: _refresh_materials()
		4: _refresh_objects()


# --------------------------------------------------------------------------- Shaders tab
func _path(f: String) -> String:
	return CUSTOM_DIR + f.substr(7) if f.begins_with("custom/") else SHADER_DIR + f


func _reload_file_list() -> void:
	_files.clear(); _list.clear()
	for f in DirAccess.get_files_at(SHADER_DIR):
		if (f.ends_with(".gdshader") or f.ends_with(".gdshaderinc")) and _passes(f):
			_files.append(f)
			_list.add_item(f + ("  * override" if FileAccess.file_exists(OVERRIDE_DIR + f) else ""))
	if DirAccess.dir_exists_absolute(CUSTOM_DIR):
		for f in DirAccess.get_files_at(CUSTOM_DIR):
			if f.ends_with(".gdshader") and _passes(f):
				_files.append("custom/" + f)
				_list.add_item("custom/" + f + "  (port)")


func _on_pick(i: int) -> void:
	_show_props(false)
	_current = _files[i]
	var r = load(_path(_current))
	if r == null: return
	if not _originals.has(_current) and not _current.begins_with("custom/"):
		_originals[_current] = FileAccess.get_file_as_string(_path(_current))
	_code.text = r.code
	_status.text = _current + (" (override active)" if FileAccess.file_exists(OVERRIDE_DIR + _current) else "")


func _apply() -> void:
	if _current == "" or _code.visible == false: return
	_snapshot_before()
	_logger.errors.clear()
	var log_path := ProjectSettings.globalize_path(String(ProjectSettings.get_setting("debug/file_logging/log_path", "user://logs/godot.log")))
	var log_mark := FileAccess.get_file_as_string(log_path).length()
	var r = load(_path(_current))
	r.code = _code.text
	# compile errors come from the renderer: give it a moment, then read the new log lines
	await get_tree().create_timer(0.5).timeout
	var log_new := FileAccess.get_file_as_string(log_path).substr(log_mark)
	for line in log_new.split("\n"):
		if "SHADER ERROR" in line or ("shader" in line.to_lower() and "error" in line.to_lower()):
			_logger.errors.append(line.strip_edges())
	if r is Shader and (r as Shader).get_shader_uniform_list().is_empty() and _code.text.contains("uniform"):
		_logger.errors.append("compile failed (the shader exposes no parameters)")
	if _logger.errors.is_empty():
		_status.text = "Applied %s - Before: left, After: right. 'Save override' keeps it." % _current
	else:
		var msgs := PackedStringArray()
		for m in _logger.errors:
			if m.strip_edges() != "" and not msgs.has(m.strip_edges()): msgs.append(m.strip_edges())
		_status.text = "Shader error:\n" + "\n".join(msgs.slice(0, 5))


func _revert() -> void:
	if _current == "" or not _originals.has(_current): return
	_snapshot_before()
	_code.text = _originals[_current]
	load(_path(_current)).code = _originals[_current]
	_status.text = "Reverted %s to the original (this session; 'Delete override' makes it permanent)." % _current


func _save() -> void:
	if _current == "": return
	var target := _path(_current) if _current.begins_with("custom/") else OVERRIDE_DIR + _current
	DirAccess.make_dir_recursive_absolute(target.get_base_dir())
	var f := FileAccess.open(target, FileAccess.WRITE)
	f.store_string(_code.text); f.close()
	_reload_file_list()
	_status.text = "Saved %s (applied at every start)." % target.replace("res://", "godot/")


func _delete_override() -> void:
	if _current == "": return
	if _current.begins_with("custom/"):
		var cls := _current.substr(7).get_basename()
		DirAccess.remove_absolute(_path(_current))
		_custom_cache.erase(cls)
		_reload_file_list()
		if bridge: bridge.reload_models()
		_status.text = "Removed the port of %s; it renders as before." % cls
		return
	if not FileAccess.file_exists(OVERRIDE_DIR + _current): return
	DirAccess.remove_absolute(OVERRIDE_DIR + _current)
	_revert()
	_reload_file_list()
	_status.text = "Override deleted; %s is back to the original." % _current


# --------------------------------------------------------------------------- Game shaders tab
## Live list from the game ([class, type, count, example]) + every class seen before (catalog).
func refresh_scene(rows: Array) -> void:
	if _scene_list == null: return
	var all: Array = rows.duplicate()
	var live := {}
	for r in rows: live["%s:%d" % [r[0], r[1]]] = true
	if bridge:
		for k in bridge.shader_catalog:
			if not live.has(k):
				var c: Dictionary = bridge.shader_catalog[k]
				all.append([c["class"], int(c.type), -int(c.count), c.example])   # negative = seen earlier
	var sel := _scene_list.get_selected_items()
	_scene_rows = []
	_scene_list.clear()
	for r in all:
		var cls: String = r[0]
		if not _passes(cls + " " + str(r[3])): continue
		var state := "port" if custom_shader(cls) else ("ok" if PORTED.has(cls) else "missing")
		var when := "x%d now" % r[2] if r[2] >= 0 else "seen earlier (x%d)" % -r[2]
		var idx := _scene_list.add_item("%s %s (type %d)  %s   e.g. %s" % [
			"!!" if state == "missing" else ("P " if state == "port" else "OK"), cls, r[1], when, r[3]])
		if state == "missing": _scene_list.set_item_custom_fg_color(idx, Color(1, 0.45, 0.35))
		_scene_rows.append(r)
	if not sel.is_empty() and sel[0] < _scene_list.item_count: _scene_list.select(sel[0])


func _on_scene_pick(i: int) -> void:
	_show_props(false)
	var cls: String = _scene_rows[i][0]
	_create_btn.disabled = true
	if custom_shader(cls):
		_open_file("custom/" + cls + ".gdshader"); return
	if PORTED.has(cls):
		if PORTED[cls] != "": _open_file(PORTED[cls])
		else: _status.text = cls + " is drawn by the UI renderer (tile_ui.gd)."
		return
	var fam: String = FAMILY.get(cls, "")
	var ref := FileAccess.get_file_as_string(REF_DIR + fam + ".txt") if fam != "" else ""
	_current = ""
	_code.text = "// %s (game shader type %d) has no Godot port yet.\n// Game shader family: %s\n\n%s" % [
		cls, _scene_rows[i][1], fam if fam != "" else "(unknown)", ref if ref != "" else "// (no reference disassembly for this class)"]
	_create_btn.disabled = false
	_status.text = "Missing: %s - 'Create Godot port for this' writes overrides/shaders/custom/%s.gdshader." % [cls, cls]


func _open_file(f: String) -> void:
	_tabs.current_tab = 0
	_reload_file_list()
	var i := _files.find(f)
	if i < 0: return
	_list.select(i); _on_pick(i)


func _create_custom() -> void:
	var sel := _scene_list.get_selected_items()
	if sel.is_empty(): return
	var cls: String = _scene_rows[sel[0]][0]
	DirAccess.make_dir_recursive_absolute(CUSTOM_DIR)
	var code := "// Godot port of the game's %s - used for every mesh with this shader.\n" % cls
	code += "// The game's original (disassembled D3D9) shader is kept below as a comment.\n"
	code += "shader_type spatial;\nrender_mode cull_disabled;\n\n"
	code += "uniform sampler2D tex_diffuse : source_color, filter_linear_mipmap, repeat_enable;\n\n"
	code += "void fragment() {\n\tvec4 c = texture(tex_diffuse, UV);\n\tALBEDO = c.rgb;\n}\n\n"
	for line in _code.text.split("\n"): code += "// " + line + "\n"
	var f := FileAccess.open(CUSTOM_DIR + cls + ".gdshader", FileAccess.WRITE)
	f.store_string(code); f.close()
	_custom_cache.erase(cls)
	_snapshot_before()
	LiveOverrides.apply_all(get_tree().root)
	_open_file("custom/" + cls + ".gdshader")
	_status.text = "Created overrides/shaders/custom/%s.gdshader - edit, Apply, Save." % cls


# --------------------------------------------------------------------------- Textures tab
func _scene_materials() -> Array:
	var out := []
	var seen := {}
	for mi: MeshInstance3D in get_tree().root.find_children("*", "MeshInstance3D", true, false):
		if mi.mesh == null: continue
		for si in mi.mesh.get_surface_count():
			var m := mi.get_active_material(si)
			if m and not seen.has(m):
				seen[m] = true
				out.append(m)
	return out


func _refresh_textures() -> void:
	var counts := {}
	for m in _scene_materials():
		for slot in LiveOverrides.texture_slots(m):
			var k := String(slot[1].get_meta("fnv_key", ""))
			if k != "": counts[k] = counts.get(k, 0) + 1
	_tex_keys = PackedStringArray()
	_tex_list.clear()
	var keys := counts.keys(); keys.sort()
	for k in keys:
		if not _passes(k): continue
		_tex_keys.append(k)
		_tex_list.add_item(k + ("  * replaced" if LiveOverrides.texture_file(k) != "" else "") + "   (%d materials)" % counts[k])


func _on_tex_pick(i: int) -> void:
	var k := _tex_keys[i]
	var nif: NifLoader = bridge.nif if bridge else null
	var t: Texture2D = LiveOverrides.override_texture(k)
	if t == null and nif: t = nif.get_texture(k)
	_before.texture = t
	_status.text = "%s - %s" % [k, "replaced by " + LiveOverrides.texture_file(k).replace("res://", "godot/") if LiveOverrides.texture_file(k) != "" else "original"]


func _tex_replace() -> void:
	if _tex_list.get_selected_items().is_empty(): return
	_dialog_target = "texture"
	_dialog.filters = PackedStringArray(["*.png, *.jpg, *.jpeg, *.webp, *.tga, *.dds ; Images"])
	_dialog.popup_centered()


func _tex_revert() -> void:
	var sel := _tex_list.get_selected_items()
	if sel.is_empty(): return
	var k := _tex_keys[sel[0]]
	_snapshot_before()
	var f := LiveOverrides.texture_file(k)
	while f != "":
		DirAccess.remove_absolute(f)
		_prune(f.get_base_dir())
		f = LiveOverrides.texture_file(k)
	LiveOverrides.forget(k)
	if bridge: bridge.reload_models()
	_refresh_textures()
	_status.text = "Reverted %s to the game's texture." % k


# --------------------------------------------------------------------------- Materials tab
func _refresh_materials() -> void:
	var counts := {}
	for m in _scene_materials():
		var k := String(m.get_meta("fnv_diffuse", ""))
		if k != "": counts[k] = counts.get(k, 0) + 1
	_mat_keys = PackedStringArray()
	_mat_list.clear()
	var keys := counts.keys(); keys.sort()
	for k in keys:
		if not _passes(k): continue
		_mat_keys.append(k)
		_mat_list.add_item(k + ("  * edited" if FileAccess.file_exists(LiveOverrides.material_file(k)) else ""))


func _on_mat_pick(i: int) -> void:
	_mat_key = _mat_keys[i]
	var src: Material = LiveOverrides.override_material(_mat_key)
	if src == null:
		for m in _scene_materials():
			if String(m.get_meta("fnv_diffuse", "")) == _mat_key: src = m; break
	if src == null: return
	_snapshot_before()
	_mat_edit = src.duplicate()
	_mat_edit.set_meta("fnv_diffuse", _mat_key)
	_assign_material(_mat_key, _mat_edit)
	_build_props(_mat_edit)
	_show_props(true)
	_status.text = "Editing material of %s - changes are live; Save keeps them." % _mat_key


func _assign_material(key: String, mat: Material) -> void:
	for mi: MeshInstance3D in get_tree().root.find_children("*", "MeshInstance3D", true, false):
		if mi.mesh == null: continue
		for si in mi.mesh.get_surface_count():
			var m := mi.get_active_material(si)
			if m and String(m.get_meta("fnv_diffuse", "")) == key: mi.set_surface_override_material(si, mat)


func _build_props(m: Material) -> void:
	for c in _props.get_children(): c.queue_free()
	var add := func(label: String, getter: Callable, setter: Callable, kind: String) -> void:
		var row := HBoxContainer.new()
		var l := Label.new(); l.text = label; l.custom_minimum_size = Vector2(260, 0); row.add_child(l)
		match kind:
			"float":
				var sb := SpinBox.new(); sb.min_value = -100; sb.max_value = 100; sb.step = 0.01
				sb.value = float(getter.call()); sb.custom_minimum_size = Vector2(160, 0)
				sb.value_changed.connect(func(v): setter.call(v)); row.add_child(sb)
			"bool":
				var cb := CheckBox.new(); cb.button_pressed = bool(getter.call())
				cb.toggled.connect(func(v): setter.call(v)); row.add_child(cb)
			"color":
				var cp := ColorPickerButton.new(); cp.custom_minimum_size = Vector2(160, 0)
				var v = getter.call()
				cp.color = v if v is Color else Color(v.x, v.y, v.z, v.w if v is Vector4 else 1.0)
				cp.color_changed.connect(func(c): setter.call(c if (v is Color) else (Vector4(c.r, c.g, c.b, c.a) if v is Vector4 else Vector3(c.r, c.g, c.b))))
				row.add_child(cp)
		_props.add_child(row)
	if m is BaseMaterial3D:
		var bm := m as BaseMaterial3D
		add.call("albedo_color", func(): return bm.albedo_color, func(v): bm.albedo_color = v, "color")
		for p in ["roughness", "metallic", "specular", "emission_energy_multiplier", "normal_scale"]:
			add.call(p, func(): return bm.get(p), func(v): bm.set(p, v), "float")
		add.call("emission_enabled", func(): return bm.emission_enabled, func(v): bm.emission_enabled = v, "bool")
		add.call("emission", func(): return bm.emission, func(v): bm.emission = v, "color")
	elif m is ShaderMaterial and (m as ShaderMaterial).shader:
		var sm := m as ShaderMaterial
		for u in sm.shader.get_shader_uniform_list():
			var n: String = u.name
			match int(u.type):
				TYPE_FLOAT, TYPE_INT: add.call(n, func(): return sm.get_shader_parameter(n) if sm.get_shader_parameter(n) != null else 0.0, func(v): sm.set_shader_parameter(n, v), "float")
				TYPE_BOOL: add.call(n, func(): return sm.get_shader_parameter(n) == true, func(v): sm.set_shader_parameter(n, v), "bool")
				TYPE_COLOR, TYPE_VECTOR3, TYPE_VECTOR4:
					add.call(n, func():
						var v = sm.get_shader_parameter(n)
						return v if v != null else Color.WHITE, func(v): sm.set_shader_parameter(n, v), "color")


func _mat_save() -> void:
	if _mat_edit == null or _mat_key == "": return
	var f := LiveOverrides.material_file(_mat_key)
	DirAccess.make_dir_recursive_absolute(f.get_base_dir())
	ResourceSaver.save(_mat_edit, f)
	LiveOverrides.forget(_mat_key)
	_refresh_materials()
	_status.text = "Saved %s (applied at every start)." % f.replace("res://", "godot/")


func _mat_revert() -> void:
	if _mat_key == "": return
	_snapshot_before()
	var f := LiveOverrides.material_file(_mat_key)
	if FileAccess.file_exists(f):
		DirAccess.remove_absolute(f); _prune(f.get_base_dir())
	LiveOverrides.forget(_mat_key)
	_mat_edit = null
	if bridge: bridge.reload_models()
	_show_props(false)
	_refresh_materials()
	_status.text = "Reverted the material of %s." % _mat_key


# --------------------------------------------------------------------------- Objects tab
func _refresh_objects() -> void:
	if bridge == null: return
	var counts := {}
	for id in bridge._refs:
		var p := String(bridge._refs[id].path)
		if p != "": counts[p] = counts.get(p, 0) + 1
	_obj_paths = PackedStringArray()
	_obj_list.clear()
	var keys := counts.keys(); keys.sort()
	for k in keys:
		if not _passes(k): continue
		_obj_paths.append(k)
		var replaced := false
		for f in LiveOverrides.mesh_files(k): replaced = replaced or FileAccess.file_exists(f)
		_obj_list.add_item(k + ("  * replaced" if replaced else "") + "   x%d" % counts[k])


func _on_obj_pick(i: int) -> void:
	_status.text = _obj_paths[i] + " - 'Replace with scene/glTF...' swaps every instance of this model."


func _obj_replace() -> void:
	if _obj_list.get_selected_items().is_empty(): return
	_dialog_target = "object"
	_dialog.filters = PackedStringArray(["*.tscn, *.scn, *.glb, *.gltf ; Godot scenes / glTF"])
	_dialog.popup_centered()


func _obj_revert() -> void:
	var sel := _obj_list.get_selected_items()
	if sel.is_empty() or bridge == null: return
	var p := _obj_paths[sel[0]]
	_snapshot_before()
	for f in LiveOverrides.mesh_files(p):
		if FileAccess.file_exists(f):
			DirAccess.remove_absolute(f); _prune(f.get_base_dir())
	bridge.reload_models(p)
	_refresh_objects()
	_status.text = "Reverted %s to the game's model." % p


# --------------------------------------------------------------------------- file dialog
func _on_file_chosen(path: String) -> void:
	_snapshot_before()
	if _dialog_target == "texture":
		var sel := _tex_list.get_selected_items()
		if sel.is_empty(): return
		var k := _tex_keys[sel[0]]
		var img := Image.load_from_file(path)
		if img == null: _status.text = "Could not read " + path; return
		var f := LiveOverrides.texture_file(k)
		while f != "":
			DirAccess.remove_absolute(f); f = LiveOverrides.texture_file(k)
		var target := LiveOverrides.OV + LiveOverrides.rel(k).get_basename() + ".png"
		DirAccess.make_dir_recursive_absolute(target.get_base_dir())
		img.save_png(target)
		LiveOverrides.forget(k)
		LiveOverrides.apply_all(get_tree().root)
		_refresh_textures()
		_status.text = "Replaced %s with %s (saved to %s)." % [k, path.get_file(), target.replace("res://", "godot/")]
	elif _dialog_target == "object":
		var sel2 := _obj_list.get_selected_items()
		if sel2.is_empty() or bridge == null: return
		var p := _obj_paths[sel2[0]]
		var scene: Node = null
		if path.get_extension().to_lower() in ["glb", "gltf"]:
			var doc := GLTFDocument.new(); var st := GLTFState.new()
			if doc.append_from_file(path, st) == OK: scene = doc.generate_scene(st)
		else:
			var ps0 := load(path) as PackedScene
			if ps0: scene = ps0.instantiate()
		if scene == null: _status.text = "Could not load " + path; return
		_own(scene, scene)
		var ps := PackedScene.new(); ps.pack(scene); scene.free()
		var files := LiveOverrides.mesh_files(p)
		for f2 in files:
			if FileAccess.file_exists(f2): DirAccess.remove_absolute(f2)
		DirAccess.make_dir_recursive_absolute(files[0].get_base_dir())
		ResourceSaver.save(ps, files[0])
		bridge.reload_models(p)
		_refresh_objects()
		_status.text = "Replaced %s with %s (saved to %s)." % [p, path.get_file(), files[0].replace("res://", "godot/")]


## Deletes `dir` and its parents up to res://overrides while they are empty.
static func _prune(dir: String) -> void:
	while dir.begins_with(LiveOverrides.OV) and dir.length() > LiveOverrides.OV.length():
		if not DirAccess.get_files_at(dir).is_empty() or not DirAccess.get_directories_at(dir).is_empty(): return
		DirAccess.remove_absolute(dir)
		dir = dir.get_base_dir()


static func _own(n: Node, owner_node: Node) -> void:
	for c in n.get_children():
		c.owner = owner_node
		_own(c, owner_node)


## Collects shader compile errors from the engine log.
class _ShaderLog extends Logger:
	var errors: PackedStringArray = []
	func _log_error(function: String, file: String, line: int, code: String, rationale: String, editor_notify: bool, error_type: int, script_backtrace: Array[ScriptBacktrace]) -> void:
		var msg := rationale if rationale != "" else code
		if "shader" in (msg + file + function).to_lower(): errors.append(msg)
	func _log_message(message: String, error: bool) -> void:
		if error and "SHADER" in message.to_upper(): errors.append(message.strip_edges())

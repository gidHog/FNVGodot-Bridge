extends Node3D
## Godot frontend for the GodotBridge xNVSE plugin (protocol v2, see docs/PROTOCOL.md).
## Gamebryo stays authoritative for *what* exists and *where*; Godot decides *how it looks*.

const HOST := "127.0.0.1"
const PORT := 47800
const MAGIC := 0x52424746  # "FGBR"
const PROTO := 2
enum { CH_FRAME = 1, CH_CAMERA, CH_SUN, CH_ENV, CH_DEFS, CH_XFORMS, CH_REMOVED, CH_LIGHTS, CH_LAND, CH_LAND_REMOVED, CH_ACTOR_DEF, CH_ACTOR_POSE, CH_WINDOW, CH_NODE_XFORMS, CH_REF_TEX, CH_PARTICLES, CH_EVENT, CH_UI, CH_SKY, CH_HUD, CH_TILES, CH_SHADERS, CH_EMIT, CH_GEOM_STATE }
const FORM_NPC := 0x2A
const FORM_CREATURE := 0x2B
const PLAYER_REF_ID := 0x14
const FP_ID := 0xFF000014          # plugin pseudo-actor: the player's 1st-person scene (arms, weapon)
const FP_LAYER := 1 << 19          # render layer 20: only the first-person camera sees it
const FP_FOV_DEG := 55.0           # game default fDefault1stPersonFOV (horizontal at 4:3)
const S := FNVSpace.UNITS_TO_METERS

@export var data_dir := "C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"
@export var load_budget_ms := 8.0
## Grey capsules for actors the plugin hasn't sent a body for (e.g. out of actor range).
@export var show_actors_placeholder := false
## Multiplies every mirrored game light.
@export var light_energy_scale := 1.0
## Godot omni/spot distance decay. The game's shaders light with 1 - saturate(d^2 / r^2) (SLS2029,
## disassembled): no near-field spike. Godot's window (1 - (d/r)^4)^2 alone (decay 0) follows that
## curve within a few percent; decay 1 added a 1/d spike that blew out anything next to a lamp
## (white radio and pitcher on the saloon bar) - which the old 2x energy then doubled.
@export var light_attenuation := 0.0
## Max mirrored lights that cast shadows (closest to camera).
@export var shadowed_lights := 16
## Of those, how many get seamless cube shadows (the rest dual-paraboloid).
@export var cube_shadow_lights := 4
## Replace the game's view: hides the game's 3D world, color-keys the game window and places this
## window exactly behind it, so Godot's image shows with the game's HUD on top. Toggle with F9.
@export var replace_game_view := true   # Godot is the renderer (the game's 3D stays hidden)
## Exterior sun / sky-ambient multipliers (Godot PBR vs Gamebryo's HDR look).
@export var sun_energy_scale := 2.2
@export var sky_ambient_scale := 1.6
## When false, the WorldEnvironment in main.tscn is left alone (your own look wins).
@export var mirror_environment := true

@onready var camera: Camera3D = $Camera3D
@onready var sun: DirectionalLight3D = $Sun
@onready var world_env: WorldEnvironment = $WorldEnvironment
@onready var refs_root: Node3D = $Refs
@onready var status_label: Label = $HUD/Status

var vfs: FNVFileSystem
var nif: NifLoader
var land: LandBuilder
var actor_builder: ActorBuilder
var particles: ParticleMirror
var reporter: IssueReporter
var lod: LodManager
var hud: FnvHud
var save_shot: SaveShot   # writes Godot's frame into save files (menu pictures)
var tile_ui: TileUI
var model_cache: ModelCache
var perf_overlay: PerfOverlay
var graphics_options: GraphicsOptionsWindow
var contact_shadows_fx: FnvPostEffects.ContactShadowsEffect
var heat_haze_fx: FnvPostEffects.HeatHazeEffect
var opt_sdfgi := true
var opt_ssil := true
var opt_ssr := true
var opt_exposure_scale := 0.34
var opt_heat_haze := 1.0
var _waiting: Array[int] = []   # refs whose model is still being built/loaded by the cache
var _in_menu := false
var actor_raw := {}           # refID -> [base id, ACTOR_DEF bytes, last ACTOR_POSE bytes] (F6 replay)
var _actor_geom_state := {}   # refID -> last GEOM_STATE (applied when the actor is (re)built)
var _actors := {}          # refID -> Node3D
var _actors_root: Node3D
var _tcp := StreamPeerTCP.new()
var _rx := PackedByteArray()
var _retry := 0.0
var _refs := {}            # refID -> {id, base, type, path, node, xf}
var _load_queue: Array[int] = []
var _lights := {}          # key -> Light3D
var _lands := {}           # landID -> Node3D
var _lights_root: Node3D
var _land_root: Node3D
var _last_frame_no := 0
var _interior := false
var _cell_id := 0
var _ws_id := 0
var _stats := ""
var _sky_mat: ShaderMaterial
var _sky_light: DirectionalLight3D   # soft zenith sky-dome shadow caster so objects in mountain shadow still cast ground shadows
var _topdown := false


func _ready() -> void:
	ShaderEditorWindow.apply_saved_overrides()   # saved shader replacements (F8 editor)
	if OS.get_environment("FNV_TEST_OUT") != "":   # automated in-game test (tools/fnv_test.py)
		var tr := TestRunner.new(); tr.bridge = self; add_child(tr)
	if OS.get_environment("FNV_TEST_SHADER_EDITOR") != "": _test_shader_editor.call_deferred()
	if OS.get_environment("FNV_TEST_FP") != "":   # test: a weapon model in the first-person slot
		get_tree().create_timer(4.0).timeout.connect(func():
			var w := nif.instantiate_model(OS.get_environment("FNV_TEST_FP"))
			if w == null: print("[test] fp model failed"); return
			var holder := Node3D.new(); holder.add_child(w)
			_actors_root.add_child(holder)
			_actors[FP_ID] = holder
			_setup_first_person(holder)
			holder.global_transform = camera.global_transform * Transform3D(Basis(Vector3.UP, PI * 0.5), Vector3(0.12, -0.12, -0.35))
			# center the model's geometry on that spot (weapon NIFs carry attachment offsets)
			var box := AABB(); var first := true
			for mi: MeshInstance3D in holder.find_children("*", "MeshInstance3D", true, false):
				var bb := mi.global_transform * mi.get_aabb()
				box = bb if first else box.merge(bb); first = false
			var target := camera.global_transform * Vector3(0.12, -0.12, -0.45)
			holder.global_position += target - box.get_center()
			holder.reparent(camera, true)   # test only: follow the (moving) mock camera
			print("[test] fp weapon placed")
			await get_tree().create_timer(1.5).timeout
			var aabbs := []
			for mi: MeshInstance3D in holder.find_children("*", "MeshInstance3D", true, false): aabbs.append(mi.global_transform * mi.get_aabb())
			print("[test] cam ", camera.global_position, " fpcam ", _fp_cam.global_position, " fov ", _fp_cam.fov, " meshes ", aabbs.size(), " first aabb ", aabbs[0] if aabbs.size() else null, " layers ", (holder.find_children("*", "MeshInstance3D", true, false)[0] as MeshInstance3D).layers if aabbs.size() else 0, " vp size ", _fp_vp.size, " layer vis ", _fp_layer.visible)
			await get_tree().create_timer(0.5).timeout
			_fp_vp.get_texture().get_image().save_png(OS.get_user_data_dir() + "/fp_vp.png")
			print("[test] fp world ", _fp_vp.world_3d, " root world ", get_viewport().world_3d, " find ", _fp_vp.find_world_3d(), " ", get_viewport().find_world_3d()))
	if OS.get_environment("FNV_TEST_PIP") != "":   # test: Pip-Boy arm in the 1st-person slot + fake Pip-Boy UI
		get_tree().create_timer(4.0).timeout.connect(func():
			var w := nif.instantiate_model("meshes/pipboy3000/pipboyarm.nif")
			if w == null: print("[test] pipboy model failed"); return
			var holder := Node3D.new(); holder.add_child(w)
			_actors_root.add_child(holder)
			_actors[FP_ID] = holder
			_setup_first_person(holder)
			var box := AABB(); var first := true
			for mi: MeshInstance3D in holder.find_children("*", "MeshInstance3D", true, false):
				var bb := mi.global_transform * mi.get_aabb()
				box = bb if first else box.merge(bb); first = false
			holder.global_transform = camera.global_transform * Transform3D(Basis(Vector3.RIGHT, 0.5) * Basis(Vector3.UP, 0.0), Vector3.ZERO)
			box = AABB(); first = true
			for mi: MeshInstance3D in holder.find_children("*", "MeshInstance3D", true, false):
				var bb := mi.global_transform * mi.get_aabb()
				box = bb if first else box.merge(bb); first = false
			holder.global_position += camera.global_transform * Vector3(0.0, -0.05, -0.55) - box.get_center()
			holder.reparent(camera, true)
			var amber := Color8(255, 182, 66)
			tile_ui.items = [[1, 0, 1, 0, 0, 1024, 768, 1.0, 0, 0, Color(0.25, 0.18, 0.06), "Interface/Shared/Background/pipboy.dds"],
				[2, 3, 1, 60, 40, 0, 0, 1.0, 1, 0, amber, "STATS     ITEMS     DATA"],
				[2, 2, 1, 60, 120, 0, 0, 1.0, 1, 0, amber, "Level 12   HP 245/245   AP 75/75"],
				[2, 2, 1, 60, 170, 0, 0, 1.0, 1, 0, amber, "S.P.E.C.I.A.L.   Skills   Perks   General"],
				[1, 0, 1, 50, 640, 900, 4, 1.0, 1, 0, amber, "solid.dds"]]
			tile_ui.ui_flags = 1
			print("[test] pipboy placed, screen mesh: ", _find_pip_screen()))
	if OS.get_environment("FNV_TEST_WEATHER") != "":   # test: rain + lightning without the game
		get_tree().create_timer(4.0).timeout.connect(func():
			_weather_id = 0; _update_weather_fx()
			weather_fx.set_weather({"rain": true, "thunder": 1.0, "wind": 0.3, "lightning": Color(0.8, 0.85, 1.0)})
			get_tree().create_timer(2.0).timeout.connect(func(): weather_fx._strike()))
	var env_dir := OS.get_environment("FNV_DATA")
	if env_dir != "": data_dir = env_dir
	vfs = FNVFileSystem.new(data_dir)
	nif = NifLoader.new(vfs)
	land = LandBuilder.new(nif)
	actor_builder = ActorBuilder.new(nif)
	particles = ParticleMirror.new(nif); add_child(particles)
	reporter = IssueReporter.new(self); add_child(reporter)
	_setup_ui_layer()
	var hud_layer := CanvasLayer.new(); hud_layer.layer = 11; add_child(hud_layer)
	hud = FnvHud.new(); hud.visible = false; hud_layer.add_child(hud)
	save_shot = SaveShot.new(); save_shot.name = "SaveShot"; add_child(save_shot)
	tile_ui = TileUI.new(nif); hud_layer.add_child(tile_ui)
	lod = LodManager.new(nif); add_child(lod)
	model_cache = ModelCache.new(data_dir, nif); add_child(model_cache)
	perf_overlay = PerfOverlay.new(); add_child(perf_overlay)
	get_viewport().gui_embed_subwindows = false
	graphics_options = GraphicsOptionsWindow.new(self); add_child(graphics_options)
	var args := OS.get_cmdline_user_args()
	if "--embedded" in args or "--replace" in args:   # started by the game (or play test); editor runs stay a normal window
		set_replace_game_view.call_deferred(true)
	_actors_root = Node3D.new(); _actors_root.name = "Actors"; add_child(_actors_root)
	_lights_root = Node3D.new(); _lights_root.name = "Lights"; add_child(_lights_root)
	_land_root = Node3D.new(); _land_root.name = "Land"; add_child(_land_root)
	# Light3D inherits VisualInstance3D (default layers = 1), so _fp_cam (cull_mask = FP_LAYER) culled
	# Sun and all scene lights unless FP_LAYER is included on Light3D.layers!
	if sun: sun.layers = 1 | FP_LAYER
	_sky_light = DirectionalLight3D.new()
	_sky_light.name = "SkyDomeFill"
	_sky_light.layers = 1 | FP_LAYER
	_sky_light.look_at_from_position(Vector3.ZERO, Vector3(0.08, -0.99, 0.11).normalized(), Vector3.FORWARD)
	_sky_light.shadow_enabled = true
	_sky_light.shadow_blur = 4.5
	_sky_light.shadow_opacity = 0.72
	_sky_light.directional_shadow_max_distance = 140.0
	_sky_light.directional_shadow_split_1 = 0.12
	_sky_light.directional_shadow_split_2 = 0.32
	_sky_light.directional_shadow_split_3 = 0.62
	_sky_light.directional_shadow_blend_splits = true
	_sky_light.directional_shadow_fade_start = 0.8
	_sky_light.light_specular = 0.0
	_sky_light.light_bake_mode = Light3D.BAKE_DISABLED
	_sky_light.sky_mode = DirectionalLight3D.SKY_MODE_LIGHT_ONLY
	_sky_light.visible = false
	add_child(_sky_light)
	var env := world_env.environment
	if env.sky:
		_sky_mat = ShaderMaterial.new()
		_sky_mat.shader = preload("res://shaders/fnv_sky.gdshader")
		env.sky.sky_material = _sky_mat
	var comp := Compositor.new()
	contact_shadows_fx = FnvPostEffects.ContactShadowsEffect.new()
	heat_haze_fx = FnvPostEffects.HeatHazeEffect.new()
	comp.compositor_effects = [contact_shadows_fx, heat_haze_fx]
	world_env.compositor = comp
	if graphics_options: graphics_options.apply_all(false)
	# Test hook: FNV_SCREENSHOT=<png> FNV_SCREENSHOT_AFTER=<sec> saves a frame and quits.
	var shot := OS.get_environment("FNV_SCREENSHOT")
	if shot != "":
		var after := float(OS.get_environment("FNV_SCREENSHOT_AFTER")) if OS.get_environment("FNV_SCREENSHOT_AFTER") != "" else 6.0
		get_tree().create_timer(after).timeout.connect(func():
			if OS.get_environment("FNV_TOPDOWN") != "":
				# debug: look straight down from above the player; near plane cuts away ceilings
				_topdown = true
				var cp := camera.global_position
				camera.global_transform = Transform3D(Basis.looking_at(Vector3.DOWN, Vector3.FORWARD), cp + Vector3(0, 9, 0))
				camera.fov = 100.0
				camera.near = 6.5
				await get_tree().process_frame
				await get_tree().process_frame
			await RenderingServer.frame_post_draw
			get_viewport().get_texture().get_image().save_png(shot)
			print("screenshot saved ", shot, "  ", _status_line())
			if OS.get_environment("FNV_PICK") != "": _debug_pick(OS.get_environment("FNV_PICK"))
			get_tree().quit())


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		match event.keycode:
			KEY_F8: _open_shader_editor()
			KEY_F10: if graphics_options: graphics_options.toggle_menu()
			KEY_F3: _cycle_perf_hud()


func _cycle_perf_hud() -> void:
	if perf_overlay == null: return
	var m := perf_overlay.cycle_mode()
	if graphics_options:
		graphics_options.cfg.perf_hud = m
		graphics_options._sync_ui_from_cfg()
		graphics_options.save_settings()


func set_replace_game_view(on: bool) -> void:
	replace_game_view = on
	_send_display_mode()
	var win := get_window()
	win.borderless = on
	win.unfocusable = on      # keyboard/mouse stay with the game window underneath
	win.mouse_passthrough = on
	win.always_on_top = false # docked as a child of the game window (EMBED), not floating on top
	hud.visible = false   # the game's real HUD comes through TileUI
	if not on: win.size = Vector2i(1600, 900)
	status_label.visible = not on


func _send_display_mode() -> void:
	if _tcp.get_status() == StreamPeerTCP.STATUS_CONNECTED:
		var v := 1 if replace_game_view else 0
		_tcp.put_data(("HIDE3D %d
UICAP 0
" % v).to_utf8_buffer())
		if false:   # (docking removed: the plugin places this window over the game window)
			var hwnd := DisplayServer.window_get_native_handle(DisplayServer.WINDOW_HANDLE)
			_tcp.put_data(("EMBED %d
" % hwnd).to_utf8_buffer())


var _game_rect := Rect2i()


var _ui_rect: TextureRect
var _ui_tex: ImageTexture


func _setup_ui_layer() -> void:
	var layer := CanvasLayer.new(); layer.layer = 10; add_child(layer)
	_ui_rect = TextureRect.new()
	_ui_rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	_ui_rect.stretch_mode = TextureRect.STRETCH_SCALE
	_ui_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_ui_rect.visible = false
	layer.add_child(_ui_rect)


## Game UI layer (HUD, menus, Pip-Boy, first-person arms/weapon) captured from the game's back
## buffer while its 3D world is culled. Row RLE: [u16 transparent][u16 opaque][RGBA8 * opaque].
func _on_ui(p: PackedByteArray, o: int) -> void:
	var w := p.decode_u32(o); var h := p.decode_u32(o + 4); o += 8
	var out := PackedByteArray()
	var row_px := 0
	while row_px < w * h and o + 4 <= p.size():
		var t := p.decode_u16(o); var n := p.decode_u16(o + 2); o += 4
		if t > 0: out.resize(out.size() + t * 4)
		if n > 0:
			out.append_array(p.slice(o, o + n * 4)); o += n * 4
		row_px += t + n
	if out.size() != w * h * 4: return
	var img := Image.create_from_data(w, h, false, Image.FORMAT_RGBA8, out)
	if _ui_tex == null or _ui_tex.get_size() != Vector2(w, h):
		_ui_tex = ImageTexture.create_from_image(img)
		_ui_rect.texture = _ui_tex
	else:
		_ui_tex.update(img)


## Weather cloud layers: u32 weather id, 4 x (str16 texture, u8 speed)
var weather_fx: WeatherFX
var _weather_id := 0


func _on_sky(p: PackedByteArray, o: int) -> void:
	_weather_id = p.decode_u32(o)
	_update_weather_fx()
	o += 4
	var on := Vector4.ZERO; var spd := Vector4.ZERO
	for i in 4:
		var r := ActorBuilder._str16(p, o); o = r[1]
		spd[i] = float(p[o]); o += 1
		var t: Texture2D = nif.get_texture(r[0]) if String(r[0]) != "" else null
		if t: _sky_mat.set_shader_parameter("cloud%d" % i, t); on[i] = 1.0
	_sky_mat.set_shader_parameter("cloud_enabled", on)
	_sky_mat.set_shader_parameter("cloud_speed", spd)


func _on_hud(p: PackedByteArray, o: int) -> void:
	var menu := hud.apply(p, o)
	hud.set_heading(-camera.global_basis.z)
	# menus are rendered by TileUI now; nothing to step aside for
	_in_menu = menu


func _on_window(p: PackedByteArray, o: int) -> void:
	var r := Rect2i(p.decode_s32(o), p.decode_s32(o + 4), p.decode_s32(o + 8), p.decode_s32(o + 12))
	var hidden_3d := p[o + 17] == 1
	if replace_game_view and not hidden_3d: _send_display_mode()  # plugin restarted / reconnected
	tile_ui.game_size = Vector2(r.size) if r.size.x > 0 else tile_ui.game_size
	# (window placement is done by the plugin: Godot is docked inside the game window)
	_game_rect = r


## Warm-up: models of the cells around the player (a ring beyond the game's loaded 5x5 grid) are
## loaded from the model cache before the game streams those cells in - they appear immediately
## instead of popping in. Nearest cells first, a few loads started per frame.
var _warm_cell := Vector2i(1 << 30, 0)
var _warm_ws := 0
var _warm_queue: Array[String] = []
var _warm_pos := 0
var _warm_cells_todo: Array[Vector2i] = []
var _warm_seen := {}   # base form ids already queued for this centre
const WARM_RADIUS := 3   # cells around the player (7 x 7)


func _warm_cells() -> void:
	if _interior or lod.esm == null or not lod.esm.ready or model_cache == null: return
	var gx := camera.global_position.x / FNVSpace.UNITS_TO_METERS
	var gy := -camera.global_position.z / FNVSpace.UNITS_TO_METERS
	var c := Vector2i(floori(gx / 4096.0), floori(gy / 4096.0))
	if c != _warm_cell or _ws_id != _warm_ws:
		# new centre: list the cells nearest first; they are scanned over the next frames
		# (scanning all 49 at once cost a 10+ ms hitch at every cell border in the Strip)
		_warm_cell = c; _warm_ws = _ws_id
		_warm_cells_todo.clear()
		for ring in WARM_RADIUS + 1:
			for dx in range(-ring, ring + 1):
				for dy in range(-ring, ring + 1):
					if maxi(absi(dx), absi(dy)) == ring: _warm_cells_todo.append(c + Vector2i(dx, dy))
		_warm_cells_todo.reverse()   # pop_back = nearest first
		_warm_queue.clear(); _warm_pos = 0; _warm_seen.clear()
	var t_end := Time.get_ticks_usec() + 1000   # at most ~1 ms per frame
	for n in 2:
		if _warm_cells_todo.is_empty(): break
		var cc: Vector2i = _warm_cells_todo.pop_back()
		var refs := lod.esm.cell_refs(_ws_id, cc.x, cc.y)
		if refs.is_empty(): continue
		for base in (refs[0] as PackedInt32Array):
			if _warm_seen.has(base): continue
			_warm_seen[base] = true
			var m: String = lod.esm.base_model(base)[0]
			if m != "": _warm_queue.append(m)
	var started := 0; var checked := 0
	while _warm_pos < _warm_queue.size() and started < 6 and checked < 48 and Time.get_ticks_usec() < t_end:
		if model_cache.prefetch(_warm_queue[_warm_pos]): started += 1
		_warm_pos += 1; checked += 1


func _process(delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	_pump_network(delta)
	var t1 := Time.get_ticks_usec()
	var tsec := Time.get_ticks_msec() * 0.001
	for sm in nif.scroll_materials: (sm[0] as StandardMaterial3D).uv1_offset = Vector3(fposmod(sm[1].x * tsec, 1.0), fposmod(sm[1].y * tsec, 1.0), 0.0)
	_prof_add("uvscroll", t1)
	if _tcp.get_status() == StreamPeerTCP.STATUS_CONNECTED and _last_frame_no > 0:
		t1 = Time.get_ticks_usec()
		if lod.esm == null and land and land.esm:
			lod.esm = land.esm; lod.loaded_lands = _lands; lod.model_cache = model_cache; lod.water_material_fn = _water_material; actor_builder.esm = land.esm
		lod.update(_ws_id, _interior, camera.global_position)
		_warm_cells()
		_prof_add("lod", t1)
		_update_grading()
		_tune_gi()
		_update_interior_gi()
	t1 = Time.get_ticks_usec()
	_process_load_queue()
	_prof_add("loadqueue", t1)
	_update_first_person()
	_update_pipboy()
	_update_underwater()
	if contact_shadows_fx:
		contact_shadows_fx.sun_dir_world = -sun.global_basis.z if sun else Vector3(0.2, -0.8, 0.3)
	if heat_haze_fx:
		heat_haze_fx.time_sec = tsec
		var wet := weather_fx.wetness if weather_fx else 0.0
		var dry_noon := 0.0 if _interior else clampf((_ext_daylight - 0.35) / 0.55, 0.0, 1.0) * (1.0 - clampf(wet * 4.0, 0.0, 1.0))
		heat_haze_fx.intensity = dry_noon * opt_heat_haze
	_prof_add("TOTAL", t0)
	_prof_tick(delta)
	status_label.text = _status_line() + "
" + prof_text


## Debug: prints refs whose meshes are hit by rays through the given screen points ("x,y;x,y" in 0..1).
func _debug_pick(spec: String) -> void:
	var vp := get_viewport().get_visible_rect().size
	for pt in spec.split(";"):
		var xy := pt.split(",")
		var sp := Vector2(float(xy[0]) * vp.x, float(xy[1]) * vp.y)
		var from := camera.project_ray_origin(sp)
		var dir := camera.project_ray_normal(sp)
		var hits := []
		for root in [refs_root, _actors_root, _land_root]:
			for mi: MeshInstance3D in root.find_children("*", "MeshInstance3D", true, false):
				if not mi.is_visible_in_tree(): continue
				var box := mi.global_transform * mi.get_aabb()
				if box.intersects_ray(from, dir) == null: continue
				# triangle-accurate (static pose; skinned meshes use their bind pose)
				var inv := mi.global_transform.affine_inverse()
				var tm := mi.mesh.generate_triangle_mesh()
				var r := tm.intersect_ray(inv * from, (inv.basis * dir).normalized()) if tm else {}
				var hit = mi.global_transform * r.position if not r.is_empty() else null
				if hit != null:
					var owner_node: Node = mi
					while owner_node.get_parent() not in [refs_root, _actors_root, _land_root]: owner_node = owner_node.get_parent()
					var id := String(owner_node.name)
					var path: String = _refs[id.hex_to_int()].path if id.is_valid_hex_number() and _refs.has(id.hex_to_int()) else ""
					hits.append([from.distance_to(hit), id, String(mi.name), path])
		hits.sort_custom(func(a, b): return a[0] < b[0])
		print("PICK ", pt, ":")
		for h in hits.slice(0, 6): print("   %.2fm  ref %s  mesh %s  %s" % h)


var _graded_ws := -1


## Worldspace color grading (the game's image space "LUT") from the plugins' IMGS record.
## Real-time GI (SDFGI): interiors must not read sky light (it leaks through walls) and need
## finer cells; exteriors use the sky and larger cascades.
var _gi_interior := -1


## Modern atmosphere: volumetric fog the sun and lamps shine through (god rays, dust haze, light
## shafts indoors). Its density follows the game's own fog distance (dust storms -> thick), its
## colour the game's fog colour. Auto-exposure adapts between desert noon and dark interiors.
@export var volumetric_strength := 1.0
var _cam_attr: CameraAttributesPractical


func _update_volumetrics(env: Environment, fog_col: Color, fog_end_m: float) -> void:
	if _cam_attr == null and world_env:
		_cam_attr = CameraAttributesPractical.new()
		_cam_attr.auto_exposure_enabled = true
		_cam_attr.auto_exposure_scale = opt_exposure_scale
		_cam_attr.auto_exposure_speed = 0.6
		_cam_attr.auto_exposure_min_sensitivity = 35.0
		_cam_attr.auto_exposure_max_sensitivity = 260.0
		world_env.camera_attributes = _cam_attr
	if _cam_attr:
		_cam_attr.auto_exposure_scale = opt_exposure_scale
		# Interiors are intentionally dim; outdoors at night, cap sensitivity low (~68 ISO) so dark
		# Mojave nights stay dark instead of auto-exposure boosting midnight 5x into daytime!
		_cam_attr.auto_exposure_max_sensitivity = 220.0 if _interior else lerpf(68.0, 260.0, _ext_daylight)
	env.volumetric_fog_enabled = volumetric_strength > 0.0
	if not env.volumetric_fog_enabled: return
	var d := 0.0
	# the game's own distance fog is already applied on top: this only adds light shafts/haze
	if fog_end_m > 1.0: d = clampf(0.7 / fog_end_m, 0.0003, 0.015)   # light haze over the open desert, denser in storms
	d = maxf(d, 0.001 if _interior else 0.0005)                    # interiors: faint shafts (0.006 turned lamps into white discs)
	env.volumetric_fog_density = d * volumetric_strength
	env.volumetric_fog_albedo = fog_col.lerp(Color(0.88, 0.8, 0.68), 0.5) if fog_end_m > 1.0 else Color(0.85, 0.8, 0.72)
	env.volumetric_fog_anisotropy = 0.65          # forward scattering: bright towards the sun
	env.volumetric_fog_length = 96.0 if _interior else 320.0
	env.volumetric_fog_detail_spread = 2.0
	env.volumetric_fog_sky_affect = 0.15
	env.volumetric_fog_ambient_inject = 0.18


func _tune_gi() -> void:
	if world_env == null or world_env.environment == null: return
	var k := 1 if _interior else 0
	if k == _gi_interior: return
	_gi_interior = k
	var e := world_env.environment
	e.sdfgi_enabled = opt_sdfgi and not (_interior and _gi_node != null)
	e.sdfgi_use_occlusion = true
	e.sdfgi_read_sky_light = not _interior
	e.sdfgi_bounce_feedback = 0.5
	e.sdfgi_energy = 1.0 if _interior else 0.8
	e.sdfgi_cascades = 4 if _interior else 6
	e.sdfgi_min_cell_size = 0.1 if _interior else 0.2
	e.ssil_enabled = opt_ssil
	e.ssil_intensity = 1.2
	e.volumetric_fog_gi_inject = 1.0


## Pre-computed interior lighting (tools/interior_gi_bake.gd): entering an interior that has a
## bake loads its VoxelGI. The game's lights stay real-time and bounce through the baked voxels;
## SDFGI (coarse, leaks light through thin walls) is switched off while the bake is active.
const INTERIOR_GI_DIR := "user://fnv_cache/interior_gi"
## Strength of the baked interior bounce light.
@export var interior_gi_energy := 1.25
var _gi_cell := -1
var _gi_node: VoxelGI
var _gi_loading := ""


func _update_interior_gi() -> void:
	var want := _cell_id if _interior else 0
	if want != _gi_cell:
		_gi_cell = want
		if _gi_node: _gi_node.queue_free(); _gi_node = null
		_gi_loading = ""
		if want != 0:
			var p := "%s/%08X.scn" % [INTERIOR_GI_DIR, want]
			if FileAccess.file_exists(p) and ResourceLoader.load_threaded_request(p, "PackedScene") == OK:
				_gi_loading = p
		_apply_gi_mode()
	if _gi_loading != "":
		var st := ResourceLoader.load_threaded_get_status(_gi_loading)
		if st == ResourceLoader.THREAD_LOAD_LOADED:
			var ps := ResourceLoader.load_threaded_get(_gi_loading) as PackedScene
			_gi_loading = ""
			var n := ps.instantiate() as VoxelGI if ps else null
			if n and int(n.get_meta("fnv_gi_version", 0)) >= 1:
				if n.data: n.data.energy = interior_gi_energy
				add_child(n)
				_gi_node = n
				print("[gi] interior lighting loaded for cell %08X" % _gi_cell)
			elif n:
				n.queue_free()
			_apply_gi_mode()
		elif st != ResourceLoader.THREAD_LOAD_IN_PROGRESS:
			_gi_loading = ""


func _apply_gi_mode() -> void:
	if world_env == null or world_env.environment == null: return
	world_env.environment.sdfgi_enabled = opt_sdfgi and not (_interior and _gi_node != null)
	# Disable single-ray screen-space reflections indoors: without multi-ray roughness cone blur,
	# SSR smears sharp bright streaks of windows and lanterns across wooden saloon walls & floors.
	world_env.environment.ssr_enabled = opt_ssr and not _interior


func _update_grading() -> void:
	var key := -2 if _interior else _ws_id
	if key == _graded_ws or not land.esm.ready or not mirror_environment: return
	_graded_ws = key
	var env := world_env.environment
	var g: Dictionary = {} if _interior else land.esm.worldspace_grading(_ws_id)
	env.adjustment_enabled = true
	env.adjustment_saturation = g.get("saturation", 0.95)
	env.adjustment_contrast = g.get("contrast", 1.0)
	env.adjustment_brightness = g.get("brightness", 1.0)
	var tint: Color = g.get("tint", Color.WHITE)
	var amt := clampf(float(g.get("tint_amount", 0.0)), 0.0, 1.0)
	var grad := Gradient.new()
	grad.set_color(0, Color.BLACK)
	grad.set_color(1, Color.WHITE.lerp(tint, amt))
	var gt := GradientTexture1D.new(); gt.gradient = grad
	env.adjustment_color_correction = gt
	print("[grading] ws %08X %s" % [_ws_id, g])


func _status_line() -> String:
	var conn := "waiting for game (start via nvse_loader.exe)"
	match _tcp.get_status():
		StreamPeerTCP.STATUS_CONNECTED: conn = "connected to game"
		StreamPeerTCP.STATUS_CONNECTING: conn = "connecting..."
	return "%s\n%s\nrefs: %d  queued: %d  waiting: %d  lights: %d  land: %d  frame: %d\n%s" % [
		conn, model_cache.status() if model_cache else "", _refs.size(), _load_queue.size(), _waiting.size(), _lights.size(), _lands.size(), _last_frame_no, _stats]


# ------------------------------------------------------------------ networking
func _pump_network(delta: float) -> void:
	_tcp.poll()
	var st := _tcp.get_status()
	if st == StreamPeerTCP.STATUS_NONE or st == StreamPeerTCP.STATUS_ERROR:
		# started by the game (--embedded): the game is gone -> so is the renderer
		# (only when the game is really gone: no reconnect for 5 s)
		if _was_connected and "--embedded" in OS.get_cmdline_user_args():
			_lost_for += delta
			if _lost_for > 5.0: get_tree().quit(); return
		_retry -= delta
		if _retry <= 0.0:
			_retry = 1.0
			_rx.clear()
			if st == StreamPeerTCP.STATUS_ERROR: _tcp.disconnect_from_host()
			_clear_all()
			_tcp.connect_to_host(HOST, PORT)
		return
	if st != StreamPeerTCP.STATUS_CONNECTED: return
	_was_connected = true
	_lost_for = 0.0
	var avail := _tcp.get_available_bytes()
	if avail > 0:
		var res := _tcp.get_data(avail)
		if res[0] == OK: _rx.append_array(res[1])
	var consumed := 0
	var msgs: Array[PackedByteArray] = []
	while _rx.size() - consumed >= 12:
		if _rx.decode_u32(consumed) != MAGIC or _rx.decode_u32(consumed + 4) != PROTO:
			push_error("bridge: stream desync or protocol mismatch (plugin v%d, expected v%d)" % [_rx.decode_u32(consumed + 4), PROTO])
			_tcp.disconnect_from_host(); _rx.clear(); return
		var len := _rx.decode_u32(consumed + 8)
		if _rx.size() - consumed < 12 + len: break
		msgs.append(_rx.slice(consumed + 12, consumed + 12 + len))
		consumed += 12 + len
	if consumed > 0: _rx = _rx.slice(consumed)
	# Delta chunks (defs, transforms, removals, land, node transforms) are applied from every
	# message in order; latest-state chunks (camera, sun, env, lights, poses) only from the newest,
	# so Godot never falls behind the game.
	for i in msgs.size():
		_apply_message(msgs[i], i == msgs.size() - 1)
	_backlog = msgs.size()


func _clear_all() -> void:
	for id in _refs:
		var n: Node3D = _refs[id].node
		if n: n.queue_free()
	_refs.clear(); _load_queue.clear()
	for k in _lights: _lights[k].queue_free()
	_lights.clear()
	for k in _lands:
		if _lands[k] != null: _lands[k].queue_free()
	_lands.clear()
	for k in _actors: _actors[k].queue_free()
	_actors.clear()


const LATEST_ONLY := [CH_SHADERS, CH_TILES, CH_HUD, CH_UI, CH_CAMERA, CH_SUN, CH_ENV, CH_LIGHTS, CH_ACTOR_POSE, CH_WINDOW, CH_PARTICLES]
var _backlog := 0


func _apply_message(p: PackedByteArray, newest := true) -> void:
	var o := 0
	while o + 8 <= p.size():
		var type := p.decode_u32(o)
		var len := p.decode_u32(o + 4)
		var b := o + 8
		if not newest and type in LATEST_ONLY:
			o = b + len
			continue
		var t0 := Time.get_ticks_usec()
		_dispatch(type, p, b)
		_prof_add("ch%d" % type, t0)
		o = b + len


## Profiling: microseconds per subsystem, summed over 2 s windows (shown in the status line,
## printed with FNV_PROFILE=1).
var _prof := {}
var _prof_t := 0.0
var _prof_frames := 0
var prof_text := ""


func _prof_add(key: String, t0: int) -> void:
	_prof[key] = _prof.get(key, 0) + Time.get_ticks_usec() - t0


func _prof_tick(delta: float) -> void:
	if _prof_frames == 0 and _prof_t == 0.0:
		RenderingServer.viewport_set_measure_render_time(get_viewport().get_viewport_rid(), true)
	_prof_frames += 1
	_prof_t += delta
	if _prof_t < 2.0: return
	var keys := _prof.keys()
	keys.sort_custom(func(a, b): return _prof[a] > _prof[b])
	var parts := PackedStringArray()
	for k in keys.slice(0, 7): parts.append("%s %.1f" % [k, _prof[k] / 1000.0 / _prof_frames])
	prof_text = "fps %d  cpu ms/frame: %s
draws %d  prims %dk  gpu %.1fms" % [
		Engine.get_frames_per_second(), ", ".join(parts),
		RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME),
		RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME) / 1000,
		RenderingServer.viewport_get_measured_render_time_gpu(get_viewport().get_viewport_rid())]
	if OS.get_environment("FNV_PROFILE") != "": print("[prof] ", prof_text.replace("
", "  "))
	_prof.clear(); _prof_t = 0.0; _prof_frames = 0


func _dispatch(type: int, p: PackedByteArray, b: int) -> void:
	match type:
		CH_FRAME: _on_frame(p, b)
		CH_CAMERA: _on_camera(p, b)
		CH_SUN: _on_sun(p, b)
		CH_ENV: _on_env(p, b)
		CH_DEFS: _on_defs(p, b)
		CH_XFORMS: _on_xforms(p, b)
		CH_REMOVED: _on_removed(p, b)
		CH_LIGHTS: _on_lights(p, b)
		CH_LAND: _on_land(p, b)
		CH_LAND_REMOVED: _on_land_removed(p, b)
		CH_ACTOR_DEF: _on_actor_def(p, b)
		CH_ACTOR_POSE: _on_actor_pose(p, b)
		CH_NODE_XFORMS: _on_node_xforms(p, b)
		CH_WINDOW: _on_window(p, b)
		CH_REF_TEX: _on_ref_tex(p, b)
		CH_PARTICLES: particles.apply(p, b)
		CH_UI: _on_ui(p, b)
		CH_SKY: _on_sky(p, b)
		CH_HUD: _on_hud(p, b)
		CH_TILES: tile_ui.apply(p, b)
		CH_SHADERS: _on_shaders(p, b)
		CH_EMIT: _on_emit(p, b)
		CH_GEOM_STATE: _on_geom_state(p, b)
		CH_EVENT:
			match p.decode_u32(b):
				1: reporter.request()  # F6 pressed in the game
				3: _open_shader_editor()  # F8 pressed in the game
				4:  # the game saved: put Godot's picture into the save
					var l := p.decode_u16(b + 4)
					save_shot.on_game_saved(p.slice(b + 6, b + 6 + l).get_string_from_utf8())
				5:  # F11: comparison screenshot - the game's own frame is on disk, take ours now
					var l5 := p.decode_u16(b + 4)
					_comparison_shot(p.slice(b + 6, b + 6 + l5).get_string_from_utf8())
				6:  # F10: Graphics Options menu
					if graphics_options: graphics_options.toggle_menu()
				7:  # F3: cycle performance HUD (Detailed -> Compact -> Off)
					_cycle_perf_hud()
				2: pass  # (F7 toggle removed: Godot is always the renderer)
		_: pass  # unknown chunk from a newer plugin: skip


static func _shot_dir() -> String:
	return ProjectSettings.globalize_path("res://..").path_join("screenshots")


## F11: saves Godot's frame and the game's own render of the same moment side by side:
## screenshots/<time>_1_godot.png, <time>_2_original.png and <time>_compare.png (both halves).
func _comparison_shot(game_bmp: String) -> void:
	await RenderingServer.frame_post_draw
	var mine := get_viewport().get_texture().get_image()
	var stamp := Time.get_datetime_string_from_system().replace(":", "-")
	var sdir := _shot_dir()
	DirAccess.make_dir_recursive_absolute(sdir)
	var base := "%s/%s" % [sdir, stamp]
	mine.save_png(base + "_1_godot.png")
	var orig := Image.load_from_file(game_bmp)
	if orig == null:
		push_warning("[shot] game frame missing: " + game_bmp)
		return
	orig.save_png(base + "_2_original.png")
	DirAccess.remove_absolute(game_bmp)
	# side by side at the Godot frame's size
	var o2 := orig.duplicate() as Image
	o2.convert(mine.get_format())
	if o2.get_size() != mine.get_size(): o2.resize(mine.get_width(), mine.get_height(), Image.INTERPOLATE_LANCZOS)
	var both := Image.create(mine.get_width() * 2, mine.get_height(), false, mine.get_format())
	both.blit_rect(mine, Rect2i(Vector2i.ZERO, mine.get_size()), Vector2i.ZERO)
	both.blit_rect(o2, Rect2i(Vector2i.ZERO, o2.get_size()), Vector2i(mine.get_width(), 0))
	both.save_png(base + "_compare.png")
	print("[shot] comparison saved: ", base)


static func _floats(p: PackedByteArray, o: int, n: int) -> PackedFloat32Array:
	return p.slice(o, o + n * 4).to_float32_array()


static func _vec(p: PackedByteArray, o: int) -> Vector3:
	return Vector3(p.decode_float(o), p.decode_float(o + 4), p.decode_float(o + 8))


static func _col(p: PackedByteArray, o: int) -> Color:
	return Color(p.decode_float(o), p.decode_float(o + 4), p.decode_float(o + 8))


# ------------------------------------------------------------------ chunk handlers
var _con_sent := false
var _was_connected := false
var _lost_for := 0.0

func _on_frame(p: PackedByteArray, o: int) -> void:
	# test automation: FNV_CON="load autosave" runs one console line in the game once connected
	if not _con_sent and OS.get_environment("FNV_CON") != "":
		_con_sent = true
		_tcp.put_data(("CON " + OS.get_environment("FNV_CON") + "\n").to_utf8_buffer())
	_last_frame_no = p.decode_u32(o)
	_interior = p[o + 4] == 1
	EmissiveLights.interior_active = _interior
	_cell_id = p.decode_u32(o + 8)
	_ws_id = p.decode_u32(o + 12)
	_stats = ("interior cell %08X" % _cell_id) if _interior else ("exterior, worldspace %08X" % _ws_id)


func _on_camera(p: PackedByteArray, o: int) -> void:
	if _topdown: return
	var m := _floats(p, o, 9)
	camera.global_transform = FNVSpace.camera_to_godot(m, _vec(p, o + 36))
	var fr := _floats(p, o + 52, 6)  # l r t b near far
	if fr[2] > 0.0001: _fp_tan_half = fr[2]
	var world_fov := p.decode_float(o + 76)
	camera.keep_aspect = Camera3D.KEEP_HEIGHT
	# The frustum read at main-loop time belongs to the first-person viewmodel pass (55 deg);
	# the world uses the player's world FOV: horizontal at 4:3, widened (Hor+) for wider screens.
	# Verified with a synchronized capture (Doc Mitchell's head size matches).
	if world_fov > 10.0:
		camera.fov = rad_to_deg(2.0 * atan(tan(deg_to_rad(world_fov) * 0.5) * 0.75))
	elif fr[2] > 0.0001:
		camera.fov = rad_to_deg(2.0 * atan(fr[2]))
	camera.near = maxf(fr[4] * S, 0.01)
	camera.far = maxf(fr[5] * S, 100.0)


var _sun_dir := Vector3.ZERO   # direction the shadow-casting light was last turned to
var _ext_daylight := 1.0       # 0 at night, 1 by day (scales exterior sky, ambient & auto-exposure)


func _on_sun(p: PackedByteArray, o: int) -> void:
	var d := FNVSpace.dir(_vec(p, o))
	if d.length() < 0.001: return
	d = d.normalized()
	# Moonlight (like MoonlightNVSE): at night the game's directional light comes from the sun
	# below the horizon (lighting from underneath). Also check _ext_daylight from GameHour in case
	# FNV's directional light stays above the horizon at night!
	var night := (d.y > 0.0 or _ext_daylight < 0.15) and not _interior
	if night and d.y > 0.0:
		d = Vector3(-d.x, -maxf(absf(d.y), 0.26), -d.z).normalized()
	elif night:
		d = Vector3(d.x, -maxf(absf(d.y), 0.26), d.z).normalized()
	# The game moves the sun a little every frame; re-orienting the shadow map each frame makes
	# shadow edges crawl and flicker. Turn the light only in steps of ~0.3 degrees.
	if _sun_dir == Vector3.ZERO or _sun_dir.dot(d) < 0.999986:
		_sun_dir = d
		sun.look_at_from_position(Vector3.ZERO, d, Vector3.UP if absf(d.y) < 0.99 else Vector3.FORWARD)
	var lc := _col(p, o + 12)
	sun.light_color = lc.lerp(Color(0.55, 0.68, 1.0), 0.55) if night else lc
	sun.shadow_blur = 2.5 if night else 1.0
	# Gamebryo colors are display-referred (0..1) and FNV's HDR pass brightens them; Godot's PBR
	# + AgX needs more energy by day, while night moonlight must stay subtle (0.12x) so night looks dark!
	sun.light_energy = clampf(p.decode_float(o + 36), 0.0, 2.0) * (1.0 if _interior else sun_energy_scale)
	if night: sun.light_energy *= 0.09
	else: sun.light_energy *= lerpf(0.09, 1.0, _ext_daylight)
	# daylight 0..1 (exteriors, sun above the horizon): fades ambient glow effects by day
	var dl := 0.0 if (_interior or night) else minf(clampf(p.decode_float(o + 36) / 1.5, 0.0, 1.0), _ext_daylight)
	RenderingServer.global_shader_parameter_set("fnv_daylight", dl)
	RenderingServer.global_shader_parameter_set("fnv_sun_dir", d)
	if not _interior: RenderingServer.global_shader_parameter_set("fnv_window_daylight", dl)


## Window light indoors (game windows/light shafts): warm daylight, dark blue moonlight at night.
const INTERIOR_DAY_EMITTANCE := Color(0.84, 0.70, 0.48)   # measured: saloon windows in a game capture (213, 179, 123)
const INTERIOR_NIGHT_EMITTANCE := Color(0.10, 0.125, 0.19)


## 0 at night, 1 by day, with ~2 h of dawn and dusk (FNV's default climate: sunrise ~6, sunset ~19-20).
static func _hour_daylight(h: float) -> float:
	return smoothstep(5.0, 7.0, h) * (1.0 - smoothstep(18.5, 20.5, h))


func _on_env(p: PackedByteArray, o: int) -> void:
	_update_interior_water(p.decode_float(o + 152))   # f32 water height (interiors; NaN if none)
	if not mirror_environment: return
	var env := world_env.environment
	var has_fog := p[o] == 1
	var has_sky := p[o + 1] == 1
	var has_cell := p[o + 2] == 1
	var f := o + 4
	var fog_col := _col(p, f); var fog_start := p.decode_float(f + 12); var fog_end := p.decode_float(f + 16)
	var s := f + 24
	var c := s + 19 * 4
	var hour := p.decode_float(s + 18 * 4)   # GameHour global (-1: unknown)
	if hour >= 0.0 and hour <= 24.0:
		_ext_daylight = _hour_daylight(hour)
		if not _interior and _cam_attr:
			_cam_attr.auto_exposure_max_sensitivity = lerpf(96.0, 260.0, _ext_daylight)
	if _interior and hour >= 0.0 and hour <= 24.0:
		# Indoors the game's Sky keeps its colours from the last exterior visit (a save loaded at
		# night left windows and light shafts moonlit blue at noon): derive them from the clock.
		var wd := _hour_daylight(hour)
		RenderingServer.global_shader_parameter_set("fnv_window_daylight", wd)
		nif.set_emittance(INTERIOR_NIGHT_EMITTANCE.lerp(INTERIOR_DAY_EMITTANCE, wd))
	elif has_sky:
		# sun directional color: drives External_Emittance effects, distant imposters & window light.
		# WastelandNV weather keeps sunDirectional bright (#a6bfd2) at night and relies on D3D9's night
		# ImageSpaceModifier to darken it, so scale exterior emittance down at night!
		var ext_em := _col(p, s + 15 * 4)
		var em_s := lerpf(0.14, 1.0, _ext_daylight)
		nif.set_emittance(Color(ext_em.r * em_s, ext_em.g * em_s, ext_em.b * em_s, 1.0))
	if _interior:
		if _sky_light: _sky_light.visible = false
		RenderingServer.global_shader_parameter_set("fnv_ext_ambient", Vector3.ZERO)
		env.background_mode = Environment.BG_COLOR
		env.background_color = fog_col if has_fog else Color.BLACK
		if has_cell:
			var cell_amb := _col(p, c)
			env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
			env.ambient_light_color = cell_amb
			env.ambient_light_energy = 1.0
			var ca_lin := cell_amb.srgb_to_linear()
			RenderingServer.global_shader_parameter_set("fnv_smoke_light",
				Vector3(maxf(ca_lin.r, 0.14), maxf(ca_lin.g, 0.14), maxf(ca_lin.b, 0.14)) * 1.45)
			# the live fog property (what the game renders with) wins over the cell's authored values
			if not has_fog:
				fog_col = _col(p, c + 24)
				fog_start = p.decode_float(c + 36); fog_end = p.decode_float(c + 40)
			env.background_color = fog_col
	else:
		env.background_mode = Environment.BG_SKY
		# Distant land must fade into the horizon behind it. WastelandNV weather keeps horizon & fog
		# bright (#3a3947..#585668) at midnight and relies on D3D9's Night ImageSpaceModifier to darken
		# them — scale both horizon & fog down at night so distant LODs never glow against a black sky!
		var night_fog_s := lerpf(0.12, 1.0, _ext_daylight)
		var night_hor_s := lerpf(0.16, 1.0, _ext_daylight)
		if has_sky:
			var hor_raw := _col(p, s + 24)
			fog_col = hor_raw.lerp(fog_col, 0.2)
		fog_col = Color(fog_col.r * night_fog_s, fog_col.g * night_fog_s, fog_col.b * night_fog_s, 1.0)
		if has_sky and _sky_mat:
			_sky_mat.set_shader_parameter("sky_top_color", _col(p, s))
			_sky_mat.set_shader_parameter("ground_bottom_color", _col(p, s + 12) * night_hor_s)
			var hor_col := _col(p, s + 24)
			hor_col = Color(hor_col.r * night_hor_s, hor_col.g * night_hor_s, hor_col.b * night_hor_s, 1.0)
			_sky_mat.set_shader_parameter("sky_horizon_color", hor_col)
			_sky_mat.set_shader_parameter("ground_horizon_color", hor_col)
			_sky_mat.set_shader_parameter("sun_tint", _col(p, s + 60))
			env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
			var sky_amb := _col(p, s + 48)
			# Normalize night sky_amb across climates: Strip night is ~0.12 lum while WastelandNV night
			# is #acaad7 (~0.70 lum!), which turned WastelandNV LOD hills bright beige at midnight!
			var amb_lum := maxf(sky_amb.get_luminance(), 0.001)
			var night_amb := sky_amb * (clampf(amb_lum, 0.09, 0.16) / amb_lum)
			night_amb = night_amb.lerp(Color(0.11, 0.13, 0.19), 0.35)
			var eff_amb := night_amb.lerp(sky_amb, _ext_daylight)
			env.ambient_light_color = eff_amb
			env.ambient_light_energy = lerpf(0.78, sky_ambient_scale, _ext_daylight)
			_sky_mat.set_shader_parameter("sky_energy_multiplier", lerpf(0.55, 1.25, _ext_daylight))
			# Soft overhead sky-dome light casts downward ambient shadows when mountains block the low sun,
			# scaled down at night so Mojave midnight stays dark!
			if _sky_light:
				_sky_light.visible = true
				_sky_light.light_color = eff_amb
				_sky_light.light_energy = lerpf(0.06, 0.58, _ext_daylight)
			var sa_lin := eff_amb.srgb_to_linear()
			RenderingServer.global_shader_parameter_set("fnv_ext_ambient", Vector3(sa_lin.r, sa_lin.g, sa_lin.b) * lerpf(0.04, 0.16, _ext_daylight))
			# Smoke/dust ambient: bright sunlit grey-white by day, dark charcoal-blue (~0.065) at midnight!
			var night_smoke := Vector3(maxf(sa_lin.r, 0.045), maxf(sa_lin.g, 0.05), maxf(sa_lin.b, 0.065)) * 1.1
			RenderingServer.global_shader_parameter_set("fnv_smoke_light", night_smoke.lerp(Vector3.ONE, _ext_daylight))
		else:
			if _sky_light: _sky_light.visible = false
			RenderingServer.global_shader_parameter_set("fnv_ext_ambient", Vector3.ZERO)
			RenderingServer.global_shader_parameter_set("fnv_smoke_light", Vector3.ONE * lerpf(0.07, 1.0, _ext_daylight))
	var use_fog := (has_fog or has_cell) and fog_end > fog_start and fog_end > 0.0
	env.fog_enabled = use_fog
	if use_fog:
		env.fog_mode = Environment.FOG_MODE_DEPTH
		env.fog_light_color = fog_col
		env.fog_depth_begin = maxf(fog_start, 0.0) * S
		env.fog_depth_end = fog_end * S
		env.fog_density = 1.0
		env.fog_sky_affect = 0.0 if not _interior else 1.0
	_update_volumetrics(env, fog_col, fog_end * S if use_fog else 0.0)


func _on_defs(p: PackedByteArray, o: int) -> void:
	var n := p.decode_u32(o); o += 4
	for i in n:
		var id := p.decode_u32(o); var base := p.decode_u32(o + 4); var ftype := p[o + 8]
		var plen := p.decode_u16(o + 9)
		var path := p.slice(o + 11, o + 11 + plen).get_string_from_ascii()
		o += 11 + plen
		var e: Dictionary = _refs.get(id, {})
		if e.has("node") and e.node: e.node.queue_free()
		_refs[id] = {"id": id, "base": base, "type": ftype, "path": path, "node": null}
		_load_queue.append(id)


func _on_xforms(p: PackedByteArray, o: int) -> void:
	var n := p.decode_u32(o); o += 4
	for i in n:
		var id := p.decode_u32(o)
		var e: Dictionary = _refs.get(id, {})
		if not e.is_empty():
			var node: Node3D = e.node
			if node:
				_apply_xf(node, p, o + 4)
			else:
				e.xf = p.slice(o + 4, o + 60)
		o += 60


func _apply_xf(node: Node3D, p: PackedByteArray, o: int) -> void:
	var m := _floats(p, o, 9)
	node.transform = FNVSpace.ni_to_godot(m, _vec(p, o + 36), p.decode_float(o + 48))
	node.visible = (p.decode_u32(o + 52) & 1) == 0


func _on_removed(p: PackedByteArray, o: int) -> void:
	var n := p.decode_u32(o); o += 4
	for i in n:
		var id := p.decode_u32(o); o += 4
		if _refs.has(id):
			var node: Node3D = _refs[id].node
			if node: node.queue_free()
			_refs.erase(id)
		if _actors.has(id):
			_actors[id].queue_free(); _actors.erase(id)


const LIGHT_REC := 4 + 4 + 12 * 3 + 12  # key, type/on/pad, pos/dir/color, radius/dimmer/outer


func _on_lights(p: PackedByteArray, o: int) -> void:
	var n := p.decode_u32(o); o += 4
	var seen := {}
	var cam_pos := camera.global_position
	var ordered := []
	for i in n:
		var key := p.decode_u32(o)
		var type := p[o + 4]
		var on := p[o + 5] == 1
		var pos := FNVSpace.point(_vec(p, o + 8))
		var dir := FNVSpace.dir(_vec(p, o + 20))
		var col := _col(p, o + 32)
		var radius := p.decode_float(o + 44) * S
		var dimmer := p.decode_float(o + 48)
		var outer := p.decode_float(o + 52)
		o += LIGHT_REC
		seen[key] = true
		var l: Light3D = _lights.get(key)
		var want_spot := type == 4
		if l and (l is SpotLight3D) != want_spot:
			l.queue_free(); l = null
		if l == null:
			l = SpotLight3D.new() if want_spot else OmniLight3D.new()
			l.name = "L%08X" % key
			l.light_volumetric_fog_energy = 0.15   # a soft halo in the haze, not a solid glowing sphere
			_lights_root.add_child(l)
			_lights[key] = l
		l.visible = on and radius > 0.0
		l.layers = 1 | FP_LAYER
		l.position = pos
		l.light_color = col
		l.light_energy = maxf(dimmer, 0.0) * light_energy_scale
		if l is OmniLight3D:
			(l as OmniLight3D).omni_range = maxf(radius, 0.1)
			(l as OmniLight3D).omni_attenuation = light_attenuation
		else:
			var sl := l as SpotLight3D
			sl.spot_range = maxf(radius, 0.1)
			sl.spot_attenuation = light_attenuation
			sl.spot_angle = clampf(rad_to_deg(outer) if outer < 3.2 else outer, 1.0, 89.0)
			if dir.length() > 0.001:
				sl.look_at(pos + dir.normalized(), Vector3.UP if absf(dir.normalized().y) < 0.99 else Vector3.FORWARD)
		if l.visible:   # only lights that are on compete for shadows, ranked by influence here
			var dd := maxf(pos.distance_to(cam_pos), 0.5)
			ordered.append([-(l.light_energy * radius) / (dd * dd), l])
		else:
			l.shadow_enabled = false
	for k in _lights.keys():
		if not seen.has(k):
			_lights[k].queue_free(); _lights.erase(k)
	ordered.sort_custom(func(a, b): return a[0] < b[0])
	for i in ordered.size():
		var sl3: Light3D = ordered[i][1]
		sl3.shadow_enabled = i < shadowed_lights
		# the most influential lights get cube shadows: the dual-paraboloid default leaves a seam
		# (thin lit lines across ceilings) and holes in shadows near its split. Cube maps cost
		# 3x the shadow renders, so only for the few lights that dominate the view.
		if sl3 is OmniLight3D:
			var want_mode := OmniLight3D.SHADOW_CUBE if i < cube_shadow_lights else OmniLight3D.SHADOW_DUAL_PARABOLOID
			if (sl3 as OmniLight3D).omni_shadow_mode != want_mode: (sl3 as OmniLight3D).omni_shadow_mode = want_mode


## Terrain cells are built on a dedicated thread (own archives + loader), then just added here.
var _land_thread := Thread.new()
var _land_mutex := Mutex.new()
var _land_sem := Semaphore.new()
var _land_jobs: Array = []      # [payload, offset]
var _land_done: Array = []      # [land_id, Node3D]
var _land_builder: LandBuilder


func _land_worker() -> void:
	var vfs2 := FNVFileSystem.new(data_dir)
	_land_builder = LandBuilder.new(NifLoader.new(vfs2), land.esm)
	while true:
		_land_sem.wait()
		_land_mutex.lock()
		var job = _land_jobs.pop_front() if not _land_jobs.is_empty() else null
		_land_mutex.unlock()
		if job == null: continue
		var r := _land_builder.build(job[0], job[1])
		_land_mutex.lock(); _land_done.append([r[2], r[0]]); _land_mutex.unlock()


func _collect_lands() -> void:
	_land_mutex.lock()
	var done := _land_done.duplicate(); _land_done.clear()
	_land_mutex.unlock()
	for d in done:
		var id: int = d[0]
		if _lands.has(id) and _lands[id] != null: _lands[id].queue_free()
		if not _lands.has(id):   # removed while building
			d[1].queue_free(); continue
		_lands[id] = d[1]
		_land_root.add_child(d[1])
		_add_cell_water(d[1])
		if OS.get_environment("FNV_DEBUG") != "":
			var mms: Array = d[1].find_children("*", "MultiMeshInstance3D", true, false)
			print("[land] %08X grass multimeshes %d instances %d" % [id, mms.size(), mms.reduce(func(a, m): return a + m.multimesh.instance_count, 0)])


## Rain / snow / lightning of the game's current weather (WTHR record flags) - exteriors only.
func _update_weather_fx() -> void:
	if weather_fx == null:
		weather_fx = WeatherFX.new()
		weather_fx.camera = camera
		weather_fx.sun = get_node_or_null("../Sun") if get_node_or_null("../Sun") else get_tree().root.find_child("Sun", true, false)
		weather_fx.env = world_env.environment if world_env else null
		add_child(weather_fx)
	var info: Dictionary = {} if _interior else land.esm.weather_info(_weather_id)
	weather_fx.set_weather(info)
	# wind for grass/trees (lit shader global): weather wind speed, a slowly turning direction
	var ws := clampf(float(info.get("wind", 0.25)), 0.08, 1.0)
	RenderingServer.global_shader_parameter_set("fnv_wind", Vector4(0.8, 0.6, ws, 0.0))
	if OS.get_environment("FNV_DEBUG") != "": print("[weather] %08X %s" % [_weather_id, info])


## Underwater (like High-Res Water Fog): camera below a water surface -> dense tinted fog.
var _underwater := false
var _water_nodes: Array = []   # exterior water surfaces (pruned when their cell unloads)
var _fog_saved := {}


func _update_underwater() -> void:
	if world_env == null or world_env.environment == null: return
	var cp := camera.global_position
	var under := false
	var planes: Array = []
	if _interior_water and _interior_water.visible: planes.append(_interior_water)
	_water_nodes = _water_nodes.filter(func(w): return is_instance_valid(w))
	planes.append_array(_water_nodes)
	for w: MeshInstance3D in planes:
		var half: Vector2 = (w.mesh as PlaneMesh).size * 0.5
		var wp := w.global_position
		if absf(cp.x - wp.x) <= half.x and absf(cp.z - wp.z) <= half.y and cp.y < wp.y - 0.02:
			under = true; break
	if under == _underwater: return
	_underwater = under
	var env := world_env.environment
	if under:
		_fog_saved = {"on": env.fog_enabled, "col": env.fog_light_color, "dens": env.fog_density, "sky": env.fog_sky_affect}
		env.fog_enabled = true
		env.fog_light_color = Color(0.05, 0.16, 0.15)
		env.fog_density = 0.09
		env.fog_sky_affect = 1.0
	elif not _fog_saved.is_empty():
		env.fog_enabled = _fog_saved.on; env.fog_light_color = _fog_saved.col
		env.fog_density = _fog_saved.dens; env.fog_sky_affect = _fog_saved.sky


## Exterior water: one surface per loaded cell that has water (plugins: CELL DATA/XCLW/XCWT,
## worldspace default from WRLD DNAM). Child of the land node, so it goes away with the cell.
const WATER_SHADER := preload("res://shaders/fnv_water.gdshader")
var _water_mats := {}


func _water_material(watr: int) -> Material:
	if _water_mats.has(watr): return _water_mats[watr]
	var m := ShaderMaterial.new()
	m.shader = WATER_SHADER
	m.render_priority = -12   # draw water before shoreline decals (-10) and volumetric smoke/mist (+4)
	var nt := land.esm.water_noise_texture(watr)
	var t := nif.get_texture(nt) if nt != "" else null
	if t == null: t = nif.get_texture("textures/water/waterwaves.dds")
	if t == null: t = nif.get_texture("textures/water/wasteland_water_01_n.dds")
	if t:
		m.set_shader_parameter("noise_tex", t)
		m.set_shader_parameter("has_noise", true)
	_water_mats[watr] = m
	return m


## Interior water (flooded vaults, sewers): one surface at the cell's water height that follows
## the camera (interiors have no cell grid).
var _interior_water: MeshInstance3D


func _update_interior_water(h: float) -> void:
	var want := _interior and not is_nan(h) and absf(h) < 1e6
	if not want:
		if _interior_water: _interior_water.visible = false
		return
	if _interior_water == null:
		_interior_water = MeshInstance3D.new()
		var pm := PlaneMesh.new(); pm.size = Vector2(400, 400)
		_interior_water.mesh = pm
		_interior_water.material_override = _water_material(0)
		_interior_water.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(_interior_water)
	_interior_water.visible = true
	var y := FNVSpace.point(Vector3(0, 0, h)).y
	var cp := camera.global_position
	_interior_water.global_position = Vector3(snappedf(cp.x, 10.0), y, snappedf(cp.z, 10.0))


func _add_cell_water(land_node: Node3D) -> void:
	if not land_node.has_meta("cell") or _interior: return
	var c: Vector2i = land_node.get_meta("cell")
	var w := land.esm.cell_water(_ws_id, c.x, c.y)
	if w.is_empty(): return
	if float(land_node.get_meta("min_h", -1e9)) > float(w.height) + 1.0: return   # terrain entirely above it
	var cell_units := 4096.0
	var center := FNVSpace.point(Vector3((c.x + 0.5) * cell_units, (c.y + 0.5) * cell_units, w.height))
	var pm := PlaneMesh.new()
	pm.size = Vector2.ONE * cell_units * FNVSpace.UNITS_TO_METERS
	pm.subdivide_width = 0; pm.subdivide_depth = 0
	var mi := MeshInstance3D.new()
	mi.name = "Water"
	mi.mesh = pm
	mi.material_override = _water_material(int(w.type))
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.top_level = true
	land_node.add_child(mi)
	mi.global_position = center
	_water_nodes.append(mi)


## Animated objects: the game runs their NIF animations (visibility, material alpha/emissive,
## texture flips); we get the result per geometry and apply it (marquee bulbs, signs, screens...).
func _on_geom_state(p: PackedByteArray, o: int) -> void:
	var n := p.decode_u32(o); o += 4
	for i in n:
		var id := p.decode_u32(o); o += 4
		var cnt := p.decode_u16(o); o += 2
		var states := {}
		for k in cnt:
			var l := p.decode_u16(o); var nm := p.slice(o + 2, o + 2 + l).get_string_from_ascii(); o += 2 + l
			var culled := p[o] == 1
			var f := p.slice(o + 1, o + 1 + 20).to_float32_array(); o += 21
			var sf1 := p.decode_u32(o); o += 4   # live shader flags (plugin v-geomstate2)
			var l2 := p.decode_u16(o); var tex := p.slice(o + 2, o + 2 + l2).get_string_from_ascii(); o += 2 + l2
			states[nm.validate_node_name()] = [culled, f[0], Color(f[1], f[2], f[3]), f[4], tex, sf1]
		# actors (caps, PipBoyOn/Off, hat hair) and skinned statics (cloth driver mesh): kept so an
		# actor built later still gets it (the plugin only resends on change)
		_actor_geom_state[id] = states
		if _actors.has(id) and is_instance_valid(_actors[id]):
			_apply_geom_state(_actors[id], states)
		if not _refs.has(id): continue
		_refs[id].geom_state = states
		if _refs[id].node: _apply_geom_state(_refs[id].node, states)


func _apply_geom_state(root: Node, states: Dictionary) -> void:
	for mi: MeshInstance3D in root.find_children("*", "MeshInstance3D", true, false):
		var st = states.get(String(mi.name))
		# Skip static bind-pose copies of skinned statics on refs_root (NV_Nevadaflag.NIF keeps mi.skin != null
		# from NifLoader, so check parent Skeleton3D; only Actor_<id>'s Skeleton3D child should be shown!).
		if st == null or mi.mesh == null or mi.has_meta("fnv_helper") or (mi.has_meta("fnv_skinned") and not (mi.get_parent() is Skeleton3D)): continue
		if mi.get_meta("fnv_pending_tex", false) and not mi.visible: continue   # waits for its live texture (REF_TEX)
		var alpha: float = st[1]
		mi.visible = not st[0] and alpha > 0.02
		if not mi.visible: continue
		var base: Material = mi.get_meta("fnv_state_base") if mi.has_meta("fnv_state_base") else mi.get_active_material(0)
		if base == null: continue
		if not mi.has_meta("fnv_state_base"):
			mi.set_meta("fnv_state_base", base)
			mi.set_meta("fnv_state_emis0", st[2])   # emissive as first seen = the model's own
		var tex: String = st[4]
		var ec: Color = st[2]
		# the game sets SF1 0x200000 at runtime on surfaces that emit their animated colour (the
		# saloon neon: not in its model file); only those follow the live emissive every frame -
		# the frame bulbs (no flag) stay dark like in the game
		var self_emit: bool = st.size() > 5 and (int(st[5]) & 0x200000) != 0
		var changed: bool = alpha < 0.999 or tex != "" or not ec.is_equal_approx(mi.get_meta("fnv_state_emis0")) or (self_emit and (ec.r + ec.g + ec.b) > 0.001)
		if not changed:
			mi.set_surface_override_material(0, null)
			continue
		var m: Material = mi.get_surface_override_material(0)
		if m == null:
			m = base.duplicate()
			mi.set_surface_override_material(0, m)
		var t: Texture2D = nif.get_texture(tex) if tex != "" else null
		if m is ShaderMaterial:
			var sm := m as ShaderMaterial
			if sm.get_shader_parameter("tint") != null:   # effect (NoLighting) material
				var tint: Color = sm.get_shader_parameter("tint"); tint.a = alpha
				sm.set_shader_parameter("tint", tint)
				# animated emissive (NiMaterialColorController: pulsing glows, fading beams)
				var ec3 := Vector3(ec.r, ec.g, ec.b)
				var add: bool = sm.shader == NifLoader.EFFECT_ADD or sm.shader == NifLoader.EFFECT_ADD_1S
				var e0: Color = mi.get_meta("fnv_state_emis0")
				var faded_out := add and ec3.length() < 0.01 and (e0.r + e0.g + e0.b) > 0.01   # additive glow animated to black = off, not "unset"
				sm.set_shader_parameter("material_color", Color.BLACK if faded_out else NifLoader.effect_material_color(ec3, float(st[3]), add))
				if add: sm.set_shader_parameter("emit_mult", maxf(1.0, float(st[3])))
				if t: sm.set_shader_parameter("tex_diffuse", t)
			else:                                          # lit material
				sm.set_shader_parameter("alpha_mult", alpha)
				sm.set_shader_parameter("emissive_color", st[2])
				sm.set_shader_parameter("emissive_mult", st[3])
				sm.set_shader_parameter("emissive_from_state", true)
				sm.set_shader_parameter("window_light", self_emit or sm.get_shader_parameter("window_light") == true)   # live flag: emits its animated colour
				if t: sm.set_shader_parameter("tex_diffuse", t)
		elif m is StandardMaterial3D:
			var bm := m as StandardMaterial3D
			bm.albedo_color.a = alpha
			if bm.emission_enabled: bm.emission = (st[2] as Color) * float(st[3])
			if t: bm.albedo_texture = t
	EmissiveLights.sync_geom_state(root)


## Per-reference emittance (XEMI): neon signs etc. glow with their source light's color, not the sky.
func _on_emit(p: PackedByteArray, o: int) -> void:
	var n := p.decode_u32(o); o += 4
	for i in n:
		var id := p.decode_u32(o)
		var col := Color(p.decode_float(o + 4), p.decode_float(o + 8), p.decode_float(o + 12))
		o += 16
		if not _refs.has(id): continue
		_refs[id].emit = col
		if _refs[id].node: _apply_emit(_refs[id].node, col)


func _apply_emit(n: Node, col: Color) -> void:
	for mi: MeshInstance3D in n.find_children("*", "MeshInstance3D", true, false):
		if mi.mesh == null: continue
		for si in mi.mesh.get_surface_count():
			var m := mi.get_active_material(si)
			if m is ShaderMaterial and m.get_shader_parameter("use_emittance"):
				var d := m.duplicate() as ShaderMaterial   # own copy: the sky updater doesn't touch it
				d.set_shader_parameter("emittance", Vector3(col.r, col.g, col.b))
				mi.set_surface_override_material(si, d)
			elif m is StandardMaterial3D and m.has_meta("emittance_base"):
				var eb: Array = m.get_meta("emittance_base")
				var d2 := m.duplicate() as StandardMaterial3D
				d2.albedo_color = (eb[0] as Color) * col
				d2.emission = (eb[1] as Color) * col
				mi.set_surface_override_material(si, d2)
	EmissiveLights.sync_emit_color(n, col)


var _shader_editor: ShaderEditorWindow
## What the game renders right now: [class, shader type, count, example mesh] (plugin CH_SHADERS)
var scene_shaders: Array = []


func _on_shaders(p: PackedByteArray, o: int) -> void:
	var n := p.decode_u32(o); o += 4
	var out := []
	for i in n:
		var l := p.decode_u16(o); var key := p.slice(o + 2, o + 2 + l).get_string_from_ascii(); o += 2 + l
		var cnt := p.decode_u32(o); o += 4
		var l2 := p.decode_u16(o); var ex := p.slice(o + 2, o + 2 + l2).get_string_from_ascii(); o += 2 + l2
		var kp := key.split(":")
		out.append([kp[0], int(kp[1]) if kp.size() > 1 else 0, cnt, ex])
	out.sort_custom(func(a, b): return a[2] > b[2])
	scene_shaders = out
	_merge_catalog(out)
	if _shader_editor and _shader_editor.visible: _shader_editor.refresh_scene(scene_shaders)


func _test_shader_editor() -> void:
	await get_tree().create_timer(6.0).timeout
	_open_shader_editor()
	var ed := _shader_editor
	await get_tree().create_timer(1.0).timeout
	scene_shaders = [["BSShaderPPLightingProperty", 1, 3215, "Barrel01"], ["BSShaderNoLightingProperty", 33, 140, "FXGlow"], ["BoltShaderProperty", 30, 2, "LaserBolt"]]
	ed.refresh_scene(scene_shaders)
	ed._tabs.current_tab = 1
	ed._scene_list.select(2); ed._on_scene_pick(2)
	await get_tree().create_timer(1.0).timeout
	ed.get_texture().get_image().save_png(OS.get_environment("FNV_TEST_SHADER_EDITOR").replace(".png", "_scene.png"))
	print("[test] scene tab -> ", ed._status.text)
	var shot := OS.get_environment("FNV_TEST_SHADER_EDITOR")
	ed._tabs.current_tab = 2
	await get_tree().process_frame
	print("[test] textures in scene: ", ed._tex_keys.size(), "  e.g. ", ed._tex_keys.slice(0, 2))
	if ed._tex_keys.size() > 0:
		var ti := 0
		for j in ed._tex_keys.size():
			if "barrel" in ed._tex_keys[j] and not ed._tex_keys[j].ends_with("_n.dds"): ti = j
		ed._tex_list.select(ti)
		var img := Image.create(64, 64, false, Image.FORMAT_RGBA8); img.fill(Color(0.1, 0.9, 0.2))
		var tmp := OS.get_user_data_dir() + "/test_replace.png"
		img.save_png(tmp)
		ed._dialog_target = "texture"
		ed._on_file_chosen(tmp)
		await get_tree().create_timer(1.0).timeout
		print("[test] texture replace -> ", ed._status.text, "  file exists: ", LiveOverrides.texture_file(ed._tex_keys[ti]) != "")
		ed.get_texture().get_image().save_png(shot.replace(".png", "_tex.png"))
		ed._tex_list.select(ti); ed._tex_revert()
		print("[test] texture revert -> ", ed._status.text, "  file exists: ", LiveOverrides.texture_file(ed._tex_keys[ti]) != "")
	ed._tabs.current_tab = 3
	await get_tree().create_timer(1.5).timeout
	print("[test] materials in scene: ", ed._mat_keys.size())
	if ed._mat_keys.size() > 0:
		ed._mat_list.select(0); ed._on_mat_pick(0)
		await get_tree().process_frame
		print("[test] material props: ", ed._props.get_child_count())
		ed.get_texture().get_image().save_png(shot.replace(".png", "_mat.png"))
	ed._tabs.current_tab = 4
	await get_tree().process_frame
	print("[test] objects: ", ed._obj_paths.size(), "  e.g. ", ed._obj_paths.slice(0, 2))
	ed._tabs.current_tab = 0
	var i := ed._files.find("fnv_terrain.gdshader")
	ed._list.select(i); ed._on_pick(i)
	var orig := ed._code.text
	ed._code.text = orig + "
this is not valid"
	await ed._apply()
	print("[test] broken -> ", ed._status.text)
	ed._code.text = orig.replace("ALBEDO = ", "ALBEDO = vec3(1.0, 0.2, 0.2) * ")
	await ed._apply()
	print("[test] valid -> ", ed._status.text)
	await get_tree().create_timer(1.0).timeout
	ed.get_texture().get_image().save_png(OS.get_environment("FNV_TEST_SHADER_EDITOR"))
	print("[test] editor image saved")
	ed._revert()


## Rebuilds models (all, or only those with `path`) - used by F8 replace/revert.
func reload_models(path := "") -> void:
	var want := FNVFileSystem.normalize(path) if path != "" else ""
	for id in _refs:
		var e: Dictionary = _refs[id]
		if want != "" and FNVFileSystem.normalize(String(e.path)) != want: continue
		if e.node:
			e.node.queue_free(); e.node = null
		_load_queue.append(id)
	model_cache.forget_loaded(path)


## Persistent catalog of every game shader class seen (res://overrides/shader_catalog.json).
const SHADER_CATALOG := "res://overrides/shader_catalog.json"
var shader_catalog := {}
var _catalog_dirty_at := 0


func _merge_catalog(rows: Array) -> void:
	if shader_catalog.is_empty() and FileAccess.file_exists(SHADER_CATALOG):
		var j = JSON.parse_string(FileAccess.get_file_as_string(SHADER_CATALOG))
		if j is Dictionary: shader_catalog = j
	var changed := false
	for r in rows:
		var k := "%s:%d" % [r[0], r[1]]
		if not shader_catalog.has(k):
			shader_catalog[k] = {"class": r[0], "type": r[1], "count": r[2], "example": r[3]}
			changed = true
		elif int(shader_catalog[k].count) < int(r[2]):
			shader_catalog[k].count = r[2]
	if changed or Time.get_ticks_msec() - _catalog_dirty_at > 60000:
		_catalog_dirty_at = Time.get_ticks_msec()
		DirAccess.make_dir_recursive_absolute("res://overrides")
		var f := FileAccess.open(SHADER_CATALOG, FileAccess.WRITE)
		if f: f.store_string(JSON.stringify(shader_catalog, "\t")); f.close()


## F8: live shader replacement window (a real OS window next to the game).
func _open_shader_editor() -> void:
	if _shader_editor == null:
		get_viewport().gui_embed_subwindows = false
		_shader_editor = ShaderEditorWindow.new()
		_shader_editor.bridge = self
		add_child(_shader_editor)
	_shader_editor.popup_centered()
	_shader_editor.refresh_scene(scene_shaders)
	_shader_editor.grab_focus()


func _on_land(p: PackedByteArray, o: int) -> void:
	if not _land_thread.is_started(): _land_thread.start(_land_worker)
	var n := p.decode_u32(o); o += 4
	for i in n:
		var id := p.decode_u32(o)
		_lands[id] = _lands.get(id, null)   # reserve: building
		_land_mutex.lock(); _land_jobs.append([p, o]); _land_mutex.unlock()
		_land_sem.post()
		o = _skip_land_entry(p, o)


static func _skip_land_entry(p: PackedByteArray, o: int) -> int:
	o += 12 + 1 + 52 + 8
	for q in 4: o += 2 + p.decode_u16(o)
	for q in 4:
		var ng := p[o]; o += 1
		for k in ng: o += 2 + p.decode_u16(o) + 11
	return o + 4 * 289 * (12 + 12 + 16)


func _on_land_removed(p: PackedByteArray, o: int) -> void:
	var n := p.decode_u32(o); o += 4
	for i in n:
		var id := p.decode_u32(o); o += 4
		if _lands.has(id):
			if _lands[id] != null: _lands[id].queue_free()
			_lands.erase(id)


func _on_actor_def(p: PackedByteArray, o: int) -> void:
	var n := p.decode_u32(o); o += 4
	for i in n:
		var aid := p.decode_u32(o)
		var base_id: int = _refs[aid].base if _refs.has(aid) else 0
		var start := o
		var r := actor_builder.build(p, o, base_id)
		var id: int = r[0]
		o = r[2]
		actor_raw[id] = [base_id, p.slice(start, o), actor_raw.get(id, [0, null, null])[2]]   # F6: replayable
		if _actors.has(id): _actors[id].queue_free()
		_actors[id] = r[1]
		_actors_root.add_child(r[1])
		if id == FP_ID: _setup_first_person(r[1])
		if _actor_geom_state.has(id): _apply_geom_state(r[1], _actor_geom_state[id])
		if OS.get_environment("FNV_DEBUG") != "":
			var sk: Skeleton3D = r[1].get_node("Skeleton3D")
			print("[actor] %08X base %08X bones %d skinned meshes %d rigid %d parts %s" % [id, base_id, sk.get_bone_count(),
				sk.get_child_count(), r[1].get_node("Rigid").get_child_count(), r[1].get_meta("parts").map(func(x): return x[1])])
		# the body replaces the placeholder (actors only; skinned statics keep their rigid parts)
		if _refs.has(id) and _refs[id].node and _refs[id].type in [FORM_NPC, FORM_CREATURE]:
			_refs[id].node.visible = false


## Live texture swaps (alternate texture sets etc.): [mesh name, diffuse, normal] per ref.
func _on_ref_tex(p: PackedByteArray, o: int) -> void:
	var n := p.decode_u32(o); o += 4
	for i in n:
		var id := p.decode_u32(o); o += 4
		var cnt := p.decode_u16(o); o += 2
		var items := []
		for k in cnt:
			var g := ActorBuilder._str16(p, o); o = g[1]
			var d := ActorBuilder._str16(p, o); o = d[1]
			var nn := ActorBuilder._str16(p, o); o = nn[1]
			var gl := ActorBuilder._str16(p, o); o = gl[1]
			items.append([String(g[0]).validate_node_name().to_lower(), d[0], nn[0], gl[0]])
		if not _refs.has(id): continue
		_refs[id].tex_swaps = items
		if _refs[id].node: _apply_tex_swaps(_refs[id])


var _swap_mat_cache := {}


func _apply_tex_swaps(e: Dictionary) -> void:
	var by_name := {}
	for it in e.tex_swaps: by_name[it[0]] = it
	for mi: MeshInstance3D in (e.node as Node3D).find_children("*", "MeshInstance3D", true, false):
		var it = by_name.get(String(mi.name).to_lower())
		if it == null: continue
		var live_d := NifLoader._tex_path(it[1])
		var nif_d := NifLoader._tex_path(String(mi.get_meta("fnv_diffuse", ""))) if String(mi.get_meta("fnv_diffuse", "")) != "" else ""
		var pending: bool = mi.get_meta("fnv_pending_tex", false)
		if live_d == nif_d and not pending: continue  # the game renders what the NIF says
		var base := mi.mesh.surface_get_material(0)
		if not (base is StandardMaterial3D or base is ShaderMaterial): continue
		var key: String = str(base.get_instance_id()) + "|" + str(it[1]) + "|" + str(it[2]) + "|" + str(it[3])
		var m: Material = _swap_mat_cache.get(key)
		if m == null:
			m = base.duplicate()
			var dt := nif.get_texture(it[1])
			var nt := nif.get_texture(it[2]) if it[2] != "" else null
			var gt := nif.get_texture(it[3]) if it[3] != "" else null
			if m is ShaderMaterial:
				if dt: m.set_shader_parameter("tex_diffuse", dt)
				if nt: m.set_shader_parameter("tex_normal", nt); m.set_shader_parameter("has_normal", true)
				if gt: m.set_shader_parameter("tex_glow", gt); m.set_shader_parameter("has_glow", true)
			else:
				if dt: m.albedo_texture = dt
				if nt: m.normal_enabled = true; m.normal_texture = nt
				if gt: m.emission_enabled = true; m.emission_texture = gt; m.emission = Color.WHITE
			_swap_mat_cache[key] = m
		mi.set_surface_override_material(0, m)
		if pending: mi.visible = true


## Animated child nodes (doors, fans): world transforms by node name.
func _on_node_xforms(p: PackedByteArray, o: int) -> void:
	var n := p.decode_u32(o); o += 4
	for i in n:
		var id := p.decode_u32(o); o += 4
		var cnt := p.decode_u16(o); o += 2
		var items := []
		for k in cnt:
			var r := ActorBuilder._str16(p, o); o = r[1]
			items.append([String(r[0]).validate_node_name(), p.slice(o, o + 52)])
			o += 52
		if not _refs.has(id): continue
		var e: Dictionary = _refs[id]
		e.node_xf = items
		if e.node: _apply_node_xforms(e)


func _apply_node_xforms(e: Dictionary) -> void:
	var root: Node3D = e.node
	if not e.has("name_map"):
		var m := {}
		for c in root.find_children("*", "Node3D", true, false):
			if not m.has(String(c.name)): m[String(c.name)] = c
		e.name_map = m
	for it in e.node_xf:
		var nd: Node3D = e.name_map.get(it[0])
		if nd == null: continue
		var f: PackedFloat32Array = (it[1] as PackedByteArray).to_float32_array()
		nd.global_transform = FNVSpace.ni_to_godot(f.slice(0, 9), Vector3(f[9], f[10], f[11]), f[12])


## First person: the game hides the 3rd-person body but the FaceGen head is still streamed;
## hide the whole player while the camera sits inside the head.
## First person: arms/weapon go on their own layer, drawn by a second camera with the viewmodel FOV
## in a transparent viewport over the world (like the game's separate 1st-person pass: never clips
## into walls).
var _fp_vp: SubViewport
var _fp_cam: Camera3D
var _fp_tan_half := 0.0
var _fp_layer: CanvasLayer


func _setup_first_person(n: Node3D) -> void:
	for g: GeometryInstance3D in n.find_children("*", "GeometryInstance3D", true, false):
		g.layers = FP_LAYER
		g.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# Immediately hide PipboyLightEffect / ScreenLit / closed-Pip-Boy button glows on every 1st-person
	# actor (re)build, even before the player ever opens the Pip-Boy menu!
	_pip_screen = null
	_find_pip_screen()
	_update_pip_lamps()
	# diagnostics (godot.log): where did the 1st-person geometry land relative to the camera?
	get_tree().create_timer(0.5).timeout.connect(func():
		if not is_instance_valid(n): return
		var meshes := n.find_children("*", "MeshInstance3D", true, false)
		var box := AABB(); var first := true
		for mi: MeshInstance3D in meshes:
			var bb := mi.global_transform * mi.get_aabb()
			box = bb if first else box.merge(bb); first = false
		print("[fp] meshes %d  bounds center %s size %s  camera %s  distance %.2f m" % [meshes.size(), box.get_center(), box.size, camera.global_position, box.get_center().distance_to(camera.global_position)]))
	if _fp_vp: return
	camera.cull_mask &= ~FP_LAYER
	_fp_layer = CanvasLayer.new(); _fp_layer.layer = 5   # above the world, below the UI (layer 10)
	add_child(_fp_layer)
	var box := SubViewportContainer.new()
	box.stretch = true
	box.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_fp_layer.add_child(box)
	_fp_vp = SubViewport.new()
	_fp_vp.transparent_bg = true
	_fp_vp.world_3d = get_viewport().world_3d
	_fp_vp.msaa_3d = get_viewport().msaa_3d
	_fp_vp.use_taa = false
	box.add_child(_fp_vp)
	_fp_cam = Camera3D.new()
	_fp_cam.cull_mask = FP_LAYER
	_fp_cam.near = 0.01
	if world_env and world_env.environment:
		var e: Environment = world_env.environment.duplicate()
		e.background_mode = Environment.BG_CLEAR_COLOR
		e.fog_enabled = false; e.volumetric_fog_enabled = false
		e.sdfgi_enabled = false; e.ssr_enabled = false; e.ssil_enabled = false
		_fp_cam.environment = e
	_fp_vp.add_child(_fp_cam)
	if graphics_options: graphics_options._apply_resolution_only()


## Iron sights: aiming, the game views the weapon from its '##SightingNode' (the eye point behind
## the sights), which the bones we receive don't include - the sights sat 3.4 units under the
## screen centre while the shot went to the centre. The node is centred sideways only while
## aiming (0.0 units vs 9.3 at the hip): blend the first-person camera onto it by that.
var _sight_node: Node3D
var _sight_searched := 0


func _apply_iron_sights() -> void:
	if _sight_node == null or not is_instance_valid(_sight_node) or not _sight_node.is_inside_tree():
		_sight_node = null
		var fp: Node = _actors.get(FP_ID)
		if fp == null or not is_instance_valid(fp): return
		# search once per first-person model (weapon swaps rebuild it), not every frame
		var sig := fp.get_instance_id() * 31 + Engine.get_process_frames() / 60   # at most once a second
		if sig == _sight_searched: return
		_sight_searched = sig
		for n in fp.find_children("*", "Node3D", true, false):
			if String(n.name).to_lower().begins_with("##sightingnode"): _sight_node = n; break
		if _sight_node == null: return
	var to_node := _sight_node.global_position - camera.global_position
	var side := absf(to_node.dot(camera.global_basis.x)) / FNVSpace.UNITS_TO_METERS   # game units
	var aim := 1.0 - smoothstep(1.0, 4.0, side)
	if to_node.length() > 40.0 * FNVSpace.UNITS_TO_METERS: aim = 0.0   # not a plausible eye point
	_fp_cam.global_position = camera.global_position + to_node * aim


func _update_first_person() -> void:
	if _fp_vp == null: return
	# Hide 1st-person arm/Pip-Boy whenever a full-screen pause/system menu (StartMenu via Esc or Shift+Tab) is open
	var on := _actors.has(FP_ID) and is_instance_valid(_actors[FP_ID]) and (tile_ui.ui_flags & 16) == 0
	_fp_layer.visible = on
	if not on: return
	_fp_cam.global_transform = camera.global_transform
	# the game's own first-person near plane (the frustum read at main-loop time is that pass):
	# it clips the outfit's shoulders/torso around the camera; 1 cm showed their insides as
	# large blue sheets beside the Pip-Boy
	_fp_cam.near = clampf(camera.near, 0.01, 0.2)
	_apply_iron_sights()
	# same lighting as the world (cell ambient, grading change at runtime): copy every frame
	var we := world_env.environment if world_env else null
	var fe := _fp_cam.environment
	if we and fe:
		fe.ambient_light_source = we.ambient_light_source
		# the world's indirect light comes from GI (baked interiors replace the cell ambient); the
		# first-person view mostly sees the raw cell ambient, which can be strongly tinted (Ultra-
		# Luxe: purple) - keep its brightness, drop most of its tint so the hands match the room
		var amb := we.ambient_light_color
		var lum := amb.get_luminance()
		fe.ambient_light_color = Color(lum, lum, lum).lerp(amb, 0.06 if _interior else 0.28)
		# _fp_cam renders into a 94%-transparent SubViewport without CameraAttributes auto-exposure:
		# match the world camera's noon-sun adaptation (~0.45x so bare 1st-person hands never blow out)
		# and night boost (~1.38x + floor ambient so pistols/gloves stay readable on dark streets)!
		if not _interior and lum < 0.06:
			fe.ambient_light_color = fe.ambient_light_color.lerp(Color(0.11, 0.13, 0.17), 0.75)
		fe.ambient_light_energy = 0.48 if _interior else lerpf(0.88, 0.28, _ext_daylight)
		fe.ambient_light_sky_contribution = we.ambient_light_sky_contribution
		fe.sky = we.sky
		fe.tonemap_mode = we.tonemap_mode
		var fp_exp_scale := 0.88 if _interior else lerpf(1.38, 0.45, _ext_daylight)
		fe.tonemap_exposure = we.tonemap_exposure * fp_exp_scale
		fe.tonemap_white = we.tonemap_white
		fe.adjustment_enabled = we.adjustment_enabled
		fe.adjustment_brightness = we.adjustment_brightness
		fe.adjustment_contrast = we.adjustment_contrast
		fe.adjustment_saturation = we.adjustment_saturation
		fe.adjustment_color_correction = we.adjustment_color_correction
		if fe.ambient_light_source == Environment.AMBIENT_SOURCE_BG:
			fe.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR   # our background is transparent
	# the game's own first-person frustum (vertical half-angle tangent) - the mouse hit-tests the
	# 3D Pip-Boy buttons through it; the 55-degree constant is only the fallback
	_fp_cam.fov = rad_to_deg(2.0 * atan(_fp_tan_half)) if _fp_tan_half > 0.0 else rad_to_deg(2.0 * atan(tan(deg_to_rad(FP_FOV_DEG) * 0.5) * 0.75))
	_fp_cam.current = true


## Pip-Boy: while its menus are up, the mirrored UI renders into a viewport shown on the
## first-person Pip-Boy's 'pipboyscreen' mesh (like the game's render target); flat otherwise.
const PIP_SCREEN_SHADER := preload("res://shaders/fnv_pipboy_screen.gdshader")
var _pip_vp: SubViewport
var _pip_mat: ShaderMaterial
var _pip_screen: MeshInstance3D
var _pip_screens: Array[MeshInstance3D] = []
## The three page lamps. The game's scene data holds all three in the same state, so the open
## page (plugin UI flags bits 1-3: STATS/ITEMS/DATA) decides which one glows.
const PIP_LAMPS := ["statsglow", "itemsglow", "dataglow"]
var _pip_lamps: Array = []   # [MeshInstance3D, page]


func _update_pip_lamps() -> void:
	var page := 0
	for k in 3:
		if tile_ui.ui_flags & (2 << k): page = k + 1
	for e in _pip_lamps:
		if is_instance_valid(e[0]): (e[0] as MeshInstance3D).visible = page != 0 and e[1] == page


## The Pip-Boy screen is two meshes on the same surface: 'pipboyscreen' (background) and
## 'ScreenLit' (lit layer on top - the game puts the menu render target there). Both get the UI.
## 'PipboyLightEffect' (additive green shell) is hidden: drawn at full strength it fogged the
## whole Pip-Boy; the Pip-Boy light itself is a real light and still works.
func _find_pip_screen() -> MeshInstance3D:
	if _pip_screen and is_instance_valid(_pip_screen): return _pip_screen
	_pip_screen = null
	_pip_screens.clear()
	_pip_lamps.clear()
	if not (_actors.has(FP_ID) and is_instance_valid(_actors[FP_ID])): return null
	for mi: MeshInstance3D in _actors[FP_ID].find_children("*", "MeshInstance3D", true, false):
		var nm := String(mi.name).to_lower()
		for k in PIP_LAMPS.size():
			if nm.begins_with(PIP_LAMPS[k]): _pip_lamps.append([mi, k + 1])
		if nm.contains("pipboylighteffect"): mi.visible = false
		elif nm.begins_with("screenlit"): mi.visible = false   # coplanar duplicate of pipboyscreen_0 (z-fought & doubled brightness)
		elif nm.contains("pipboyscreen"):
			_pip_screens.append(mi)
			if _pip_screen == null: _pip_screen = mi
	return _pip_screen


var _pip_cursor: TileUI   # Pip-Boy open: the mouse cursor in real screen space (3D buttons below the glass)


func _update_pip_cursor() -> void:
	if _pip_cursor == null:
		_pip_cursor = TileUI.new(nif)
		_pip_cursor.name = "PipCursor"
		_hud_layer_node().add_child(_pip_cursor)
	var items := []
	if tile_ui.pip_mode:
		for it in tile_ui.items:
			if it[0] == 1 and String(it[11]).to_lower().ends_with("cursor.dds"): items.append(it)
			elif it.size() > 17 and it[17]: items.append(it)   # travel/yes-no prompt: full-screen UI
	_pip_cursor.visible = not items.is_empty()
	if items.is_empty(): return
	_pip_cursor.ui_size = tile_ui.ui_size
	_pip_cursor.items = items
	_pip_cursor.queue_redraw()


## Player position for shaders (plants bend away): the 3rd-person skeleton root, else the camera.
func _update_player_pos() -> void:
	# HUD compass: game north = +Y = Godot -Z, east = +X
	var fwd := -camera.global_basis.z
	if Vector2(fwd.x, fwd.z).length() > 1e-4:
		TileUI.compass_heading = fposmod(rad_to_deg(atan2(fwd.x, -fwd.z)), 360.0)
	var p := camera.global_position - Vector3(0, 1.6, 0)
	if _actors.has(PLAYER_REF_ID) and is_instance_valid(_actors[PLAYER_REF_ID]):
		var sk: Skeleton3D = _actors[PLAYER_REF_ID].get_node_or_null("Skeleton3D")
		var bi := sk.find_bone("Bip01") if sk else -1
		if bi >= 0: p = (sk.global_transform * sk.get_bone_global_pose(bi)).origin
	_player_pos = p
	RenderingServer.global_shader_parameter_set("fnv_player_pos", p)


var _player_pos := Vector3.ZERO
var _local_map: LocalMap


## Pip-Boy local map shown: render Godot's own top-down map with the player under the game's cursor.
func _update_local_map() -> void:
	if not tile_ui.local_map_shown: return
	if _local_map == null:
		_local_map = LocalMap.new(); _local_map.name = "LocalMap"; add_child(_local_map)
	var r := tile_ui.map_rect
	var offset := r.get_center() - tile_ui.map_cursor.get_center() if tile_ui.map_cursor.size.x > 0.0 else Vector2.ZERO
	_local_map.update_view(get_viewport().world_3d, _player_pos, offset, _interior, camera.cull_mask)


func _update_pipboy() -> void:
	_update_pip_cursor()
	_update_player_pos()
	var screen := _find_pip_screen() if (tile_ui.ui_flags & 1) else null
	var want_pip := screen != null
	if want_pip:
		_update_pip_lamps()
		_update_local_map()
	if want_pip and _pip_vp == null:
		_pip_vp = SubViewport.new()
		_pip_vp.size = Vector2i(1024, 768)
		_pip_vp.transparent_bg = true
		_pip_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		add_child(_pip_vp)
		_pip_mat = ShaderMaterial.new()
		_pip_mat.shader = PIP_SCREEN_SHADER
		_pip_mat.set_shader_parameter("screen_tex", _pip_vp.get_texture())
	if want_pip:
		if tile_ui.get_parent() != _pip_vp:
			tile_ui.reparent(_pip_vp, false)
			tile_ui.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		tile_ui.pip_mode = true
		for sc in _pip_screens:
			if is_instance_valid(sc) and sc.material_override != _pip_mat: sc.material_override = _pip_mat
	elif tile_ui.pip_mode or (_pip_vp and tile_ui.get_parent() == _pip_vp):
		tile_ui.pip_mode = false
		tile_ui.reparent(_hud_layer_node(), false)
		tile_ui.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		tile_ui.queue_redraw()


func _hud_layer_node() -> Node:
	return hud.get_parent()


func _hide_player_in_first_person(a: Node3D) -> void:
	var sk: Skeleton3D = a.get_node("Skeleton3D")
	var hb := sk.find_bone("Bip01 Head")
	if hb < 0: return
	a.visible = (sk.global_transform * sk.get_bone_global_pose(hb)).origin.distance_to(camera.global_position) > 0.6


func _on_actor_pose(p: PackedByteArray, o: int) -> void:
	var n := p.decode_u32(o); o += 4
	var fp_posed := false
	for i in n:
		var id := p.decode_u32(o); o += 4
		var ps := o
		o = ActorBuilder.apply_pose(_actors.get(id), p, o)
		if actor_raw.has(id): actor_raw[id][2] = p.slice(ps, o)
		if id == FP_ID: fp_posed = true
	# third person (or no 1st-person scene): the plugin stops posing it -> drop it
	if not fp_posed and _actors.has(FP_ID):
		_actors[FP_ID].queue_free(); _actors.erase(FP_ID)
	# the 3rd-person player body: hidden exactly while the 1st-person view is active
	if _actors.has(PLAYER_REF_ID) and is_instance_valid(_actors[PLAYER_REF_ID]):
		_actors[PLAYER_REF_ID].visible = not fp_posed


# ------------------------------------------------------------------ model streaming
func _process_load_queue() -> void:
	model_cache.poll()
	_collect_lands()
	# models finished by the cache come back into the queue (cheap: just instancing)
	if not _waiting.is_empty() and Engine.get_process_frames() % 10 == 0:
		_load_queue.append_array(_waiting); _waiting.clear()
	var deadline := Time.get_ticks_usec() + int(load_budget_ms * 1000.0)
	while not _load_queue.is_empty() and Time.get_ticks_usec() < deadline:
		var id: int = _load_queue.pop_front()
		if not _refs.has(id): continue
		var e: Dictionary = _refs[id]
		if e.node: continue
		var node := _make_node_for(e)
		if node == null:
			if e.get("pending", false): _waiting.append(id)
			continue
		node.name = "%08X" % id
		refs_root.add_child(node)
		e.node = node
		if e.has("xf"):
			_apply_xf(node, e.xf, 0)
			e.erase("xf")
		if e.has("node_xf"): _apply_node_xforms(e)
		if e.has("tex_swaps"): _apply_tex_swaps(e)
		if e.has("emit"): _apply_emit(node, e.emit)
		if e.has("geom_state"): _apply_geom_state(node, e.geom_state)


func _make_node_for(e: Dictionary) -> Node3D:
	if e.id == PLAYER_REF_ID:
		return null  # camera sits in the player; first-person body comes with actor support
	var path: String = e.path
	var ftype: int = e.type
	if ftype == FORM_NPC or ftype == FORM_CREATURE:
		if not show_actors_placeholder: return null
		var mi := MeshInstance3D.new()
		var cap := CapsuleMesh.new(); cap.radius = 0.3; cap.height = 1.8
		mi.mesh = cap; mi.position.y = 0.9
		var holder := Node3D.new(); holder.add_child(mi)
		return holder
	if path == "": return null
	var lp := path.to_lower()
	if lp.begins_with("markers\\") or lp.contains("\\marker") or lp.begins_with("marker"):
		return null
	var n := model_cache.instance(path)
	e.pending = n == null and not model_cache.failed(path)
	if n:
		# skinned pieces of statics (flags, cloth) are driven through the actor path instead
		for mi: MeshInstance3D in n.find_children("*", "MeshInstance3D", true, false):
			if mi.has_meta("fnv_skinned"): mi.visible = false
	return n

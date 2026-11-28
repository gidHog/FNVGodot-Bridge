class_name GraphicsOptionsWindow
extends Window
## In-game Godot Graphics Options Menu (toggle with F10).
## Opens as a focusable native OS overlay window above the docked renderer (same pattern as F8/F6)
## so mouse clicks, dropdowns and sliders work while FalloutNV.exe runs underneath.
## Changing 3D Render Resolution adjusts Viewport.scaling_3d_scale (and _fp_vp) ONLY, keeping
## TileUI (HUD, menus, Pip-Boy, loading screens, fonts & mouse hitboxes) at 100% crisp native size.

const SAVE_PATH := "user://graphics_options.json"

const RES_PRESETS := [
	["Native (Match Display)", 0, 0],
	["1280 x 720 (HD 720p)", 1280, 720],
	["1600 x 900 (HD+ 900p)", 1600, 900],
	["1920 x 1080 (FHD 1080p)", 1920, 1080],
	["2560 x 1440 (QHD 1440p)", 2560, 1440],
	["3440 x 1440 (UWQHD)", 3440, 1440],
	["3840 x 2160 (4K UHD)", 3840, 2160],
	["Custom Render Scale %", -1, -1],
]

const FPS_CAPS := [
	["Uncapped", 0],
	["60 FPS", 60],
	["90 FPS", 90],
	["120 FPS", 120],
	["144 FPS", 144],
	["165 FPS", 165],
	["240 FPS", 240],
]

const DEFAULTS := {
	"display_mode": 0,          # 0 = Borderless Fullscreen, 1 = Windowed
	"window_res_idx": 3,        # Windowed size when display_mode == 1 (default 1920x1080)
	"render_res_idx": 0,        # 0 = Native, 1..6 = fixed target height, 7 = Custom %
	"render_scale_pct": 100,    # 50..200 (used when render_res_idx == 7)
	"upscaler": 2,              # 0 = Bilinear, 1 = FSR 1.0, 2 = FSR 2.2
	"fsr_sharpness": 0.4,       # 0.0 (sharpest) .. 2.0 (softest) in Godot's fsr_sharpness attenuation; UI shows 0..100% sharpness!
	"vsync": 0,                 # 0 = Off, 1 = On, 2 = Adaptive, 3 = Mailbox
	"fps_cap_idx": 0,           # index into FPS_CAPS
	"perf_hud": 1,              # 0 = Off, 1 = Detailed + Graph, 2 = Compact
	"msaa": 1,                  # 0 = Off, 1 = 2x, 2 = 4x, 3 = 8x
	"taa": false,
	"screen_aa": 1,             # 0 = Off, 1 = FXAA, 2 = SMAA
	"anisotropy": 4,            # 0=1x, 1=2x, 2=4x, 3=8x, 4=16x
	"sdfgi": true,
	"ssil": true,
	"ssao": true,
	"ssao_intensity": 2.4,
	"ssr": true,
	"ssr_steps": 64,
	"volumetric_fog": true,
	"volumetric_strength": 1.0,
	"sun_shadow_res": 2,        # 0=2048, 1=4096, 2=8192, 3=16384
	"sun_shadow_dist": 250.0,
	"shadowed_lights": 16,
	"cube_shadows": 4,
	"pos_shadow_atlas": 2,      # 0=2048, 1=4096, 2=8192
	"glow": true,
	"glow_intensity": 0.42,
	"exposure_scale": 0.34,
	"mesh_lod_idx": 1,          # 0=Ultra(0.15), 1=High(0.35), 2=Medium(1.0), 3=Perf(2.5)
	"contact_shadows": true,
	"contact_shadow_strength": 0.50,
	"emissive_lights": true,
	"cloud_shadows": true,
	"heat_haze": true,
	"micro_clutter": true,
}

var bridge: Node3D
var cfg: Dictionary = DEFAULTS.duplicate(true)
var _controls := {}
var _res_info_lbl: Label
var _aa_note_lbl: Label
var _updating_ui := false


func _init(p_bridge: Node3D) -> void:
	bridge = p_bridge
	title = "Fallout: New Vegas — Godot Graphics Options (F10)"
	size = Vector2i(880, 650)
	min_size = Vector2i(760, 520)
	transient = false
	unfocusable = false
	always_on_top = true
	visible = false
	close_requested.connect(close_menu)


func _ready() -> void:
	_apply_theme()
	_build_ui()
	load_settings()
	var root_win := bridge.get_window()
	if root_win and not root_win.size_changed.is_connected(_on_main_window_resized):
		root_win.size_changed.connect(_on_main_window_resized)
	apply_all()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_F10 or event.keycode == KEY_ESCAPE:
			get_viewport().set_input_as_handled()
			close_menu()


func toggle_menu() -> void:
	if visible: close_menu()
	else: open_menu()


func open_menu() -> void:
	_sync_ui_from_cfg()
	_update_res_readout()
	# Center over the game/main window
	var mw := bridge.get_window()
	if mw:
		var mp := mw.position
		var ms := mw.size
		position = Vector2i(mp.x + maxi(0, (ms.x - size.x) / 2), mp.y + maxi(0, (ms.y - size.y) / 2))
		show()
	else:
		popup_centered()
	grab_focus()


func close_menu() -> void:
	save_settings()
	hide()
	# Hand focus right back to FalloutNV.exe so gameplay resumes without an extra click
	if bridge and bridge._tcp and bridge._tcp.get_status() == StreamPeerTCP.STATUS_CONNECTED:
		bridge._tcp.put_data("ACTIVATE\n".to_utf8_buffer())


func load_settings() -> void:
	cfg = DEFAULTS.duplicate(true)
	if FileAccess.file_exists(SAVE_PATH):
		var j = JSON.parse_string(FileAccess.get_file_as_string(SAVE_PATH))
		if j is Dictionary:
			for k in DEFAULTS:
				if j.has(k): cfg[k] = j[k]
	_sync_ui_from_cfg()


func save_settings() -> void:
	var f := FileAccess.open(SAVE_PATH, FileAccess.WRITE)
	if f:
		f.store_string(JSON.stringify(cfg, "\t"))
		f.close()


func _on_main_window_resized() -> void:
	# Re-evaluate 3D render scale so a fixed target resolution (e.g. 1920x1080) stays exact
	# while 2D CanvasLayer UI (TileUI, PerfOverlay) always stays at 1:1 native display resolution!
	_apply_resolution_only()
	_update_res_readout()


func _compute_3d_scale() -> float:
	var vp := bridge.get_viewport()
	var win_h := maxf(1.0, vp.get_visible_rect().size.y)
	var idx := clampi(int(cfg.render_res_idx), 0, RES_PRESETS.size() - 1)
	if idx == 0:
		return 1.0
	if idx == RES_PRESETS.size() - 1:
		return clampf(float(cfg.render_scale_pct) / 100.0, 0.25, 2.0)
	var target_h := float(RES_PRESETS[idx][2])
	return clampf(target_h / win_h, 0.25, 2.0)


func _apply_resolution_only() -> void:
	if bridge == null: return
	var vp := bridge.get_viewport()
	var sc := _compute_3d_scale()
	var up_idx := clampi(int(cfg.upscaler), 0, 2)
	var scaling_mode := Viewport.SCALING_3D_MODE_BILINEAR
	# Note: Godot's FSR1/FSR2 are upscalers (scale <= 1.0); for supersampling (> 1.0), Bilinear downsamples cleanly
	if sc <= 1.001:
		match up_idx:
			1: scaling_mode = Viewport.SCALING_3D_MODE_FSR
			2:
				# Only engage FSR2 when upscaling (< 0.995) or if TAA/FSR2 AA is desired; if MSAA > Off at 100% Native,
				# keep Bilinear so hardware MSAA stays active instead of FSR2 overriding MSAA!
				if sc < 0.995 or int(cfg.msaa) == 0:
					scaling_mode = Viewport.SCALING_3D_MODE_FSR2
	vp.scaling_3d_mode = scaling_mode
	vp.scaling_3d_scale = sc
	vp.fsr_sharpness = clampf(float(cfg.fsr_sharpness), 0.0, 2.0)

	# FSR 2.2 is a temporal upscaler/AA and is mutually exclusive with hardware 3D MSAA & separate TAA in Vulkan Forward+
	var using_fsr2 := scaling_mode == Viewport.SCALING_3D_MODE_FSR2
	var msaa_modes := [Viewport.MSAA_DISABLED, Viewport.MSAA_2X, Viewport.MSAA_4X, Viewport.MSAA_8X]
	var msaa_val: Viewport.MSAA = Viewport.MSAA_DISABLED if using_fsr2 else msaa_modes[clampi(int(cfg.msaa), 0, 3)]
	vp.msaa_3d = msaa_val
	vp.use_taa = false if using_fsr2 else bool(cfg.taa)
	var ssaa_modes := [Viewport.SCREEN_SPACE_AA_DISABLED, Viewport.SCREEN_SPACE_AA_FXAA, Viewport.SCREEN_SPACE_AA_SMAA]
	vp.screen_space_aa = ssaa_modes[clampi(int(cfg.screen_aa), 0, 2)]

	# Mirror 3D scaling & MSAA to the 1st-person hands/weapon SubViewport (_fp_vp) so weapon sharpness matches!
	if bridge._fp_vp:
		bridge._fp_vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR if using_fsr2 else scaling_mode
		bridge._fp_vp.scaling_3d_scale = sc
		bridge._fp_vp.msaa_3d = msaa_modes[clampi(int(cfg.msaa), 0, 3)]

	if _aa_note_lbl:
		_aa_note_lbl.text = "FSR 2.2 Temporal AA active (replaces hardware MSAA while upscaling)." if using_fsr2 else ""


func apply_all(send_window_cmd := false) -> void:
	if bridge == null: return
	var vp := bridge.get_viewport()
	_apply_resolution_only()

	# Display Mode (Borderless Fullscreen vs Windowed)
	if send_window_cmd and bridge._tcp and bridge._tcp.get_status() == StreamPeerTCP.STATUS_CONNECTED:
		var bl := 1 if int(cfg.display_mode) == 0 else 0
		var cmd := "BORDERLESS %d\n" % bl
		if bl == 0:
			var widx := clampi(int(cfg.window_res_idx), 1, 6)
			cmd += "WINRES %d %d\n" % [int(RES_PRESETS[widx][1]), int(RES_PRESETS[widx][2])]
		bridge._tcp.put_data(cmd.to_utf8_buffer())
	elif send_window_cmd and not bridge.replace_game_view:
		var rw := bridge.get_window()
		if int(cfg.display_mode) == 0:
			rw.mode = Window.MODE_FULLSCREEN
		else:
			rw.mode = Window.MODE_WINDOWED
			var widx2 := clampi(int(cfg.window_res_idx), 1, 6)
			rw.size = Vector2i(int(RES_PRESETS[widx2][1]), int(RES_PRESETS[widx2][2]))

	# VSync & FPS Cap
	var vs_modes := [DisplayServer.VSYNC_DISABLED, DisplayServer.VSYNC_ENABLED, DisplayServer.VSYNC_ADAPTIVE, DisplayServer.VSYNC_MAILBOX]
	DisplayServer.window_set_vsync_mode(vs_modes[clampi(int(cfg.vsync), 0, 3)])
	var cap_idx := clampi(int(cfg.fps_cap_idx), 0, FPS_CAPS.size() - 1)
	Engine.max_fps = int(FPS_CAPS[cap_idx][1])

	# Performance HUD
	if bridge.get("perf_overlay") and bridge.perf_overlay:
		bridge.perf_overlay.mode = clampi(int(cfg.perf_hud), 0, 2)

	# Anisotropy & Mesh LOD
	var aniso_modes := [
		Viewport.ANISOTROPY_DISABLED, Viewport.ANISOTROPY_2X, Viewport.ANISOTROPY_4X,
		Viewport.ANISOTROPY_8X, Viewport.ANISOTROPY_16X
	]
	vp.anisotropic_filtering_level = aniso_modes[clampi(int(cfg.anisotropy), 0, 4)]
	var lod_vals := [0.15, 0.35, 1.0, 2.5]
	vp.mesh_lod_threshold = lod_vals[clampi(int(cfg.mesh_lod_idx), 0, 3)]

	# Shadows
	var dir_sizes := [2048, 4096, 8192, 16384]
	RenderingServer.directional_shadow_atlas_set_size(dir_sizes[clampi(int(cfg.sun_shadow_res), 0, 3)], true)
	if bridge.sun:
		bridge.sun.directional_shadow_max_distance = clampf(float(cfg.sun_shadow_dist), 80.0, 450.0)
	bridge.shadowed_lights = clampi(int(cfg.shadowed_lights), 0, 32)
	bridge.cube_shadow_lights = clampi(int(cfg.cube_shadows), 0, 8)
	var pos_sizes := [2048, 4096, 8192]
	vp.positional_shadow_atlas_size = pos_sizes[clampi(int(cfg.pos_shadow_atlas), 0, 2)]

	# Environment (SDFGI, SSIL, SSAO, SSR, Volumetric Fog, Glow, Exposure)
	bridge.opt_sdfgi = bool(cfg.sdfgi)
	bridge.opt_ssil = bool(cfg.ssil)
	bridge.opt_ssr = bool(cfg.ssr)
	bridge.opt_exposure_scale = clampf(float(cfg.exposure_scale), 0.15, 0.70)
	bridge.volumetric_strength = clampf(float(cfg.volumetric_strength), 0.0, 2.5) if bool(cfg.volumetric_fog) else 0.0
	if bridge._cam_attr:
		bridge._cam_attr.auto_exposure_scale = bridge.opt_exposure_scale

	if bridge.world_env and bridge.world_env.environment:
		var env: Environment = bridge.world_env.environment
		env.sdfgi_enabled = bool(cfg.sdfgi) and not (bridge._interior and bridge._gi_node != null)
		env.ssil_enabled = bool(cfg.ssil)
		env.ssao_enabled = bool(cfg.ssao)
		env.ssao_intensity = clampf(float(cfg.ssao_intensity), 0.2, 4.5)
		env.ssr_enabled = bridge.opt_ssr and not bridge._interior
		env.ssr_max_steps = clampi(int(cfg.ssr_steps), 16, 128)
		env.volumetric_fog_enabled = bridge.volumetric_strength > 0.0
		env.glow_enabled = bool(cfg.glow)
		env.glow_intensity = clampf(float(cfg.glow_intensity), 0.05, 1.5)
		if bridge._fp_cam and bridge._fp_cam.environment:
			bridge._fp_cam.environment.ssao_enabled = bool(cfg.ssao)
			bridge._fp_cam.environment.ssao_intensity = env.ssao_intensity
			bridge._fp_cam.environment.glow_enabled = bool(cfg.glow)
			bridge._fp_cam.environment.glow_intensity = env.glow_intensity

	# 2026 AAA Upgrades: Contact Shadows, Emissive Neon Lights, Cloud Shadows, Heat Haze, Micro-Clutter
	if bridge.get("contact_shadows_fx") and bridge.contact_shadows_fx:
		bridge.contact_shadows_fx.active = bool(cfg.get("contact_shadows", true))
		bridge.contact_shadows_fx.strength = clampf(float(cfg.get("contact_shadow_strength", 0.50)), 0.0, 0.85)
		bridge.contact_shadows_fx.micro_ao = bridge.contact_shadows_fx.strength * 0.60
	if bridge.get("heat_haze_fx") and bridge.heat_haze_fx:
		bridge.heat_haze_fx.enabled_opt = bool(cfg.get("heat_haze", true))
	bridge.opt_heat_haze = 1.0 if bool(cfg.get("heat_haze", true)) else 0.0
	EmissiveLights.enabled = bool(cfg.get("emissive_lights", true))
	LandBuilder.micro_clutter_enabled = bool(cfg.get("micro_clutter", true))
	RenderingServer.global_shader_parameter_set("fnv_cloud_shadow_strength", 1.0 if bool(cfg.get("cloud_shadows", true)) else 0.0)
	if bridge.refs_root:
		for n in bridge.refs_root.get_children():
			if n.has_meta("fnv_emissive_lights"):
				EmissiveLights.sync_geom_state(n)
	if bridge._land_root:
		for ln in bridge._land_root.get_children():
			for mmi: MultiMeshInstance3D in ln.find_children("DesertMicroClutter*", "MultiMeshInstance3D", true, false):
				mmi.visible = LandBuilder.micro_clutter_enabled

	_update_res_readout()


func apply_preset(preset_name: String) -> void:
	match preset_name:
		"Low":
			cfg.msaa = 0; cfg.taa = false; cfg.screen_aa = 1; cfg.anisotropy = 1
			cfg.sdfgi = false; cfg.ssil = false; cfg.ssao = false; cfg.ssr = false
			cfg.volumetric_fog = false; cfg.sun_shadow_res = 0; cfg.sun_shadow_dist = 130.0
			cfg.shadowed_lights = 4; cfg.cube_shadows = 0; cfg.pos_shadow_atlas = 0; cfg.mesh_lod_idx = 3
			cfg.contact_shadows = false; cfg.emissive_lights = false; cfg.cloud_shadows = false; cfg.heat_haze = false; cfg.micro_clutter = false
		"Medium":
			cfg.msaa = 0; cfg.taa = false; cfg.screen_aa = 1; cfg.anisotropy = 2
			cfg.sdfgi = false; cfg.ssil = false; cfg.ssao = true; cfg.ssao_intensity = 2.0; cfg.ssr = false
			cfg.volumetric_fog = true; cfg.volumetric_strength = 0.8; cfg.sun_shadow_res = 1; cfg.sun_shadow_dist = 180.0
			cfg.shadowed_lights = 8; cfg.cube_shadows = 2; cfg.pos_shadow_atlas = 1; cfg.mesh_lod_idx = 2
			cfg.contact_shadows = true; cfg.emissive_lights = true; cfg.cloud_shadows = true; cfg.heat_haze = false; cfg.micro_clutter = false
		"High":
			cfg.msaa = 1; cfg.taa = false; cfg.screen_aa = 1; cfg.anisotropy = 3
			cfg.sdfgi = true; cfg.ssil = true; cfg.ssao = true; cfg.ssao_intensity = 2.4; cfg.ssr = true; cfg.ssr_steps = 48
			cfg.volumetric_fog = true; cfg.volumetric_strength = 1.0; cfg.sun_shadow_res = 2; cfg.sun_shadow_dist = 250.0
			cfg.shadowed_lights = 16; cfg.cube_shadows = 4; cfg.pos_shadow_atlas = 2; cfg.mesh_lod_idx = 1
			cfg.contact_shadows = true; cfg.emissive_lights = true; cfg.cloud_shadows = true; cfg.heat_haze = true; cfg.micro_clutter = true
		"Ultra":
			cfg.msaa = 2; cfg.taa = false; cfg.screen_aa = 2; cfg.anisotropy = 4
			cfg.sdfgi = true; cfg.ssil = true; cfg.ssao = true; cfg.ssao_intensity = 2.4; cfg.ssr = true; cfg.ssr_steps = 64
			cfg.volumetric_fog = true; cfg.volumetric_strength = 1.0; cfg.sun_shadow_res = 2; cfg.sun_shadow_dist = 300.0
			cfg.shadowed_lights = 24; cfg.cube_shadows = 6; cfg.pos_shadow_atlas = 2; cfg.mesh_lod_idx = 0
			cfg.contact_shadows = true; cfg.emissive_lights = true; cfg.cloud_shadows = true; cfg.heat_haze = true; cfg.micro_clutter = true
		"Extreme":
			cfg.msaa = 3; cfg.taa = false; cfg.screen_aa = 2; cfg.anisotropy = 4
			cfg.sdfgi = true; cfg.ssil = true; cfg.ssao = true; cfg.ssao_intensity = 2.6; cfg.ssr = true; cfg.ssr_steps = 128
			cfg.volumetric_fog = true; cfg.volumetric_strength = 1.1; cfg.sun_shadow_res = 3; cfg.sun_shadow_dist = 380.0
			cfg.shadowed_lights = 32; cfg.cube_shadows = 8; cfg.pos_shadow_atlas = 2; cfg.mesh_lod_idx = 0
			cfg.contact_shadows = true; cfg.emissive_lights = true; cfg.cloud_shadows = true; cfg.heat_haze = true; cfg.micro_clutter = true
	_sync_ui_from_cfg()
	apply_all(false)
	save_settings()


func _update_res_readout() -> void:
	if _res_info_lbl == null or bridge == null: return
	var vp := bridge.get_viewport()
	var win_sz := vp.get_visible_rect().size
	var sc := vp.scaling_3d_scale
	var rw := maxi(1, roundi(win_sz.x * sc))
	var rh := maxi(1, roundi(win_sz.y * sc))
	_res_info_lbl.text = "Active 3D Buffer: %d x %d (%d%%)   |   Native UI / HUD Canvas: %d x %d (100%% untouched)" % [
		rw, rh, roundi(sc * 100.0), roundi(win_sz.x), roundi(win_sz.y)]
	if _controls.has("render_scale_pct"):
		_controls["render_scale_pct"][0].editable = int(cfg.render_res_idx) == RES_PRESETS.size() - 1
	if _controls.has("window_res_idx"):
		(_controls["window_res_idx"] as OptionButton).disabled = int(cfg.display_mode) == 0


func _apply_theme() -> void:
	var th := Theme.new()
	var bg := StyleBoxFlat.new()
	bg.bg_color = Color(0.07, 0.075, 0.09, 0.98)
	bg.border_color = Color(1.0, 0.72, 0.25, 0.55)
	bg.set_border_width_all(1)
	bg.set_content_margin_all(12)
	th.set_stylebox("panel", "PanelContainer", bg)

	var card := StyleBoxFlat.new()
	card.bg_color = Color(0.10, 0.11, 0.13, 0.95)
	card.border_color = Color(1.0, 0.72, 0.25, 0.22)
	card.set_border_width_all(1)
	card.set_corner_radius_all(4)
	card.set_content_margin_all(10)
	th.set_stylebox("panel", "TabContainer", card)

	var btn := StyleBoxFlat.new()
	btn.bg_color = Color(0.16, 0.14, 0.11, 1.0)
	btn.border_color = Color(1.0, 0.72, 0.25, 0.55)
	btn.set_border_width_all(1)
	btn.set_corner_radius_all(3)
	btn.content_margin_left = 10; btn.content_margin_right = 10; btn.content_margin_top = 5; btn.content_margin_bottom = 5
	th.set_stylebox("normal", "Button", btn)

	var btn_h := btn.duplicate() as StyleBoxFlat
	btn_h.bg_color = Color(0.28, 0.22, 0.12, 1.0)
	btn_h.border_color = Color(1.0, 0.78, 0.32, 0.95)
	th.set_stylebox("hover", "Button", btn_h)
	th.set_color("font_color", "Label", Color(0.92, 0.91, 0.88))
	th.set_color("font_color", "Button", Color(1.0, 0.82, 0.42))
	theme = th


func _build_ui() -> void:
	var outer := PanelContainer.new()
	outer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(outer)

	var root_v := VBoxContainer.new()
	root_v.add_theme_constant_override("separation", 8)
	outer.add_child(root_v)

	# Header + Quick Presets
	var hdr := HBoxContainer.new()
	var title_lbl := Label.new()
	title_lbl.text = "GODOT GRAPHICS OPTIONS"
	title_lbl.add_theme_color_override("font_color", Color(1.0, 0.76, 0.28))
	title_lbl.add_theme_font_size_override("font_size", 16)
	title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hdr.add_child(title_lbl)

	var p_lbl := Label.new(); p_lbl.text = "Preset: "; hdr.add_child(p_lbl)
	for p in ["Low", "Medium", "High", "Ultra", "Extreme"]:
		var b := Button.new(); b.text = p
		b.pressed.connect(func(): apply_preset(p))
		hdr.add_child(b)
	root_v.add_child(hdr)

	_res_info_lbl = Label.new()
	_res_info_lbl.add_theme_color_override("font_color", Color(0.55, 0.92, 0.62))
	_res_info_lbl.add_theme_font_size_override("font_size", 13)
	root_v.add_child(_res_info_lbl)

	var tabs := TabContainer.new()
	tabs.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root_v.add_child(tabs)

	# --- TAB 1: Display & Resolution ---
	var t_disp := _make_tab(tabs, "Display & Resolution")
	_add_option(t_disp, "display_mode", "Display Mode", ["Borderless Fullscreen (Recommended)", "Windowed (Resizable)"], true)
	var win_names: Array[String] = ["(Fullscreen)"]
	for i in range(1, 7): win_names.append(String(RES_PRESETS[i][0]))
	_add_option(t_disp, "window_res_idx", "Window Size (Windowed Mode)", win_names, true)
	var r_names: Array[String] = []
	for r in RES_PRESETS: r_names.append(String(r[0]))
	_add_option(t_disp, "render_res_idx", "3D Render Resolution (UI Stays Native)", r_names, false)
	_add_slider(t_disp, "render_scale_pct", "Custom 3D Render Scale (%)", 50.0, 200.0, 5.0, "%d%%")
	_add_option(t_disp, "upscaler", "3D Upscaler", ["Bilinear", "AMD FSR 1.0 (Spatial)", "AMD FSR 2.2 (Temporal)"], false)
	_add_slider(t_disp, "fsr_sharpness", "FSR Attenuation (0.0 = Sharpest, 2.0 = Soft)", 0.0, 2.0, 0.05, "%.2f")
	_add_option(t_disp, "vsync", "VSync", ["Off (Lowest Latency)", "On", "Adaptive", "Mailbox (FastSync)"], false)
	var cap_names: Array[String] = []
	for c in FPS_CAPS: cap_names.append(String(c[0]))
	_add_option(t_disp, "fps_cap_idx", "Max Framerate Limit", cap_names, false)
	_add_option(t_disp, "perf_hud", "Performance Counter (F3)", ["Off", "Detailed (FPS + 1% Low + Graph)", "Compact (FPS + 1% Low)"], false)

	# --- TAB 2: Anti-Aliasing & Detail ---
	var t_aa := _make_tab(tabs, "Anti-Aliasing & Detail")
	_aa_note_lbl = Label.new()
	_aa_note_lbl.add_theme_color_override("font_color", Color(1.0, 0.78, 0.32))
	t_aa.add_child(_aa_note_lbl)
	_add_option(t_aa, "msaa", "3D Hardware MSAA", ["Off", "2x MSAA", "4x MSAA", "8x MSAA"], false)
	_add_check(t_aa, "taa", "Temporal Anti-Aliasing (TAA)")
	_add_option(t_aa, "screen_aa", "Screen-Space AA", ["Off", "FXAA", "SMAA"], false)
	_add_option(t_aa, "anisotropy", "Anisotropic Texture Filtering", ["Off (1x)", "2x", "4x", "8x", "16x"], false)
	_add_option(t_aa, "mesh_lod_idx", "Geometry / PN-Remesh LOD Quality", ["Ultra (0.15 px)", "High (0.35 px)", "Medium (1.0 px)", "Performance (2.5 px)"], false)
	_add_check(t_aa, "micro_clutter", "Procedural 3D Mojave Desert Pebble & Stone Clutter")

	# --- TAB 3: Lighting, GI & Shadows ---
	var t_light := _make_tab(tabs, "Lighting & Shadows")
	_add_check(t_light, "sdfgi", "Real-Time Global Illumination (SDFGI)")
	_add_check(t_light, "ssil", "Screen-Space Indirect Lighting (SSIL)")
	_add_check(t_light, "ssao", "Ambient Occlusion (SSAO)")
	_add_slider(t_light, "ssao_intensity", "SSAO Intensity", 0.4, 4.0, 0.1, "%.1f")
	_add_check(t_light, "contact_shadows", "Screen-Space Contact Shadows & Micro-Cavity (Compute)")
	_add_slider(t_light, "contact_shadow_strength", "Contact Shadow Strength", 0.1, 0.85, 0.05, "%.2f")
	_add_check(t_light, "emissive_lights", "Real-Time Neon Sign, Marquee & Vending Machine Lights")
	_add_check(t_light, "ssr", "Screen-Space Reflections (SSR)")
	_add_slider(t_light, "ssr_steps", "SSR Ray Steps", 16.0, 128.0, 16.0, "%d")
	_add_option(t_light, "sun_shadow_res", "Sun / Moon Shadow Resolution", ["2048", "4096", "8192", "16384 (Extreme)"], false)
	_add_slider(t_light, "sun_shadow_dist", "Directional Shadow Distance (m)", 100.0, 400.0, 10.0, "%d m")
	_add_slider(t_light, "shadowed_lights", "Max Shadow-Casting Point/Spot Lights", 0.0, 32.0, 2.0, "%d")
	_add_slider(t_light, "cube_shadows", "Seamless Omnidirectional Shadow Lights", 0.0, 8.0, 1.0, "%d")
	_add_option(t_light, "pos_shadow_atlas", "Point/Spot Shadow Atlas Size", ["2048", "4096", "8192"], false)

	# --- TAB 4: Atmosphere & Post ---
	var t_post := _make_tab(tabs, "Atmosphere & Post")
	_add_check(t_post, "cloud_shadows", "Moving Cumulus Cloud Ground Shadows")
	_add_check(t_post, "heat_haze", "Mojave Desert Convective Heat Shimmer (> 42m)")
	_add_check(t_post, "volumetric_fog", "Volumetric Fog & Light Shafts")
	_add_slider(t_post, "volumetric_strength", "Volumetric Haze Density", 0.2, 2.0, 0.1, "%.1fx")
	_add_check(t_post, "glow", "HDR Bloom / Neon Glow")
	_add_slider(t_post, "glow_intensity", "HDR Bloom Intensity", 0.1, 1.2, 0.02, "%.2f")
	_add_slider(t_post, "exposure_scale", "Auto-Exposure Brightness Scale", 0.18, 0.60, 0.02, "%.2f")

	# Footer bar
	var ftr := HBoxContainer.new()
	var hint := Label.new()
	hint.text = "Changes apply live. Press F10 or Esc to return to game."
	hint.add_theme_color_override("font_color", Color(0.72, 0.74, 0.78))
	hint.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hint.clip_text = true
	ftr.add_child(hint)

	var rst := Button.new(); rst.text = "Reset Defaults"
	rst.pressed.connect(func():
		cfg = DEFAULTS.duplicate(true)
		_sync_ui_from_cfg()
		apply_all(true)
		save_settings())
	ftr.add_child(rst)

	var cls := Button.new(); cls.text = "Save & Resume (F10)"
	cls.pressed.connect(close_menu)
	ftr.add_child(cls)
	root_v.add_child(ftr)


func _make_tab(tabs: TabContainer, tab_name: String) -> VBoxContainer:
	var sc := ScrollContainer.new()
	sc.name = tab_name
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	tabs.add_child(sc)
	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", 8)
	sc.add_child(vb)
	return vb


func _add_option(parent: VBoxContainer, key: String, label_txt: String, items: Array, win_cmd: bool) -> void:
	var hb := HBoxContainer.new()
	var lbl := Label.new(); lbl.text = label_txt; lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hb.add_child(lbl)
	var ob := OptionButton.new()
	ob.custom_minimum_size = Vector2(260, 0)
	ob.clip_text = true
	for it in items: ob.add_item(String(it))
	ob.item_selected.connect(func(idx: int):
		if _updating_ui: return
		cfg[key] = idx
		apply_all(win_cmd)
		save_settings())
	hb.add_child(ob)
	parent.add_child(hb)
	_controls[key] = ob


func _add_check(parent: VBoxContainer, key: String, label_txt: String) -> void:
	var hb := HBoxContainer.new()
	var cb := CheckBox.new(); cb.text = label_txt; cb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	cb.toggled.connect(func(on: bool):
		if _updating_ui: return
		cfg[key] = on
		apply_all(false)
		save_settings())
	hb.add_child(cb)
	parent.add_child(hb)
	_controls[key] = cb


func _add_slider(parent: VBoxContainer, key: String, label_txt: String, lo: float, hi: float, step_v: float, fmt: String) -> void:
	var hb := HBoxContainer.new()
	var lbl := Label.new(); lbl.text = label_txt; lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hb.add_child(lbl)
	var sl := HSlider.new()
	sl.min_value = lo; sl.max_value = hi; sl.step = step_v
	sl.custom_minimum_size = Vector2(210, 24)
	var vlbl := Label.new(); vlbl.custom_minimum_size = Vector2(68, 0); vlbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	sl.value_changed.connect(func(v: float):
		vlbl.text = fmt % (roundi(v) if fmt.contains("%d") else v)
		if _updating_ui: return
		cfg[key] = roundi(v) if fmt.contains("%d") else v
		apply_all(false)
		save_settings())
	hb.add_child(sl); hb.add_child(vlbl)
	parent.add_child(hb)
	_controls[key] = [sl, vlbl, fmt]


func _sync_ui_from_cfg() -> void:
	_updating_ui = true
	for key in _controls:
		var c = _controls[key]
		var val = cfg.get(key, DEFAULTS.get(key))
		if c is OptionButton:
			c.selected = clampi(int(val), 0, c.item_count - 1)
		elif c is CheckBox:
			c.button_pressed = bool(val)
		elif c is Array:
			var sl: HSlider = c[0]; var vlbl: Label = c[1]; var fmt: String = c[2]
			sl.value = float(val)
			vlbl.text = fmt % (roundi(float(val)) if fmt.contains("%d") else float(val))
	_updating_ui = false

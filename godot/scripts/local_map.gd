class_name LocalMap
extends SubViewport
## The Pip-Boy local map. The game draws it at runtime into a render target (no file), so Godot
## renders its own: a north-up orthographic top-down view of the mirrored world, grey and
## high-contrast like the game's map (the UI tints it with the Pip-Boy colour).
## Placement: the game's map cursor (player arrow) marks where the player is on the map image,
## so the view is shifted until the player lands exactly under it. Scale: 3 x 3 cells over the
## 512-unit image (the game's exterior local map).

const CELL_M := 4096.0 * 0.0142875   # one exterior cell in metres
const MAP_UI := 512.0                # the image tile's size in UI units
const SPAN_M := 3.0 * CELL_M         # area the image covers

static var instance: LocalMap

var cam: Camera3D
var _next := 0.0


func _init() -> void:
	instance = self
	size = Vector2i(512, 512)
	render_target_update_mode = SubViewport.UPDATE_DISABLED
	transparent_bg = false
	msaa_3d = Viewport.MSAA_2X
	cam = Camera3D.new()
	cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	cam.size = SPAN_M
	cam.keep_aspect = Camera3D.KEEP_WIDTH
	var e := Environment.new()
	e.background_mode = Environment.BG_COLOR
	e.background_color = Color(0.02, 0.02, 0.02)
	e.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	e.ambient_light_color = Color(0.75, 0.75, 0.75)
	e.ambient_light_energy = 1.0
	e.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	e.adjustment_enabled = true
	e.adjustment_saturation = 0.0     # the game's map is monochrome
	e.adjustment_contrast = 1.5
	e.adjustment_brightness = 1.1
	cam.environment = e
	add_child(cam)


## Re-render around the player (a few times per second while the map is shown).
## player: player position (Godot space); offset_ui: map-image centre minus player point, UI units.
func update_view(world: World3D, player: Vector3, offset_ui: Vector2, interior: bool, cull_mask: int) -> void:
	var now := Time.get_ticks_msec() / 1000.0
	if now < _next: return
	_next = now + 0.25
	world_3d = world
	cam.cull_mask = cull_mask
	var m_per_ui := SPAN_M / MAP_UI
	# UI x grows east (+x), UI y grows south: Godot north is -z, so UI +y = Godot +z
	var c := player + Vector3(offset_ui.x * m_per_ui, 0.0, offset_ui.y * m_per_ui)
	# interiors: start just above the player so ceilings and upper floors are cut away
	var h := 1.7 if interior else 600.0   # player = pelvis: ~2.7 m above the floor, under most ceilings
	cam.near = 0.05
	cam.far = h + (60.0 if interior else 1500.0)
	cam.global_transform = Transform3D(Basis.looking_at(Vector3.DOWN, Vector3.FORWARD), Vector3(c.x, player.y + h, c.z))
	render_target_update_mode = SubViewport.UPDATE_ONCE

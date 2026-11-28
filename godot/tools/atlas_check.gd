extends SceneTree
func _init() -> void:
	var nif := NifLoader.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	var ui := TileUI.new(nif)
	ui._load_atlases()
	for k in ["solid.dds", "Interface/Shared/Line/fade_to_top.dds", "Interface/HUD/glow_hp_bar.dds", "Interface/Main/main_title.dds"]:
		var e := ui._atlas_entry(k)
		print(k, " -> ", e, "  atlas tex ok: ", nif.get_texture(e[0]) != null if not e.is_empty() else "-")
	var ks := TileUI._atlas.keys()
	for k in ks.slice(0, 5): print("  key ", k)
	ui.free()
	quit()

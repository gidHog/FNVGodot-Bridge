class_name FNVFileSystem
extends RefCounted
## Resolves game asset paths the same way the game does, plus a Godot override layer.
##
## Priority (highest first):
##   1. Godot overrides   res://overrides/<path>   (your replacements; also .png/.tres variants)
##   2. Loose files       <Data>/<path>             (mods installed as loose files)
##   3. BSAs, last loaded wins: plugin BSAs in load order, then sArchiveList

var data_dir: String
var archives: Array[BSAArchive] = []  # highest priority first
var override_dir := "res://overrides"

const DEFAULT_ARCHIVES := [
	"Fallout - Textures.bsa", "Fallout - Textures2.bsa", "Fallout - Meshes.bsa",
	"Fallout - Voices1.bsa", "Fallout - Sound.bsa", "Fallout - Misc.bsa",
]
const BASE_PLUGINS := [
	"FalloutNV.esm", "DeadMoney.esm", "HonestHearts.esm", "OldWorldBlues.esm",
	"LonesomeRoad.esm", "GunRunnersArsenal.esm", "ClassicPack.esm", "MercenaryPack.esm",
	"TribalPack.esm", "CaravanPack.esm",
]


func _init(p_data_dir: String) -> void:
	data_dir = p_data_dir.replace("\\", "/").trim_suffix("/")
	_mount_archives()


static func normalize(p: String) -> String:
	var s := p.strip_edges().to_lower().replace("/", "\\")
	while s.begins_with("\\"):
		s = s.substr(1)
	if s.begins_with("data\\"):
		s = s.substr(5)
	return s


func _load_order() -> PackedStringArray:
	var order := PackedStringArray()
	for p in BASE_PLUGINS:
		if FileAccess.file_exists(data_dir + "/" + p):
			order.append(p)
	var plugins_txt := OS.get_environment("LOCALAPPDATA") + "/FalloutNV/plugins.txt"
	if FileAccess.file_exists(plugins_txt):
		for line in FileAccess.get_file_as_string(plugins_txt).split("\n"):
			var l := line.strip_edges()
			if l.is_empty() or l.begins_with("#"):
				continue
			l = l.trim_prefix("*")
			if not order.has(l):
				order.append(l)
	return order


func _mount_archives() -> void:
	var mounted := PackedStringArray()  # lowest priority first
	for a in DEFAULT_ARCHIVES:
		if FileAccess.file_exists(data_dir + "/" + a):
			mounted.append(a)
	var all_bsas := PackedStringArray()
	for f in DirAccess.get_files_at(data_dir):
		if f.to_lower().ends_with(".bsa"):
			all_bsas.append(f)
	# The game also loads "<Plugin>.bsa" and "<Plugin> - *.bsa" for every active plugin.
	for plugin in _load_order():
		var stem := plugin.get_basename().to_lower()
		for b in all_bsas:
			var bl := b.to_lower()
			if (bl == stem + ".bsa" or bl.begins_with(stem + " - ")) and not mounted.has(b):
				mounted.append(b)
	for i in range(mounted.size() - 1, -1, -1):
		var arc := BSAArchive.open(data_dir + "/" + mounted[i])
		if arc:
			archives.append(arc)
	print("[vfs] mounted %d archives: %s" % [archives.size(), ", ".join(mounted)])


func _find_override(p: String) -> String:
	var rel := p.replace("\\", "/")
	var base := override_dir + "/" + rel
	if ResourceLoader.exists(base) or FileAccess.file_exists(base):
		return base
	return ""


## Path of a Godot-side replacement for an asset, e.g. textures/x.dds -> res://overrides/textures/x.png
func find_override_variant(p: String, extensions: PackedStringArray) -> String:
	var rel := normalize(p).replace("\\", "/")
	var stem := override_dir + "/" + rel.get_basename()
	for ext in extensions:
		var cand := stem + "." + ext
		if ResourceLoader.exists(cand) or FileAccess.file_exists(cand):
			return cand
	return ""


func exists(p: String) -> bool:
	var n := normalize(p)
	if FileAccess.file_exists(data_dir + "/" + n.replace("\\", "/")):
		return true
	for a in archives:
		if a.has(n):
			return true
	return false


func read(p: String) -> PackedByteArray:
	var n := normalize(p)
	var ov := _find_override(n)
	if ov != "":
		return FileAccess.get_file_as_bytes(ov)
	var loose := data_dir + "/" + n.replace("\\", "/")
	if FileAccess.file_exists(loose):
		return FileAccess.get_file_as_bytes(loose)
	for a in archives:
		if a.has(n):
			return a.read(n)
	return PackedByteArray()

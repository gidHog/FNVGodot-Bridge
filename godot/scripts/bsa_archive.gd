class_name BSAArchive
extends RefCounted
## Reader for Fallout 3 / New Vegas BSA archives (version 104).
## Builds a path -> (offset, size, compressed) index; reads entries on demand.

const FLAG_DIR_NAMES := 0x1
const FLAG_FILE_NAMES := 0x2
const FLAG_COMPRESSED := 0x4
const FLAG_EMBED_NAMES := 0x100

var path: String
var _file: FileAccess
var _flags := 0
## normalized lowercase path ("meshes\\foo\\bar.nif") -> PackedInt64Array [offset, size, compressed]
var entries := {}


static func open(p: String) -> BSAArchive:
	var a := BSAArchive.new()
	a.path = p
	a._file = FileAccess.open(p, FileAccess.READ)
	if a._file == null or not a._read_index():
		push_warning("BSA: cannot read %s" % p)
		return null
	return a


func _read_index() -> bool:
	var f := _file
	if f.get_buffer(4).get_string_from_ascii() != "BSA":
		return false
	var version := f.get_32()
	if version != 104 and version != 103:
		push_warning("BSA %s: unsupported version %d" % [path, version])
		return false
	var folder_rec_off := f.get_32()
	_flags = f.get_32()
	var folder_count := f.get_32()
	var file_count := f.get_32()
	var _total_folder_name_len := f.get_32()
	var total_file_name_len := f.get_32()
	f.seek(folder_rec_off)
	var folder_counts := PackedInt32Array()
	folder_counts.resize(folder_count)
	for i in folder_count:
		f.get_64()  # hash
		folder_counts[i] = f.get_32()
		f.get_32()  # offset
	# folder blocks: name + file records
	var folder_names := PackedStringArray()
	var recs := []  # [folder_index, size, offset]
	for i in folder_count:
		var fname := ""
		if _flags & FLAG_DIR_NAMES:
			var n := f.get_8()
			fname = f.get_buffer(n).get_string_from_ascii()  # includes trailing NUL
		folder_names.append(fname.to_lower())
		for j in folder_counts[i]:
			f.get_64()  # hash
			var size := f.get_32()
			var offset := f.get_32()
			recs.append([i, size, offset])
	# file name block
	var names := PackedStringArray()
	if _flags & FLAG_FILE_NAMES:
		var blob := f.get_buffer(total_file_name_len)
		var start := 0
		for k in blob.size():
			if names.size() >= file_count:
				break  # some vanilla archives pad the name block with extra NULs
			if blob[k] == 0:
				names.append(blob.slice(start, k).get_string_from_ascii().to_lower())
				start = k + 1
	if names.size() != file_count:
		push_warning("BSA %s: name count mismatch" % path)
		return false
	var default_compressed := (_flags & FLAG_COMPRESSED) != 0
	for k in recs.size():
		var r: Array = recs[k]
		var size: int = r[1]
		var compressed := default_compressed
		if size & 0x40000000:
			compressed = not compressed
		size &= 0x3FFFFFFF
		var full := folder_names[r[0]] + "\\" + names[k]
		entries[full] = PackedInt64Array([r[2], size, 1 if compressed else 0])
	return true


func has(p: String) -> bool:
	return entries.has(p)


func read(p: String) -> PackedByteArray:
	var e: PackedInt64Array = entries.get(p, PackedInt64Array())
	if e.is_empty():
		return PackedByteArray()
	_file.seek(e[0])
	var size := e[1]
	if _flags & FLAG_EMBED_NAMES:
		var n := _file.get_8()
		_file.get_buffer(n)
		size -= n + 1
	if e[2] == 1:
		var original := _file.get_32()
		var data := _file.get_buffer(size - 4)
		return data.decompress(original, FileAccess.COMPRESSION_DEFLATE)
	return _file.get_buffer(size)

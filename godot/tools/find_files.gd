extends SceneTree
## Lists archive entries containing every word given (usage: -- word1 [word2 ...]).
func _init() -> void:
	var words := OS.get_cmdline_user_args()
	var vfs := FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data")
	var n := 0
	for a in vfs.archives:
		for k in a.entries:
			var ok := true
			for w in words: ok = ok and String(k).contains(w.to_lower())
			if ok:
				print(k); n += 1
				if n >= 60: quit(); return
	quit()

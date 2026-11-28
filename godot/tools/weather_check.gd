extends SceneTree
func _init() -> void:
	var esm := EsmIndex.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	esm._build()
	var rainy := 0; var snowy := 0; var thunder := 0
	for id in esm._wthr.keys():
		var w := esm.weather_info(id)
		if w.is_empty(): continue
		if w.rain: rainy += 1
		if w.snow: snowy += 1
		if w.rain and w.thunder > 0.0:
			thunder += 1
			if thunder <= 3: print("  thunder weather %08X %s" % [id, w])
	print("WTHR %d: rainy %d, snowy %d, rainy with thunder %d" % [esm._wthr.size(), rainy, snowy, thunder])
	quit()

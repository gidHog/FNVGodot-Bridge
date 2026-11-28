extends SceneTree
## Which Euler convention matches the game's placement rotations? Compare SCOL member placements
## (ESM) with the member transforms in the SCOL model.
static func rx(a: float) -> Basis: return Basis(Vector3(1, 0, 0), a)
static func ry(a: float) -> Basis: return Basis(Vector3(0, 1, 0), a)
static func rz(a: float) -> Basis: return Basis(Vector3(0, 0, 1), a)
static func to9(b: Basis) -> PackedFloat32Array:   # row-major game matrix
	return PackedFloat32Array([b.x.x, b.y.x, b.z.x, b.x.y, b.y.y, b.z.y, b.x.z, b.y.z, b.z.z])
func _wt(n: Node, root: Node) -> Transform3D:
	var t := Transform3D.IDENTITY
	while n != null and n != root:
		if n is Node3D: t = (n as Node3D).transform * t
		n = n.get_parent()
	return t
func _init() -> void:
	var nif := NifLoader.new(FNVFileSystem.new("C:/Program Files (x86)/Steam/steamapps/common/Fallout New Vegas/Data"))
	var root := nif.instantiate_model("meshes/SCOL/SCOLgsDocHouse02.NIF", true)
	var places := [[Vector3(-1755.0, -56.1, 25.1), Vector3(-0.6398, 1.4732, -2.2318)], [Vector3(-1724.7, -215.6, 25.1), Vector3(-1.6605, 1.1107, 3.0703)]]
	# baked SCOL vertices of the WoodPlanks02NV member (godot space, relative to the SCOL root)
	var baked := PackedVector3Array()
	for mi: MeshInstance3D in root.find_children("*", "MeshInstance3D", true, false):
		if String(mi.name).begins_with("WoodPlanks02NV"):
			var w := _wt(mi, root)
			for v in (mi.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX] as PackedVector3Array): baked.append(w * v)
	var model := nif.instantiate_model("meshes/architecture/wasteland/WoodPlanks02NV.nif", true)
	var local := PackedVector3Array()
	for mi: MeshInstance3D in model.find_children("*", "MeshInstance3D", true, false):
		var w := _wt(mi, model)
		for v in (mi.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX] as PackedVector3Array): local.append(w * v)
	print("baked ", baked.size(), " model ", local.size())
	for p in places:
		var r: Vector3 = p[1]
		var cands := {"Rz(-z)Ry(-y)Rx(-x)": rz(-r.z) * ry(-r.y) * rx(-r.x), "Rx(-x)Ry(-y)Rz(-z)": rx(-r.x) * ry(-r.y) * rz(-r.z),
			"Rz(z)Ry(y)Rx(x)": rz(r.z) * ry(r.y) * rx(r.x), "Rx(x)Ry(y)Rz(z)": rx(r.x) * ry(r.y) * rz(r.z)}
		for k in cands:
			var g := FNVSpace.ni_to_godot(to9(cands[k]), p[0], 1.0)
			var tot := 0.0; var n := 0
			for i in range(0, local.size(), maxi(1, local.size() / 60)):
				var q := g * local[i]
				var best := 1e9
				for bv in baked: best = minf(best, q.distance_squared_to(bv))
				tot += sqrt(best); n += 1
			print("  placement ", p[0], " ", k, " mean dist m ", snappedf(tot / n, 0.0001))
	quit()

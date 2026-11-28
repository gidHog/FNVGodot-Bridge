class_name FNVSpace
extends RefCounted
## Coordinate conversion between Gamebryo (Z-up, game units) and Godot (Y-up, meters).
## Gamebryo (x, y, z) -> Godot (x, z, -y) * UNITS_TO_METERS. This is a proper rotation
## (det = +1), so handedness is preserved and R_godot = C * R_gb * C^T.
##
## Matrix layout: NiMatrix3 is row-major (m[r*3+c]) and v_world = M * v_local, so column i is the
## image of local axis i. (Reading rows instead was tested against the game and turns the world
## upside down.)

const UNITS_TO_METERS := 0.0142875  # 1 game unit = 1.42875 cm (70 units ~ 1 m)


static func point(v: Vector3) -> Vector3:
	return Vector3(v.x, v.z, -v.y) * UNITS_TO_METERS


static func dir(v: Vector3) -> Vector3:
	return Vector3(v.x, v.z, -v.y)


static func _axis(m: PackedFloat32Array, i: int) -> Vector3:
	return Vector3(m[i], m[i + 3], m[i + 6])  # column i of a row-major NiMatrix3


## m: 9 floats of a Gamebryo rotation; t: translation in game units.
static func ni_to_godot(m: PackedFloat32Array, t: Vector3, scale: float) -> Transform3D:
	var ax := dir(_axis(m, 0))   # image of gb +X
	var ay := dir(_axis(m, 1))   # image of gb +Y
	var az := dir(_axis(m, 2))   # image of gb +Z
	# Godot local axes: X = gb X, Y = gb Z, Z = -gb Y
	var b := Basis(ax, az, -ay)
	return Transform3D(b.scaled_local(Vector3.ONE * scale), point(t))


## Gamebryo camera: looks along local +X, up = +Y, right = +Z. Godot camera looks along -Z.
static func camera_to_godot(m: PackedFloat32Array, t: Vector3) -> Transform3D:
	var fwd := dir(_axis(m, 0))
	var up := dir(_axis(m, 1))
	var right := dir(_axis(m, 2))
	return Transform3D(Basis(right, up, -fwd).orthonormalized(), point(t))

extends VehicleBody3D
## A drivable car built from a .glb model. Used for the player and (through
## rival.gd) for the computer racers.
##
## - The model's four Wheel_* parts are moved onto real VehicleWheel3D nodes, so
##   tyres roll, steer and follow the suspension, and always touch the road.
## - Godot's VehicleBody3D drives toward its local +Z axis ("forward").

signal damaged(total: float)

const Sfx := preload("res://scripts/sfx.gd")

const BASE_ENGINE_FORCE := 2300.0      # newtons for a 950 kg car
const BASE_TOP_SPEED := 42.0           # m/s at level 0
const BASE_BRAKE := 38.0
const BASE_GRIP := 2.6
const BASE_SUSPENSION := 38.0
const THROTTLE_RAMP := 1.6             # throttle 0 -> 1 in ~0.6 s: smooth, even pull
const WHEEL_WORDS := ["wheel", "tire", "tyre", "rim", "hub"]
const FRONT_WORDS := ["headlight", "head_light", "headlamp", "front", "grille", "grill", "hood", "bonnet"]
const REAR_WORDS := ["taillight", "tail_light", "rear", "back", "trunk", "boot", "exhaust"]
const PAINT_WORDS := ["paint", "carpaint", "car_paint", "body", "exterior", "lacquer", "shell"]
const NOT_PAINT_WORDS := ["glass", "window", "tyre", "tire", "rubber", "light", "lamp", "chrome", "rim", "interior",
	"seat", "brake", "plate", "mirror", "trim", "leather", "carbon", "grille", "grill", "wheel", "disc", "caliper",
	"logo", "badge", "metal", "steel", "black", "shadow"]

# ---- set these BEFORE add_child() ----
var is_player := true
var model_path := ""
var stats := {"power": 1.0, "top": 1.0, "grip": 1.0, "armor": 1.0, "mass": 950.0, "com_y": -0.15}
var target_length := 4.4                # the model is scaled to this length (metres)
var find_words: Array = []              # words to look for in file names if the exact path is wrong
var load_problem := ""                  # set when the model could not be found (shown on screen)
var yaw_override := -1                  # -1 = auto-detect which end is the front; 0 / 180 = force

# ---- live state ----
var damage: float = 0.0                # 0 .. 100 percent
var throttle_input: float = 0.0        # 0 .. 1 (set by main / AI)
var steer_input: float = 0.0           # -1 (left) .. 1 (right)
var brake_input: float = 0.0           # 0 .. 1
var handbrake_input: bool = false
var calibrated := false

var _throttle: float = 0.0
var _engine_mult := 1.0
var _top_speed := BASE_TOP_SPEED
var _brake_force := BASE_BRAKE
var _mass_k := 1.0
var _wheels: Array[VehicleWheel3D] = []
var _prev_velocity := Vector3.ZERO
var _smoke: CPUParticles3D
var _paint := Color(0.05, 0.55, 0.35)
var _visual_root: Node3D
var _model: Node3D
var _fit_root: Node3D
var _paint_original := true
var _model_wheel_cy := 0.33            # wheel-centre height in model space
var _wheel_radius := 0.33
var _body_aabb := AABB(Vector3(-0.9, 0.3, -2.0), Vector3(1.8, 1.2, 4.0))
var _col_nodes: Array = []             # [CollisionShape3D, model-space y]
var _paint_mats: Array = []            # [material, 0 main / 1 secondary, original colour, original texture]
var _calm_frames := 0
var _dent_sign := 1.0

# audio
var _engine_snd: Node
var _crash_snd: Node
var _squeal_snd: AudioStreamPlayer
var _pitch := 1.2
var _squeal_level := 0.0


func configure(info: Dictionary) -> void:
	model_path = str(info.get("path", model_path))
	target_length = float(info.get("length", target_length))
	yaw_override = int(info.get("yaw", yaw_override))
	find_words = info.get("find", find_words)
	for k in stats.keys():
		if info.has(k):
			stats[k] = float(info[k])


func _ready() -> void:
	mass = float(stats["mass"])
	_mass_k = mass / 950.0
	center_of_mass_mode = RigidBody3D.CENTER_OF_MASS_MODE_CUSTOM
	center_of_mass = Vector3(0, float(stats["com_y"]), 0)
	contact_monitor = true
	max_contacts_reported = 8
	linear_damp = 0.05
	angular_damp = 0.6
	_dent_sign = 1.0 if (get_instance_id() % 2 == 0) else -1.0
	_build_from_model()
	_build_smoke()
	_setup_audio()
	body_entered.connect(_on_body_entered)
	apply_upgrades()


# ---------------------------------------------------------------- building --
## transform of [node] relative to [ancestor] (using local transforms only)
func _rel_xform(node: Node3D, ancestor: Node) -> Transform3D:
	var xf := Transform3D.IDENTITY
	var p: Node = node
	while p != null and p != ancestor:
		if p is Node3D:
			xf = (p as Node3D).transform * xf
		p = p.get_parent()
	return xf


## where a mesh sits in the visual (car) coordinate space
func _vis_aabb(mi: MeshInstance3D) -> AABB:
	return _fit_root.transform * _rel_xform(mi, _fit_root) * mi.mesh.get_aabb()


func _all_meshes(node: Node, out: Array) -> void:
	if node is MeshInstance3D and (node as MeshInstance3D).mesh != null:
		out.append(node)
	for c in node.get_children():
		_all_meshes(c, out)


func _meshes_bounds(meshes: Array) -> AABB:
	var combined := AABB()
	var first := true
	for mi in meshes:
		var ab := _vis_aabb(mi)
		combined = ab if first else combined.merge(ab)
		first = false
	return combined


func _name_has(text: String, words: Array) -> bool:
	for w in words:
		if text.contains(w):
			return true
	return false


func _node_label(mi: MeshInstance3D) -> String:
	var t := mi.name.to_lower()
	if mi.get_parent() != null:
		t += " " + str(mi.get_parent().name).to_lower()
	for i in mi.mesh.get_surface_count():
		var m := mi.get_active_material(i)
		if m != null:
			t += " " + m.resource_name.to_lower()
	return t


func _bounds(node: Node3D, parent_xf: Transform3D) -> AABB:
	var combined := AABB()
	var found := false
	var xf := parent_xf * node.transform
	if node is MeshInstance3D and (node as MeshInstance3D).mesh != null:
		combined = xf * (node as MeshInstance3D).mesh.get_aabb()
		found = true
	for child in node.get_children():
		if child is Node3D:
			var b := _bounds(child, xf)
			if b.size.length() > 0.001:
				combined = combined.merge(b) if found else b
				found = true
	return combined if found else AABB()


## Finds the model file. First the exact path; if that is wrong, any .glb/.gltf
## anywhere in the project whose file name contains one of the words in [find_words].
func _resolve_model_path() -> String:
	if model_path != "" and ResourceLoader.exists(model_path):
		return model_path
	if not find_words.is_empty():
		var hit := _search_models("res://", find_words)
		if hit != "":
			return hit
	return ""


func _search_models(dir: String, words: Array) -> String:
	for f in DirAccess.get_files_at(dir):
		var low := f.to_lower()
		if low.ends_with(".import"):
			low = low.trim_suffix(".import")
		if low.ends_with(".remap"):
			low = low.trim_suffix(".remap")
		if not (low.ends_with(".glb") or low.ends_with(".gltf")):
			continue
		for w in words:
			if low.contains(str(w).to_lower()):
				var clean := f.trim_suffix(".import").trim_suffix(".remap")
				return dir.path_join(clean)
	for d in DirAccess.get_directories_at(dir):
		if d.begins_with(".") or d == "addons":
			continue
		var r := _search_models(dir.path_join(d), words)
		if r != "":
			return r
	return ""


## Works with almost any car .glb: it turns the car to face +Z, scales it to
## [target_length] metres, sits it on the ground and finds the four wheels.
func _build_from_model() -> void:
	_visual_root = Node3D.new()
	_visual_root.name = "Visual"
	add_child(_visual_root)
	_fit_root = Node3D.new()
	_fit_root.name = "Fit"
	_visual_root.add_child(_fit_root)

	var wanted := model_path
	var found := _resolve_model_path()
	var packed := ResourceLoader.load(found) as PackedScene if found != "" else null
	_model = packed.instantiate() as Node3D if packed != null else null
	if _model == null:
		load_problem = "Car model not found: " + wanted
	var meshes: Array = []
	if _model != null:
		_fit_root.add_child(_model)
		_all_meshes(_model, meshes)
	if _model == null or meshes.is_empty():
		push_warning("Car model missing or empty: " + model_path + " - using a plain box.")
		if _model != null:
			_model.queue_free()
			_model = null
		_build_plain_box()
		return

	# 1) long axis -> Z
	var raw := _meshes_bounds(meshes)
	var yaw := 0.0
	if raw.size.x > raw.size.z * 1.15:
		yaw = -90.0
	_fit_root.rotation.y = deg_to_rad(yaw)
	# 2) which end is the front?
	var b1 := _meshes_bounds(meshes)
	var flip := false
	if yaw_override >= 0:
		flip = yaw_override == 180
	else:
		flip = _detect_reversed(meshes, b1)
	if flip:
		_fit_root.rotation.y += PI
	# 3) scale to the requested length and put it on the ground, centred
	var b2 := _meshes_bounds(meshes)
	var k := target_length / maxf(b2.size.z, 0.01)
	_fit_root.scale = Vector3.ONE * k
	var b3 := _meshes_bounds(meshes)
	_fit_root.position = Vector3(-b3.get_center().x, -b3.position.y, -b3.get_center().z)
	var full := _meshes_bounds(meshes)

	# 4) wheels
	var quads := _find_wheels(meshes, full)
	if quads.size() == 4:
		_attach_wheels(quads)
	else:
		_rigid_wheels(full)

	# 5) body shape and paint
	_body_aabb = _bounds(_fit_root, Transform3D.IDENTITY)
	if _wheels_are_real:
		_visual_root.position.y = -0.09 - _model_wheel_cy      # refined once the car settles
	else:
		_visual_root.position.y = -0.09 - _model_wheel_cy
	_make_collision_from_body()
	var left: Array = []
	_all_meshes(_fit_root, left)
	_collect_paint_materials(left)


var _wheels_are_real := false


## Returns false = "looks normal", true = "the front is at -Z, turn it round"
func _detect_reversed(meshes: Array, b: AABB) -> bool:
	var fz: Array[float] = []
	var rz: Array[float] = []
	for mi in meshes:
		var label := _node_label(mi)
		var cz := _vis_aabb(mi).get_center().z
		if _name_has(label, FRONT_WORDS):
			fz.append(cz)
		elif _name_has(label, REAR_WORDS):
			rz.append(cz)
	var mid := b.get_center().z
	if not fz.is_empty() and not rz.is_empty():
		var mf := 0.0
		for v in fz:
			mf += v / float(fz.size())
		var mr := 0.0
		for v in rz:
			mr += v / float(rz.size())
		return (mf - mr) < -0.3
	if not fz.is_empty():
		var mf2 := 0.0
		for v in fz:
			mf2 += v / float(fz.size())
		return mf2 < mid - 0.3
	if not rz.is_empty():
		var mr2 := 0.0
		for v in rz:
			mr2 += v / float(rz.size())
		return mr2 > mid + 0.3
	return false


## Look for the four wheels: separate round parts near the ground at the corners,
## or parts named wheel/tyre/rim. Returns [{"parts": [MeshInstance3D], "centre": Vector3, "radius": float}] x4
func _find_wheels(meshes: Array, full: AABB) -> Array:
	var buckets := {}          # (sx, sz) -> Array of [mi, aabb]
	for mi in meshes:
		var m := mi as MeshInstance3D
		if m.skin != null or m.skeleton != NodePath(""):
			continue
		var ab := _vis_aabb(m)
		var d := maxf(ab.size.y, ab.size.z)
		if d > 1.2 or d < 0.2 or ab.size.x > 0.65:
			continue
		var c := ab.get_center()
		if absf(c.x) < 0.30 * full.size.x or absf(c.z) < 0.12 * full.size.z:
			continue
		if ab.position.y > 0.5:
			continue
		var roundish := minf(ab.size.y, ab.size.z) / maxf(ab.size.y, ab.size.z) >= 0.7
		if not (roundish or _name_has(_node_label(m), WHEEL_WORDS)):
			continue
		var key := Vector2i(1 if c.x > 0.0 else 0, 1 if c.z > 0.0 else 0)
		if not buckets.has(key):
			buckets[key] = []
		buckets[key].append([m, ab])
	if buckets.size() < 4:
		return []
	var result: Array = []
	for key in buckets.keys():
		var parts: Array = []
		var best: AABB = buckets[key][0][1]
		for entry in buckets[key]:
			parts.append(entry[0])
			var ab: AABB = entry[1]
			if maxf(ab.size.y, ab.size.z) > maxf(best.size.y, best.size.z):
				best = ab
		result.append({"parts": parts, "centre": best.get_center(), "radius": maxf(best.size.y, best.size.z) * 0.5})
	# anything else that sits inside a wheel (rims, brake discs, bolts) belongs to that wheel
	for mi in meshes:
		var m := mi as MeshInstance3D
		if m.skin != null or m.skeleton != NodePath(""):
			continue
		var already := false
		for q in result:
			if (q["parts"] as Array).has(m):
				already = true
		if already:
			continue
		var ab := _vis_aabb(m)
		var c := ab.get_center()
		for q in result:
			var hub: Vector3 = q["centre"]
			var rad: float = q["radius"]
			if absf(c.x - hub.x) < 0.30 and Vector2(c.y - hub.y, c.z - hub.z).length() < rad * 0.95 \
					and maxf(ab.size.y, ab.size.z) <= rad * 2.2:
				(q["parts"] as Array).append(m)
				break
	return result


func _attach_wheels(quads: Array) -> void:
	_model_wheel_cy = 0.0
	_wheel_radius = 0.0
	for q in quads:
		var c: Vector3 = q["centre"]
		_model_wheel_cy += c.y * 0.25
		_wheel_radius += float(q["radius"]) * 0.25
	for q in quads:
		var c: Vector3 = q["centre"]
		# NB: a VehicleWheel3D remembers where it was when it entered the scene,
		# so it must be created at its final spot (y = 0 = the suspension top).
		var vw := VehicleWheel3D.new()
		vw.name = "VW_%d" % _wheels.size()
		vw.position = Vector3(c.x, 0.0, c.z)
		vw.wheel_radius = _wheel_radius
		_tune_wheel(vw)
		vw.use_as_steering = c.z > 0.0
		vw.use_as_traction = true      # all-wheel drive: strong, simple, easy to control
		add_child(vw)
		_wheels.append(vw)
		for part in q["parts"]:
			var node := part as Node3D
			var t_part: Transform3D = _fit_root.transform * _rel_xform(node, _fit_root)
			node.get_parent().remove_child(node)
			vw.add_child(node)
			# the wheel centre is the wheel node's origin
			node.transform = Transform3D(Basis.IDENTITY, -c) * t_part
	_wheels_are_real = true


func _tune_wheel(vw: VehicleWheel3D) -> void:
	# short, stiff, well-damped suspension: the wheels stay put on the body
	vw.wheel_rest_length = 0.14
	vw.suspension_travel = 0.16
	vw.suspension_max_force = 11000.0 * _mass_k
	vw.damping_compression = 1.0
	vw.damping_relaxation = 1.15


## No separable wheels found: the car is one solid piece (wheels will not spin).
func _rigid_wheels(full: AABB) -> void:
	_model_wheel_cy = 0.33
	_wheel_radius = 0.33
	var hx := full.size.x * 0.40
	var hz := full.size.z * 0.30
	for sx in [-1.0, 1.0]:
		for sz in [-1.0, 1.0]:
			var vw := VehicleWheel3D.new()
			vw.position = Vector3(sx * hx, 0.0, sz * hz)
			vw.wheel_radius = _wheel_radius
			_tune_wheel(vw)
			vw.use_as_steering = sz > 0.0
			vw.use_as_traction = true
			add_child(vw)
			_wheels.append(vw)
	_wheels_are_real = false


func _build_plain_box() -> void:
	# Safety net when a model is missing: a simple coloured box car.
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3(1.8, 0.7, 4.2)
	mi.mesh = bm
	var mat := StandardMaterial3D.new()
	mat.albedo_color = _paint
	mi.material_override = mat
	mi.position = Vector3(0, 0.6, 0)
	_visual_root.add_child(mi)
	_paint_mats.append([mat, 0, _paint, null])
	_rigid_wheels(AABB(Vector3(-0.9, 0.25, -2.1), Vector3(1.8, 1.0, 4.2)))
	_body_aabb = AABB(Vector3(-0.9, 0.25, -2.1), Vector3(1.8, 1.0, 4.2))
	_visual_root.position.y = -0.09 - _model_wheel_cy
	_make_collision_from_body()


## Simple boxes that follow the body of the model (cheap and stable).
func _make_collision_from_body() -> void:
	var b := _body_aabb
	var w := b.size.x * 0.94
	var l := b.size.z * 0.96
	var top := b.position.y + b.size.y
	var low_bottom := _model_wheel_cy * 0.85
	var tall := b.size.y > 2.6               # truck with a big cargo box
	var split := low_bottom + (top - low_bottom) * (0.62 if not tall else 0.30)
	_add_hull(Vector3(0, (low_bottom + split) * 0.5, b.get_center().z), Vector3(w, split - low_bottom, l))
	if tall:
		_add_hull(Vector3(0, (split + top) * 0.5, b.get_center().z - l * 0.1), Vector3(w * 0.96, top - split, l * 0.8))
	else:
		_add_hull(Vector3(0, (split + top) * 0.5, b.get_center().z - l * 0.05), Vector3(w * 0.84, top - split, l * 0.5))


func _add_hull(model_center: Vector3, size: Vector3) -> void:
	var col := CollisionShape3D.new()
	var shape := BoxShape3D.new()
	shape.size = Vector3(maxf(size.x, 0.2), maxf(size.y, 0.2), maxf(size.z, 0.2))
	col.shape = shape
	col.position = Vector3(model_center.x, model_center.y + _visual_root.position.y, model_center.z)
	add_child(col)
	_col_nodes.append([col, model_center.y])


## Find the body paint: materials called paint/body/..., otherwise the biggest
## material that is not glass, tyre, chrome, lights, interior...
func _collect_paint_materials(meshes: Array) -> void:
	var named: Array = []
	var others: Array = []
	for mi in meshes:
		var m := mi as MeshInstance3D
		for i in m.mesh.get_surface_count():
			var mat := m.get_active_material(i)
			if not (mat is BaseMaterial3D):
				continue
			var base := mat as BaseMaterial3D
			if base.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED:
				continue
			var nm := mat.resource_name.to_lower()
			var weight := 0
			if m.mesh is ArrayMesh:
				weight = (m.mesh as ArrayMesh).surface_get_array_len(i)
			if _name_has(nm, PAINT_WORDS) and not _name_has(nm, ["glass", "window", "interior", "wheel", "tyre", "tire"]):
				named.append([m, i, base, nm, weight])
			elif not _name_has(nm + " " + m.name.to_lower(), NOT_PAINT_WORDS):
				others.append([m, i, base, nm, weight])
	var chosen: Array = named
	if chosen.is_empty() and not others.is_empty():
		others.sort_custom(func(a, b): return a[4] > b[4])
		var top: BaseMaterial3D = others[0][2]
		for o in others:
			if o[2] == top:
				chosen.append(o)
	var done := {}
	for e in chosen:
		var m: MeshInstance3D = e[0]
		var base: BaseMaterial3D = e[2]
		var copy: BaseMaterial3D
		if done.has(base):
			copy = done[base]
		else:
			copy = base.duplicate() as BaseMaterial3D
			done[base] = copy
			var role := 1 if str(e[3]).contains("paint2") else 0
			_paint_mats.append([copy, role, base.albedo_color, base.albedo_texture])
		m.set_surface_override_material(int(e[1]), copy)


func _build_smoke() -> void:
	_smoke = CPUParticles3D.new()
	_smoke.position = Vector3(0, 0.9, _body_aabb.position.z + _body_aabb.size.z * 0.8)
	_smoke.emitting = false
	_smoke.amount = 40
	_smoke.lifetime = 1.6
	_smoke.direction = Vector3.UP
	_smoke.spread = 25.0
	_smoke.initial_velocity_min = 1.0
	_smoke.initial_velocity_max = 2.5
	_smoke.gravity = Vector3(0, 0.5, 0)
	_smoke.scale_amount_min = 0.5
	_smoke.scale_amount_max = 1.4
	var sm := SphereMesh.new()
	sm.radius = 0.25
	sm.height = 0.5
	sm.radial_segments = 8
	sm.rings = 4
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.25, 0.25, 0.25, 0.6)
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	sm.material = mat
	_smoke.mesh = sm
	add_child(_smoke)


# ------------------------------------------------------------------- audio --
var audio_on := false


## Sounds start only when the game says so (after loading), not while it builds.
func start_audio() -> void:
	audio_on = true
	if _engine_snd != null:
		_engine_snd.play()
	if _squeal_snd != null:
		_squeal_snd.play()


func _setup_audio() -> void:
	if is_player:
		var e := AudioStreamPlayer.new()
		e.stream = Sfx.engine()
		e.volume_db = -3.0
		add_child(e)
		_engine_snd = e
		var c := AudioStreamPlayer.new()
		c.stream = Sfx.crash()
		c.volume_db = 0.0
		add_child(c)
		_crash_snd = c
		_squeal_snd = AudioStreamPlayer.new()
		_squeal_snd.stream = Sfx.squeal()
		_squeal_snd.volume_db = -60.0
		add_child(_squeal_snd)
	else:
		var e3 := AudioStreamPlayer3D.new()
		e3.stream = Sfx.engine()
		e3.unit_size = 14.0
		e3.max_distance = 170.0
		e3.volume_db = -4.0
		add_child(e3)
		_engine_snd = e3
		var c3 := AudioStreamPlayer3D.new()
		c3.stream = Sfx.crash()
		c3.unit_size = 18.0
		c3.max_distance = 170.0
		add_child(c3)
		_crash_snd = c3


func _update_audio(delta: float) -> void:
	if _engine_snd == null or not audio_on:
		return
	var kmh := speed_kmh()
	# pretend gearbox: revs climb in each gear, then drop at the next one
	var gear := clampi(int(kmh / 30.0), 0, 5)
	var in_gear := clampf((kmh - float(gear) * 30.0) / 30.0, 0.0, 1.0)
	var rpm := 0.25 + 0.75 * in_gear
	var load_amt := clampf(maxf(_throttle, 0.0), 0.0, 1.0)
	rpm = lerpf(rpm * 0.8, rpm, load_amt)
	var target_pitch := lerpf(1.0, 3.2, rpm)
	_pitch = lerpf(_pitch, target_pitch, clampf(9.0 * delta, 0.0, 1.0))
	var vol := lerpf(0.5, 1.0, load_amt)
	if is_player:
		var master := linear_to_db(maxf(GameData.volume, 0.0001))
		(_engine_snd as AudioStreamPlayer).pitch_scale = _pitch
		(_engine_snd as AudioStreamPlayer).volume_db = master + linear_to_db(vol) + 2.0
		# tyre squeal when sliding sideways or braking hard at speed
		var lateral := absf(linear_velocity.dot(global_transform.basis.x))
		var speed := linear_velocity.length()
		var slip := 0.0
		if speed > 9.0:
			slip = clampf((lateral - 3.0) / 6.0, 0.0, 1.0)
			if brake_input > 0.8 and forward_speed() > 15.0:
				slip = maxf(slip, 0.6)
		_squeal_level = lerpf(_squeal_level, slip, clampf(10.0 * delta, 0.0, 1.0))
		_squeal_snd.volume_db = master + linear_to_db(maxf(_squeal_level, 0.0001)) - 8.0
	else:
		(_engine_snd as AudioStreamPlayer3D).pitch_scale = _pitch
		(_engine_snd as AudioStreamPlayer3D).volume_db = linear_to_db(vol) - 2.0


# ---------------------------------------------------------------- upgrades --
func apply_upgrades() -> void:
	var e: int = GameData.level("engine") if is_player else 0
	var t: int = GameData.level("tires") if is_player else 0
	var s: int = GameData.level("suspension") if is_player else 0
	var b: int = GameData.level("brakes") if is_player else 0
	_set_performance(float(e), float(t), float(s), float(b))
	if is_player:
		set_paint(GameData.paint_color(), GameData.paint_name == "Original")


func _set_performance(e: float, t: float, s: float, b: float) -> void:
	_engine_mult = (1.0 + 0.16 * e) * float(stats["power"]) * _mass_k
	_top_speed = (BASE_TOP_SPEED + 3.0 * e + 1.0 * t) * float(stats["top"])
	_brake_force = (BASE_BRAKE + 8.0 * b) * pow(_mass_k, 0.9)
	var grip := (BASE_GRIP + 0.32 * t + 0.08 * s) * float(stats["grip"])
	var stiff := (BASE_SUSPENSION + 5.0 * s) * pow(_mass_k, 0.9) * 1.6
	for w in _wheels:
		w.wheel_friction_slip = grip
		w.suspension_stiffness = stiff


func set_paint(c: Color, keep_original: bool = false) -> void:
	_paint = c
	_paint_original = keep_original
	_update_look()


func _update_look() -> void:
	var burnt := Color(0.12, 0.08, 0.06)
	var d := clampf(damage / 100.0, 0.0, 1.0)
	for pm in _paint_mats:
		var mat := pm[0] as BaseMaterial3D
		var base: Color
		if _paint_original:
			base = pm[2]
			mat.albedo_texture = pm[3]
		else:
			base = _paint if int(pm[1]) == 0 else _paint.darkened(0.3)
			mat.albedo_texture = null
		mat.albedo_color = base.lerp(burnt, d * 0.8)
	if _visual_root != null:
		# dented, slightly crumpled body
		_visual_root.scale = Vector3(1.0, 1.0 - 0.03 * d, 1.0 - 0.06 * d)
		_visual_root.rotation.z = deg_to_rad(2.5) * d * _dent_sign
	if _smoke != null:
		_smoke.emitting = damage > 55.0


func repair() -> void:
	damage = 0.0
	_update_look()
	damaged.emit(damage)


func repair_cost() -> int:
	return int(damage * GameData.REPAIR_COST_PER_PERCENT)


# ------------------------------------------------------------------ driving --
## height of the car's origin above the road when sitting on its wheels
func rest_height() -> float:
	return _wheel_radius + 0.10


func forward_speed() -> float:
	return linear_velocity.dot(global_transform.basis.z)


func speed_kmh() -> float:
	return linear_velocity.length() * 3.6


## Once the car has settled, measure where the wheels really hang and slide the
## body model so the tyres sit exactly on the road (no floating, no sinking).
func _calibrate_ride_height() -> void:
	var avg := 0.0
	for w in _wheels:
		avg += w.position.y
	avg /= float(_wheels.size())
	var vis_y := avg - _model_wheel_cy
	_visual_root.position.y = vis_y
	for c in _col_nodes:
		(c[0] as CollisionShape3D).position.y = float(c[1]) + vis_y
	calibrated = true


func _physics_process(delta: float) -> void:
	var fwd_speed := forward_speed()
	var speed := linear_velocity.length()

	if not calibrated:
		var all_down := true
		for w in _wheels:
			if not w.is_in_contact():
				all_down = false
		if all_down and speed < 0.8:
			_calm_frames += 1
		else:
			_calm_frames = 0
		if _calm_frames >= 20:
			_calibrate_ride_height()

	# Damage weakens the car: up to -45% power at 100% damage.
	var health_factor := 1.0 - 0.45 * clampf(damage / 100.0, 0.0, 1.0)

	# Smooth throttle ramp -> steady, uniform acceleration.
	var target_throttle := clampf(throttle_input, 0.0, 1.0)
	_throttle = move_toward(_throttle, target_throttle, THROTTLE_RAMP * delta)

	var engine := 0.0
	var braking := brake_input * _brake_force

	if throttle_input > 0.05:
		var limit := _top_speed * health_factor
		var fade := clampf((limit - fwd_speed) / (limit * 0.15), 0.0, 1.0)
		engine = BASE_ENGINE_FORCE * _engine_mult * health_factor * _throttle * fade
	if brake_input > 0.05:
		if fwd_speed < 1.0:
			# stopped (or rolling back): the brake pedal becomes reverse
			braking = 0.0
			engine = -BASE_ENGINE_FORCE * _mass_k * 0.45 * health_factor * brake_input
			if fwd_speed < -9.0:
				engine = 0.0
	if handbrake_input:
		braking = maxf(braking, _brake_force * 0.6)
		engine = 0.0

	engine_force = engine
	brake = braking

	# Steering gets gentler at speed so the car stays stable.
	var max_angle := lerpf(0.5, 0.1, clampf(speed / 40.0, 0.0, 1.0))
	steering = move_toward(steering, -steer_input * max_angle, 2.6 * delta)

	# Downforce: the faster you go, the more the car sticks to the road.
	var stab := 1.0
	if is_player:
		stab += 0.12 * GameData.level("suspension") + 0.08 * GameData.level("tires")
	apply_central_force(Vector3.DOWN * speed * speed * 0.9 * stab * _mass_k)

	_update_audio(delta)
	_prev_velocity = linear_velocity


# --------------------------------------------------------------- collisions --
func _on_body_entered(_body: Node) -> void:
	var dv := (_prev_velocity - linear_velocity).length()
	if dv < 2.0:
		return
	var hit := clampf((dv - 2.0) * 2.4, 0.0, 45.0) * float(stats["armor"])
	damage = clampf(damage + hit, 0.0, 100.0)
	_update_look()
	damaged.emit(damage)
	if _crash_snd != null:
		var k := clampf(dv / 14.0, 0.15, 1.0)
		if _crash_snd is AudioStreamPlayer:
			(_crash_snd as AudioStreamPlayer).volume_db = linear_to_db(k) + linear_to_db(maxf(GameData.volume, 0.0001)) + 3.0
			(_crash_snd as AudioStreamPlayer).pitch_scale = randf_range(0.9, 1.1)
			(_crash_snd as AudioStreamPlayer).play()
		else:
			(_crash_snd as AudioStreamPlayer3D).volume_db = linear_to_db(k)
			(_crash_snd as AudioStreamPlayer3D).pitch_scale = randf_range(0.9, 1.1)
			(_crash_snd as AudioStreamPlayer3D).play()

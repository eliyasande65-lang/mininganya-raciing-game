extends VehicleBody3D
## The player's car. Everything (body, wheels, lights) is built in code so
## there are no scenes to assemble by hand.
##
## Godot's VehicleBody3D drives toward its local +Z axis ("forward").

signal damaged(total: float)

# ---- Base stats (upgrades increase these) ----
const BASE_ENGINE_FORCE := 2300.0      # newtons, total
const BASE_TOP_SPEED := 42.0           # m/s (about 150 km/h) at level 0
const BASE_BRAKE := 38.0
const BASE_GRIP := 2.6
const BASE_SUSPENSION := 38.0
const THROTTLE_RAMP := 1.6             # throttle goes 0 -> 1 in ~0.6 s: smooth, even pull

var damage: float = 0.0                # 0 .. 100 percent
var throttle_input: float = 0.0        # -1 .. 1 (set by main)
var steer_input: float = 0.0           # -1 (left) .. 1 (right)
var brake_input: float = 0.0           # 0 .. 1
var handbrake_input: bool = false

var _throttle: float = 0.0
var _engine_mult := 1.0
var _top_speed := BASE_TOP_SPEED
var _brake_force := BASE_BRAKE
var _body_mat: StandardMaterial3D
var _wheels: Array[VehicleWheel3D] = []
var _prev_velocity := Vector3.ZERO
var _smoke: CPUParticles3D
var _paint := Color(0.05, 0.55, 0.35)


func _ready() -> void:
	mass = 950.0
	center_of_mass_mode = RigidBody3D.CENTER_OF_MASS_MODE_CUSTOM
	center_of_mass = Vector3(0, -0.15, 0)
	contact_monitor = true
	max_contacts_reported = 8
	linear_damp = 0.05
	angular_damp = 0.6
	_build_body()
	_build_wheels()
	_build_smoke()
	body_entered.connect(_on_body_entered)
	apply_upgrades()


# ---------------------------------------------------------------- building --
func _box(size: Vector3, pos: Vector3, mat: Material, parent: Node = self) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = size
	mi.mesh = bm
	mi.position = pos
	mi.material_override = mat
	parent.add_child(mi)
	return mi


func _build_body() -> void:
	_body_mat = StandardMaterial3D.new()
	_body_mat.albedo_color = _paint
	_body_mat.metallic = 0.6
	_body_mat.roughness = 0.3

	var glass := StandardMaterial3D.new()
	glass.albedo_color = Color(0.08, 0.12, 0.18)
	glass.metallic = 0.9
	glass.roughness = 0.1

	var rear_light := StandardMaterial3D.new()
	rear_light.albedo_color = Color(1, 0.05, 0.05)
	rear_light.emission_enabled = true
	rear_light.emission = Color(1, 0, 0)
	rear_light.emission_energy_multiplier = 2.0

	var head_light := StandardMaterial3D.new()
	head_light.albedo_color = Color(1, 1, 0.8)
	head_light.emission_enabled = true
	head_light.emission = Color(1, 0.95, 0.7)
	head_light.emission_energy_multiplier = 2.5

	# lower body, cabin, hood stripe
	_box(Vector3(1.8, 0.55, 4.2), Vector3(0, 0.35, 0), _body_mat)
	_box(Vector3(1.55, 0.5, 2.0), Vector3(0, 0.88, -0.35), glass)
	_box(Vector3(1.5, 0.08, 1.9), Vector3(0, 1.14, -0.35), _body_mat)
	# lights (front is +Z)
	_box(Vector3(0.4, 0.15, 0.08), Vector3(-0.65, 0.45, 2.12), head_light)
	_box(Vector3(0.4, 0.15, 0.08), Vector3(0.65, 0.45, 2.12), head_light)
	_box(Vector3(0.4, 0.15, 0.08), Vector3(-0.65, 0.5, -2.12), rear_light)
	_box(Vector3(0.4, 0.15, 0.08), Vector3(0.65, 0.5, -2.12), rear_light)

	# Extra bodywork details make the simple collision car read more like a road car.
	var windshield := _box(Vector3(1.28, 0.045, 0.62), Vector3(0, 0.83, 0.52), glass)
	windshield.rotation.x = -0.48
	var rear_glass := _box(Vector3(1.24, 0.045, 0.52), Vector3(0, 0.82, -1.15), glass)
	rear_glass.rotation.x = 0.48
	for side in [-1.0, 1.0]:
		var side_window := _box(Vector3(0.045, 0.28, 1.1), Vector3(side * 0.785, 0.9, -0.38), glass)
		var mirror := MeshInstance3D.new()
		var mirror_mesh := SphereMesh.new()
		mirror_mesh.radius = 0.16
		mirror_mesh.height = 0.2
		mirror.mesh = mirror_mesh
		mirror.material_override = _body_mat
		mirror.scale = Vector3(0.8, 0.65, 1.0)
		mirror.position = Vector3(side * 1.0, 0.78, 0.55)
		add_child(mirror)
		_box(Vector3(0.12, 0.18, 2.7), Vector3(side * 0.88, 0.15, 0), _body_mat)
	# Front grille, lower bumper and rear diffuser.
	var grille_mat := StandardMaterial3D.new()
	grille_mat.albedo_color = Color(0.018, 0.025, 0.03)
	grille_mat.roughness = 0.7
	_box(Vector3(0.78, 0.2, 0.06), Vector3(0, 0.29, 2.14), grille_mat)
	_box(Vector3(1.65, 0.16, 0.18), Vector3(0, 0.18, 2.12), _body_mat)
	_box(Vector3(1.6, 0.14, 0.16), Vector3(0, 0.18, -2.12), _body_mat)
	# A low rear lip and brake-light strip.
	_box(Vector3(1.72, 0.1, 0.24), Vector3(0, 0.72, -1.95), _body_mat)
	_box(Vector3(1.0, 0.055, 0.04), Vector3(0, 0.57, -2.17), rear_light)

	var col := CollisionShape3D.new()
	var shape := BoxShape3D.new()
	shape.size = Vector3(1.8, 0.55, 4.2)
	col.shape = shape
	col.position = Vector3(0, 0.35, 0)
	add_child(col)
	var col2 := CollisionShape3D.new()
	var shape2 := BoxShape3D.new()
	shape2.size = Vector3(1.5, 0.55, 2.0)
	col2.shape = shape2
	col2.position = Vector3(0, 0.9, -0.35)
	add_child(col2)


func _build_wheels() -> void:
	var tyre_mat := StandardMaterial3D.new()
	tyre_mat.albedo_color = Color(0.05, 0.05, 0.05)
	tyre_mat.roughness = 0.9
	var rim_mat := StandardMaterial3D.new()
	rim_mat.albedo_color = Color(0.75, 0.75, 0.8)
	rim_mat.metallic = 0.9
	rim_mat.roughness = 0.25

	var spots := [
		Vector3(-0.92, 0.0, 1.35), Vector3(0.92, 0.0, 1.35),     # front
		Vector3(-0.92, 0.0, -1.35), Vector3(0.92, 0.0, -1.35),   # rear
	]
	for i in spots.size():
		var w := VehicleWheel3D.new()
		w.position = spots[i]
		w.wheel_radius = 0.38
		w.wheel_rest_length = 0.2
		w.suspension_travel = 0.3
		w.suspension_max_force = 9000.0
		w.damping_compression = 0.85
		w.damping_relaxation = 1.0
		w.use_as_steering = i < 2
		w.use_as_traction = true      # all-wheel drive: strong, simple, easy to control
		add_child(w)
		_wheels.append(w)

		var tyre := MeshInstance3D.new()
		var cm := CylinderMesh.new()
		cm.top_radius = 0.38
		cm.bottom_radius = 0.38
		cm.height = 0.3
		tyre.mesh = cm
		tyre.material_override = tyre_mat
		tyre.rotation_degrees = Vector3(0, 0, 90)
		w.add_child(tyre)

		var rim := MeshInstance3D.new()
		var rm := CylinderMesh.new()
		rm.top_radius = 0.22
		rm.bottom_radius = 0.22
		rm.height = 0.32
		rim.mesh = rm
		rim.material_override = rim_mat
		rim.rotation_degrees = Vector3(0, 0, 90)
		w.add_child(rim)


func _build_smoke() -> void:
	_smoke = CPUParticles3D.new()
	_smoke.position = Vector3(0, 0.8, 1.6)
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


# ---------------------------------------------------------------- upgrades --
func apply_upgrades() -> void:
	var e: int = GameData.level("engine")
	var t: int = GameData.level("tires")
	var s: int = GameData.level("suspension")
	var b: int = GameData.level("brakes")

	_engine_mult = 1.0 + 0.16 * e
	_top_speed = BASE_TOP_SPEED + 3.0 * e + 1.0 * t
	_brake_force = BASE_BRAKE + 8.0 * b
	var grip := BASE_GRIP + 0.32 * t + 0.08 * s
	var stiff := BASE_SUSPENSION + 5.0 * s
	for i in _wheels.size():
		_wheels[i].wheel_friction_slip = grip
		_wheels[i].suspension_stiffness = stiff
	set_paint(GameData.paint_color())


func set_paint(c: Color) -> void:
	_paint = c
	_update_look()


func _update_look() -> void:
	if _body_mat == null:
		return
	# Damage darkens and "burns" the paint.
	var burnt := Color(0.12, 0.08, 0.06)
	_body_mat.albedo_color = _paint.lerp(burnt, clampf(damage / 100.0, 0.0, 1.0) * 0.8)
	_smoke.emitting = damage > 55.0


func repair() -> void:
	damage = 0.0
	_update_look()
	damaged.emit(damage)


func repair_cost() -> int:
	return int(damage * GameData.REPAIR_COST_PER_PERCENT)


# ------------------------------------------------------------------ driving --
func forward_speed() -> float:
	return linear_velocity.dot(global_transform.basis.z)


func speed_kmh() -> float:
	return linear_velocity.length() * 3.6


func _physics_process(delta: float) -> void:
	var fwd_speed := forward_speed()
	var speed := linear_velocity.length()

	# Damage weakens the car: up to -45% power at 100% damage.
	var health_factor := 1.0 - 0.45 * clampf(damage / 100.0, 0.0, 1.0)

	# Smooth throttle ramp -> steady, uniform acceleration.
	var target_throttle := clampf(throttle_input, 0.0, 1.0)
	_throttle = move_toward(_throttle, target_throttle, THROTTLE_RAMP * delta)

	var engine := 0.0
	var braking := brake_input * _brake_force

	if throttle_input > 0.05:
		# constant push until near top speed, then fade out
		var limit := _top_speed * health_factor
		var fade := clampf((limit - fwd_speed) / (limit * 0.15), 0.0, 1.0)
		engine = BASE_ENGINE_FORCE * _engine_mult * health_factor * _throttle * fade
	if brake_input > 0.05:
		if fwd_speed < 1.0:
			# stopped (or rolling back): the brake pedal becomes reverse
			braking = 0.0
			engine = -BASE_ENGINE_FORCE * 0.45 * health_factor * brake_input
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
	var stability := 1.0 + 0.12 * GameData.level("suspension") + 0.08 * GameData.level("tires")
	apply_central_force(Vector3.DOWN * speed * speed * 0.9 * stability)

	_prev_velocity = linear_velocity


# --------------------------------------------------------------- collisions --
func _on_body_entered(_body: Node) -> void:
	# Impact strength = how suddenly our speed changed in this physics step.
	var dv := (_prev_velocity - linear_velocity).length()
	if dv < 2.0:
		return                      # tiny bumps do nothing
	var hit := clampf((dv - 2.0) * 2.4, 0.0, 45.0)
	damage = clampf(damage + hit, 0.0, 100.0)
	_update_look()
	damaged.emit(damage)

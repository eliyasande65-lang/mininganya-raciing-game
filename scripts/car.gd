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
var _visual_root: Node3D
var _wheels: Array[VehicleWheel3D] = []
var _prev_velocity := Vector3.ZERO
var _smoke: CPUParticles3D
var _paint := Color(0.05, 0.55, 0.35)
var _engine_audio: AudioStreamPlayer
var _audio_playback: AudioStreamGeneratorPlayback
var _audio_phase := 0.0
var _squeal_phase := 0.0
var _audio_rng := RandomNumberGenerator.new()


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
	_build_audio()
	body_entered.connect(_on_body_entered)
	apply_upgrades()


# ------------------------------------------------------------- audio system --
# Procedural audio keeps the APK self-contained: no downloaded sound files.
func _build_audio() -> void:
	_audio_rng.randomize()
	_engine_audio = AudioStreamPlayer.new()
	_engine_audio.name = "EngineAndTireAudio"
	_engine_audio.volume_db = 8.0
	var generator := AudioStreamGenerator.new()
	generator.mix_rate = 22050.0
	generator.buffer_length = 0.18
	_engine_audio.stream = generator
	add_child(_engine_audio)
	_engine_audio.play()
	_audio_playback = _engine_audio.get_stream_playback() as AudioStreamGeneratorPlayback


func _process(_delta: float) -> void:
	if not is_instance_valid(_engine_audio):
		return
	if _audio_playback == null:
		_audio_playback = _engine_audio.get_stream_playback() as AudioStreamGeneratorPlayback
	if _audio_playback == null:
		return

	var frames := _audio_playback.get_frames_available()
	if frames <= 0:
		return
	var buffer := PackedVector2Array()
	buffer.resize(frames)

	var speed := linear_velocity.length()
	var rpm_pitch := 48.0 + clampf(speed, 0.0, 42.0) * 5.2 + _throttle * 125.0
	rpm_pitch += absf(engine_force) / maxf(BASE_ENGINE_FORCE, 1.0) * 38.0
	var phase_step := TAU * rpm_pitch / 22050.0
	var engine_gain := 0.12 + _throttle * 0.22
	var is_squealing := (brake_input > 0.22 or handbrake_input) and speed > 4.0
	var squeal_gain := clampf((speed - 4.0) / 22.0, 0.0, 1.0) * (0.18 if is_squealing else 0.0)
	var squeal_hz := 1050.0 + speed * 9.0 + brake_input * 420.0
	var squeal_step := TAU * squeal_hz / 22050.0

	for i in frames:
		var engine_wave := sin(_audio_phase) + 0.38 * sin(_audio_phase * 2.0) + 0.16 * sin(_audio_phase * 3.0)
		var engine_sample := engine_wave * engine_gain
		var squeal_sample := 0.0
		if squeal_gain > 0.0:
			squeal_sample = (sin(_squeal_phase) + _audio_rng.randf_range(-0.18, 0.18)) * squeal_gain
		var sample := clampf(engine_sample + squeal_sample, -0.95, 0.95)
		buffer[i] = Vector2(sample, sample * 0.96)
		_audio_phase = fposmod(_audio_phase + phase_step, TAU)
		_squeal_phase = fposmod(_squeal_phase + squeal_step, TAU)

	_audio_playback.push_buffer(buffer)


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

	_visual_root = Node3D.new()
	_visual_root.name = "ImportedCarVisual"
	add_child(_visual_root)
	_load_selected_car_model()

	# Keep simple, stable collision hulls independent from the detailed visual.
	var col := CollisionShape3D.new()
	var shape := BoxShape3D.new()
	shape.size = Vector3(2.2, 0.65, 4.8)
	col.shape = shape
	col.position = Vector3(0, 0.35, 0)
	add_child(col)
	var col2 := CollisionShape3D.new()
	var shape2 := BoxShape3D.new()
	shape2.size = Vector3(1.9, 0.65, 2.4)
	col2.shape = shape2
	col2.position = Vector3(0, 0.85, -0.35)
	add_child(col2)


func _load_selected_car_model() -> void:
	var info: Dictionary = GameData.car_info(GameData.selected_car)
	var model_path := str(info.get("path", ""))
	var packed := ResourceLoader.load(model_path) as PackedScene
	if packed == null:
		push_warning("Could not load selected car model: " + model_path + ". Creating visible fallback vehicle.")
		_create_fallback_car_visual()
		return
	var model := packed.instantiate() as Node3D
	if model == null:
		push_warning("Selected car model is not a Node3D: " + model_path + ". Creating visible fallback vehicle.")
		_create_fallback_car_visual()
		return
	model.name = "CarModel"
	# Imported vehicle assets already face this game's local +Z forward axis.
	_visual_root.add_child(model)
	model.visible = true
	_set_car_model_shadows(model)
	_apply_model_paint(model)
	print("PLAYER CAR LOADED: ", model_path)
	var bounds := _measure_model_bounds(model, Transform3D.IDENTITY)
	if bounds.size.length() < 0.01:
		model.queue_free()
		push_warning("Selected car model has no measurable mesh bounds. Creating visible fallback vehicle.")
		_create_fallback_car_visual()
		return
	# Fit by the real vehicle footprint. Do not clamp by imported roof height:
	# some GLBs include roof racks/spoilers which were shrinking the whole car.
	var fit := minf(5.5 / maxf(bounds.size.z, 0.01), 2.45 / maxf(bounds.size.x, 0.01))
	model.scale = Vector3.ONE * fit
	# VehicleWheel3D axles sit at the body origin; drop the visual by the
	# physical wheel radius plus rest length so tyres meet the road.
	model.position.y = -bounds.position.y * fit - 0.58
	print("PLAYER CAR BOUNDS: ", bounds, " FIT: ", fit, " MODEL LOCAL POSITION: ", model.position)


func _create_fallback_car_visual() -> void:
	# Only used if an imported vehicle fails to load; ensures the player is
	# never left driving an invisible physics body.
	var paint := StandardMaterial3D.new()
	paint.albedo_color = _paint
	paint.metallic = 0.55
	paint.roughness = 0.28
	var glass := StandardMaterial3D.new()
	glass.albedo_color = Color(0.035,0.075,0.11)
	glass.metallic = 0.35
	glass.roughness = 0.18
	var tire := StandardMaterial3D.new()
	tire.albedo_color = Color(0.018,0.02,0.025)
	for spec in [
		[Vector3(2.0,0.62,4.25),Vector3(0,0.66,0),paint],
		[Vector3(1.62,0.66,1.8),Vector3(0,1.23,-0.18),glass]
	]:
		var mesh_instance := MeshInstance3D.new()
		var box := BoxMesh.new()
		box.size = spec[0]
		mesh_instance.mesh = box
		mesh_instance.position = spec[1]
		mesh_instance.material_override = spec[2]
		_visual_root.add_child(mesh_instance)
	for x in [-1.02,1.02]:
		for z in [-1.35,1.35]:
			var wheel := MeshInstance3D.new()
			var cylinder := CylinderMesh.new()
			cylinder.top_radius = 0.37
			cylinder.bottom_radius = 0.37
			cylinder.height = 0.28
			wheel.mesh = cylinder
			wheel.position = Vector3(x,0.36,z)
			wheel.rotation.z = PI*0.5
			wheel.material_override = tire
			_visual_root.add_child(wheel)


func _set_car_model_shadows(node: Node) -> void:
	if node is GeometryInstance3D:
		(node as GeometryInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	for child in node.get_children():
		_set_car_model_shadows(child)


func _measure_model_bounds(node: Node3D, parent_xform: Transform3D) -> AABB:
	var combined := AABB()
	var found := false
	var node_xform := parent_xform * node.transform
	if node is MeshInstance3D and node.mesh != null:
		combined = node.mesh.get_aabb() * node_xform
		found = true
	for child in node.get_children():
		if child is Node3D:
			var child_bounds := _measure_model_bounds(child, node_xform)
			if child_bounds.size.length() > 0.001:
				combined = combined.merge(child_bounds) if found else child_bounds
				found = true
	return combined if found else AABB()


func _apply_model_paint(node: Node) -> void:
	if node is MeshInstance3D and node.mesh != null:
		var mesh_instance := node as MeshInstance3D
		for surface in mesh_instance.mesh.get_surface_count():
			var source: Material = mesh_instance.get_surface_override_material(surface)
			if source == null:
				source = mesh_instance.mesh.surface_get_material(surface)
			var surface_name: String = mesh_instance.mesh.surface_get_name(surface).to_lower()
			if source != null:
				surface_name += " " + source.resource_name.to_lower()
			if not surface_name.contains("paint"):
				continue
			if source is StandardMaterial3D:
				var painted := (source as StandardMaterial3D).duplicate() as StandardMaterial3D
				var burnt := Color(0.12, 0.08, 0.06)
				painted.albedo_color = _paint.lerp(burnt, clampf(damage / 100.0, 0.0, 1.0) * 0.8)
				mesh_instance.set_surface_override_material(surface, painted)
	for child in node.get_children():
		_apply_model_paint(child)


func _build_wheels() -> void:
	# VehicleWheel3D nodes provide suspension and traction. The imported GLB
	# supplies the visible tyre/rim geometry, so no duplicate cylinder wheels.
	var spots := [
		Vector3(-0.92, 0.0, 1.35), Vector3(0.92, 0.0, 1.35),
		Vector3(-0.92, 0.0, -1.35), Vector3(0.92, 0.0, -1.35),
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
		w.use_as_traction = true
		add_child(w)
		_wheels.append(w)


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
	if is_instance_valid(_visual_root):
		_apply_model_paint(_visual_root)
	if is_instance_valid(_smoke):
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

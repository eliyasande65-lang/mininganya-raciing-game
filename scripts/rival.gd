extends "res://scripts/car.gd"
## A computer racer. Same car physics and damage as the player, driven by code
## that follows the route, brakes for corners, dodges slower cars and sometimes
## shoves the player when side by side.

var track                      # main.gd (gives us the route)
var racers: Array = []         # every car in the race (for dodging)
var skill := 0.92              # 0..1, how close to the car's limit it drives
var aggression := 0.5          # 0..1, how willing it is to bump you
var level := 1.0               # upgrade-level equivalent (set by main.gd)
var paint_color := Color(0.8, 0.1, 0.1)
var active := false            # false during the countdown

var lane := 0.0                # preferred sideways position on the road
var _lane_now := 0.0
var _t_hint := 0.0
var _stuck := 0.0
var _flipped := 0.0


func reset_ai(t: float) -> void:
	_lane_now = lane
	_t_hint = t
	_stuck = 0.0
	_flipped = 0.0


# Rivals ignore the player's garage; their strength comes from `level`.
func apply_upgrades() -> void:
	_set_performance(level, level * 0.7, level * 0.7, level * 0.5)
	set_paint(paint_color, false)


func _physics_process(delta: float) -> void:
	_drive_ai(delta)
	super._physics_process(delta)


func _drive_ai(delta: float) -> void:
	if not active:
		throttle_input = 0.0
		brake_input = 0.0
		steer_input = 0.0
		handbrake_input = true
		return
	handbrake_input = false

	var p := global_position
	var t_cur: float = track.nearest_t(p, _t_hint)
	_t_hint = t_cur
	var speed := linear_velocity.length()
	var lap_len: float = track.world.lap_length
	var rad_per_m := TAU / lap_len

	_update_lane(delta, t_cur)

	# --- steering (pure pursuit: aim at a point a little way ahead) ---
	var look_m := 9.0 + speed * 0.75
	var target: Vector3 = track.track_pos(t_cur + look_m * rad_per_m, _lane_now)
	var local: Vector3 = global_transform.affine_inverse() * target
	var l2 := maxf(local.length_squared(), 1.0)
	var curv := 2.0 * (-local.x) / l2
	var wanted := atan(2.7 * curv)
	var max_angle := lerpf(0.5, 0.1, clampf(speed / 40.0, 0.0, 1.0))
	steer_input = clampf(wanted / max_angle, -1.0, 1.0)

	# --- speed: as fast as the corner ahead allows ---
	var ahead_m := 40.0 + speed * 1.4
	var kappa := 0.0
	for k in 4:
		kappa = maxf(kappa, track.curvature_at(t_cur + (ahead_m * float(k + 1) / 4.0) * rad_per_m))
	var a_lat := 6.0 + 0.7 * level
	var v_corner := sqrt(a_lat / maxf(kappa, 0.0001))
	var target_speed := minf(_top_speed, v_corner) * skill
	var err := target_speed - speed
	throttle_input = clampf(err / 3.0, 0.0, 1.0)
	brake_input = clampf((-err - 2.0) / 8.0, 0.0, 1.0)

	# --- recover if stuck or flipped ---
	if speed < 1.5:
		_stuck += delta
	else:
		_stuck = 0.0
	if global_transform.basis.y.y < 0.3:
		_flipped += delta
	else:
		_flipped = 0.0
	if _stuck > 3.0 or _flipped > 1.5:
		_stuck = 0.0
		_flipped = 0.0
		track.respawn_on_track(self, _lane_now)


func _update_lane(delta: float, t_cur: float) -> void:
	var desired := lane
	# On the starting grid (low speed) just hold your lane: no weaving.
	if linear_velocity.length() < 12.0:
		_lane_now = move_toward(_lane_now, lane, 3.5 * delta)
		return
	var out: Vector3 = track.road_normal(t_cur)
	var fwd := global_transform.basis.z
	for other in racers:
		if other == self or not is_instance_valid(other):
			continue
		var rel: Vector3 = other.global_position - global_position
		var ahead := rel.dot(fwd)
		var side_out := rel.dot(out)       # >0: other car is on the + side of the road
		# dodge a car just ahead of us
		if ahead > 0.0 and ahead < 14.0 and absf(side_out) < 2.8:
			desired = _lane_now + (-3.2 if side_out > 0.0 else 3.2)
		# shove the player when side by side
		elif other == track.car and absf(ahead) < 2.5 and absf(side_out) > 1.2 and absf(side_out) < 5.0:
			if aggression > 0.55:
				desired = _lane_now + (1.6 if side_out > 0.0 else -1.6) * aggression
	desired = clampf(desired, -4.5, 4.5)
	_lane_now = move_toward(_lane_now, desired, 3.5 * delta)

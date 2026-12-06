extends Node3D
## Sets up the world, the cars, the camera and the race rules.
## Race: line up on the grid, 3-2-1-GO, drive the laps through the glowing
## gates, finish ahead of the computer racers to win KSh.

const CarScript := preload("res://scripts/car.gd")
const RivalScript := preload("res://scripts/rival.gd")
const HudScript := preload("res://scripts/hud.gd")
const WorldScript := preload("res://scripts/world.gd")

const TOTAL_LAPS := 2                 # laps per race (change me!)
const PRIZES := [60000, 35000, 20000, 10000, 5000]   # KSh for 1st..5th place
const RIVAL_CARS := ["police", "suv", "pickup", "suv"]
const RIVAL_COLORS := [Color(0.85, 0.1, 0.1), Color(0.1, 0.3, 0.85), Color(0.95, 0.75, 0.05), Color(0.92, 0.92, 0.92)]
const RIVAL_SKILL := [0.97, 0.94, 0.91, 0.88]
const RIVAL_AGGRESSION := [0.9, 0.6, 0.3, 0.75]
const GATE_FRACTIONS := [0.0, 0.25, 0.5, 0.75]

const GRASS_SHADER := """
shader_type spatial;
render_mode diffuse_burley, specular_schlick_ggx;
varying vec3 world_position;

float hash21(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}
float noise2(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash21(i), hash21(i + vec2(1.0, 0.0)), f.x),
		mix(hash21(i + vec2(0.0, 1.0)), hash21(i + vec2(1.0, 1.0)), f.x), f.y);
}
void vertex() {
	world_position = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}
void fragment() {
	vec2 p = world_position.xz;
	float broad = noise2(p * 0.02);
	float mid = noise2(p * 0.35);
	float fine = noise2(p * 2.4);
	vec3 grass = mix(vec3(0.08, 0.2, 0.05), vec3(0.24, 0.40, 0.09), broad);
	grass = mix(grass, vec3(0.31, 0.43, 0.13), mid * 0.3);
	grass *= 0.84 + fine * 0.3;
	ALBEDO = grass;
	ROUGHNESS = 1.0;
}
"""

const GRASS_TEX_SHADER := """
shader_type spatial;
render_mode diffuse_burley, specular_schlick_ggx;
uniform sampler2D grass_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
varying vec3 world_position;

float hash21(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}
float noise2(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash21(i), hash21(i + vec2(1.0, 0.0)), f.x),
		mix(hash21(i + vec2(0.0, 1.0)), hash21(i + vec2(1.0, 1.0)), f.x), f.y);
}
void vertex() {
	world_position = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}
void fragment() {
	vec2 p = world_position.xz;
	vec3 a = texture(grass_tex, p * 0.09).rgb;                       // one tile = ~11 m
	vec3 b = texture(grass_tex, p * 0.023 + vec2(0.37, 0.61)).rgb;   // big patches hide the repeat
	vec3 c = mix(a, b, 0.4);
	float tone = 0.88 + 0.24 * noise2(p * 0.02);
	ALBEDO = c * tone;
	ROUGHNESS = 1.0;
}
"""

var car
var hud
var camera: Camera3D
var world
var gates: Array[Area3D] = []
var gate_mats: Array[StandardMaterial3D] = []

var racers: Array = []              # [player, rival1..rival4]
var race_state := {}                # car -> progress info
var state := "countdown"            # countdown / racing / finished
var countdown := 4.0
var _last_count_shown := -1
var finished_count := 0
var race_time := 0.0
var last_safe_xform: Transform3D
var _cam_dir := Vector3.FORWARD
var _shake := 0.0
var _rng := RandomNumberGenerator.new()
var _ready_done := false
var _loading: CanvasLayer
var _loading_label: Label
var _loading_bar: ProgressBar


func _ready() -> void:
	_rng.seed = 2026
	_make_loading_screen()
	await get_tree().process_frame            # let the loading screen appear first
	_apply_quality()
	_build_environment()
	world = WorldScript.new()
	world.quality = GameData.quality
	add_child(world)
	await world.build(GameData.track_name, _make_grass_material(), _loading_progress)
	_loading_progress("Placing crates and cars...", 0.9)
	await get_tree().process_frame
	_build_obstacles()
	_build_gates()
	_build_hud()
	await get_tree().process_frame
	_loading_progress("Building the cars...", 0.96)
	_spawn_racers()
	_build_camera()
	GameData.garage_changed.connect(_on_garage_changed)
	_start_race()
	await get_tree().process_frame
	_ready_done = true
	_loading.queue_free()
	hud.show_message("MINI NGANYA\nBeat 4 rivals to win KSh!", 3.0)
	for r in racers:
		if r.load_problem != "":
			hud.show_message(r.load_problem + "\n(Check the file name / folder. The game also searches all folders for the car name.)", 12.0)
			break
	# sounds only begin now that the game is on screen
	await get_tree().create_timer(0.4).timeout
	for r in racers:
		r.start_audio()


func _make_loading_screen() -> void:
	_loading = CanvasLayer.new()
	_loading.layer = 100
	add_child(_loading)
	var bg := ColorRect.new()
	bg.color = Color("1a1535")
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	_loading.add_child(bg)
	var title := Label.new()
	title.text = "MINI NGANYA"
	title.add_theme_font_size_override("font_size", 64)
	title.add_theme_color_override("font_color", Color(0.15, 0.85, 0.45))
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.set_anchors_preset(Control.PRESET_CENTER_TOP)
	title.anchor_left = 0.0
	title.anchor_right = 1.0
	title.anchor_top = 0.3
	title.anchor_bottom = 0.3
	title.offset_top = 0
	title.offset_bottom = 100
	bg.add_child(title)
	_loading_label = Label.new()
	_loading_label.text = "Loading..."
	_loading_label.add_theme_font_size_override("font_size", 26)
	_loading_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_loading_label.anchor_left = 0.0
	_loading_label.anchor_right = 1.0
	_loading_label.anchor_top = 0.55
	_loading_label.anchor_bottom = 0.55
	_loading_label.offset_bottom = 50
	bg.add_child(_loading_label)
	_loading_bar = ProgressBar.new()
	_loading_bar.show_percentage = false
	_loading_bar.max_value = 1.0
	_loading_bar.anchor_left = 0.25
	_loading_bar.anchor_right = 0.75
	_loading_bar.anchor_top = 0.65
	_loading_bar.anchor_bottom = 0.65
	_loading_bar.offset_bottom = 22
	bg.add_child(_loading_bar)


func _loading_progress(text: String, amount: float) -> void:
	if _loading_label != null:
		_loading_label.text = text
		_loading_bar.value = amount


## Graphics quality: lower = smoother on slower phones.
func _apply_quality() -> void:
	var scale: float = [0.68, 0.78, 0.92][GameData.quality]
	get_viewport().scaling_3d_scale = scale


## Grass: your 2K jpg when it is there, otherwise a procedural look.
func _make_grass_material() -> Material:
	var sm := ShaderMaterial.new()
	var sh := Shader.new()
	var tex: Texture2D = null
	if ResourceLoader.exists(GameData.GRASS_TEXTURE):
		tex = load(GameData.GRASS_TEXTURE) as Texture2D
	if tex != null:
		sh.code = GRASS_TEX_SHADER
		sm.shader = sh
		sm.set_shader_parameter("grass_tex", tex)
	else:
		sh.code = GRASS_SHADER
		sm.shader = sh
	return sm


# ------------------------------------------------------------ track maths --
func track_pos(t: float, off: float = 0.0) -> Vector3:
	return world.pos_at(t) + world.normal_at(t) * off


func track_xform(t: float, off: float = 0.0, y: float = 0.0) -> Transform3D:
	var p := track_pos(t, off) + Vector3(0, y, 0)
	return Transform3D(Basis.looking_at(-world.tangent_at(t), Vector3.UP), p)


func nearest_t(p: Vector3, hint: float = -1.0) -> float:
	return world.nearest_t(p, hint)


func curvature_at(t: float) -> float:
	return world.curvature_at(t)


func road_normal(t: float) -> Vector3:
	return world.normal_at(t)


# ---------------------------------------------------------- world building --
func _mat(color: Color, rough: float = 0.9, metal: float = 0.0) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.roughness = rough
	m.metallic = metal
	return m


func _build_environment() -> void:
	var sky_mat := ProceduralSkyMaterial.new()
	sky_mat.sky_top_color = Color(0.22, 0.45, 0.82)
	sky_mat.sky_horizon_color = Color(0.72, 0.82, 0.92)
	sky_mat.ground_horizon_color = Color(0.72, 0.82, 0.92)
	sky_mat.ground_bottom_color = Color(0.35, 0.45, 0.35)
	var sky := Sky.new()
	sky.sky_material = sky_mat
	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.ambient_light_energy = 0.9
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	env.fog_enabled = true
	env.fog_light_color = Color(0.72, 0.82, 0.92)
	env.fog_density = 0.0009
	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)

	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-52, -35, 0)
	sun.light_energy = 1.25
	sun.shadow_enabled = GameData.quality >= 1
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
	sun.directional_shadow_max_distance = [0.0, 45.0, 100.0][GameData.quality]
	sun.shadow_blur = 1.5
	add_child(sun)


## Crates and parked cars on the road shoulders (real physics objects).
func _build_obstacles() -> void:
	var crate_mat := _mat(Color(0.6, 0.4, 0.2))
	var stack_ts := [0.30, 0.62, 0.95, 1.40, 1.85, 2.25, 2.70, 3.15, 3.60, 4.10, 4.55, 5.05, 5.50, 5.95].slice(0, [4, 8, 14][GameData.quality])
	for k in stack_ts.size():
		var t: float = stack_ts[k]
		var side := 1.0 if k % 2 == 0 else -1.0
		var base := track_xform(t, side * 9.5, 0.0)
		if _near_junction(base.origin, 22.0):
			continue
		for level in 3:
			for j in (3 - level):
				var local := Vector3((j - (2 - level) * 0.5) * 1.05, 0.5 + level * 1.02, 0)
				_make_crate(base.origin + base.basis * local, base.basis, crate_mat)

	var ids := ["suv", "pickup", "rally", "police", "box_truck", "suv"]
	var car_ts := [0.45, 1.2, 2.0, 2.9, 3.85, 4.8].slice(0, [2, 4, 6][GameData.quality])
	for k in car_ts.size():
		var side := -1.0 if k % 2 == 0 else 1.0
		var xf := track_xform(car_ts[k], side * 11.5, 0.0)
		if _near_junction(xf.origin, 24.0):
			continue
		_make_parked_car(xf, str(GameData.car_info(ids[k]).get("path", "")))


func _near_junction(p: Vector3, r: float) -> bool:
	for j in world.junctions:
		if Vector2(j.x - p.x, j.z - p.z).length_squared() < r * r:
			return true
	return false


func _make_crate(pos: Vector3, basis: Basis, mat: Material) -> void:
	var rb := RigidBody3D.new()
	rb.mass = 25.0
	var cs := CollisionShape3D.new()
	var sh := BoxShape3D.new()
	sh.size = Vector3(1, 1, 1)
	cs.shape = sh
	rb.add_child(cs)
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3(1, 1, 1)
	mi.mesh = bm
	mi.material_override = mat
	rb.add_child(mi)
	add_child(rb)
	rb.global_transform = Transform3D(basis, pos)


func _model_bounds(node: Node3D, parent_xf: Transform3D) -> AABB:
	var combined := AABB()
	var found := false
	var xf := parent_xf * node.transform
	if node is MeshInstance3D and (node as MeshInstance3D).mesh != null:
		combined = xf * (node as MeshInstance3D).mesh.get_aabb()
		found = true
	for child in node.get_children():
		if child is Node3D:
			var b := _model_bounds(child, xf)
			if b.size.length() > 0.001:
				combined = combined.merge(b) if found else b
				found = true
	return combined if found else AABB()


func _make_parked_car(xf: Transform3D, path: String) -> void:
	var packed := ResourceLoader.load(path) as PackedScene if path != "" else null
	if packed == null:
		return
	var model := packed.instantiate() as Node3D
	var rb := RigidBody3D.new()
	rb.mass = 900.0
	rb.add_child(model)
	var b := _model_bounds(model, Transform3D.IDENTITY)
	var cs := CollisionShape3D.new()
	var sh := BoxShape3D.new()
	sh.size = Vector3(b.size.x * 0.95, b.size.y * 0.8, b.size.z * 0.95)
	cs.shape = sh
	cs.position = Vector3(0, b.position.y + b.size.y * 0.5 + 0.02, b.get_center().z)
	rb.add_child(cs)
	add_child(rb)
	rb.global_transform = xf


func _build_gates() -> void:
	for i in GATE_FRACTIONS.size():
		var t: float = GATE_FRACTIONS[i] * TAU
		var xf := track_xform(t)
		var holder := Node3D.new()
		holder.transform = xf
		add_child(holder)

		var mat := StandardMaterial3D.new()
		mat.albedo_color = Color(0.1, 1.0, 0.4)
		mat.emission_enabled = true
		mat.emission = Color(0.1, 1.0, 0.4)
		mat.emission_energy_multiplier = 1.5
		gate_mats.append(mat)

		var half := 7.0 + 1.0
		for side in [-1.0, 1.0]:
			var post := MeshInstance3D.new()
			var pmesh := BoxMesh.new()
			pmesh.size = Vector3(0.7, 6.0, 0.7)
			post.mesh = pmesh
			post.material_override = mat
			post.position = Vector3(side * half, 3.0, 0)
			holder.add_child(post)
		var bar := MeshInstance3D.new()
		var bmesh := BoxMesh.new()
		bmesh.size = Vector3(half * 2.0, 0.7, 0.7)
		bar.mesh = bmesh
		bar.material_override = mat
		bar.position = Vector3(0, 6.0, 0)
		holder.add_child(bar)

		if i == 0:
			# chequered start/finish line on the tarmac
			for blk in 14:
				for row in 2:
					var sq := MeshInstance3D.new()
					var qm := BoxMesh.new()
					qm.size = Vector3(1.0, 0.03, 1.0)
					sq.mesh = qm
					sq.material_override = _mat(Color.WHITE if (blk + row) % 2 == 0 else Color(0.05, 0.05, 0.05), 0.7)
					sq.position = Vector3(-6.5 + float(blk), 0.1, -0.5 + float(row))
					sq.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
					holder.add_child(sq)

		var area := Area3D.new()
		var cs := CollisionShape3D.new()
		var sh := BoxShape3D.new()
		sh.size = Vector3(18.0, 8.0, 2.0)
		cs.shape = sh
		cs.position = Vector3(0, 4.0, 0)
		area.add_child(cs)
		holder.add_child(area)
		area.body_entered.connect(_on_gate_entered.bind(i))
		gates.append(area)
	_update_gate_colors()


func _update_gate_colors() -> void:
	var target_gate := -1
	if state == "racing" and race_state.has(car):
		target_gate = int(race_state[car]["next_gate"]) % 4
	for i in gate_mats.size():
		var is_target := i == target_gate
		var c := Color(0.1, 0.9, 0.4)
		if i == 0:
			c = Color(1, 1, 1)
		if is_target:
			c = Color(1.0, 0.85, 0.1)
		gate_mats[i].albedo_color = c
		gate_mats[i].emission = c
		gate_mats[i].emission_energy_multiplier = 3.0 if is_target else 1.0


func _spawn_racers() -> void:
	car = CarScript.new()
	car.is_player = true
	car.configure(GameData.car_info(GameData.selected_car))
	add_child(car)
	car.damaged.connect(_on_car_damaged)
	racers.append(car)

	# Rivals get stronger as you upgrade, so the game stays a challenge.
	var total_levels := 0
	for k in GameData.upgrades.keys():
		total_levels += int(GameData.upgrades[k])
	var avg_level := float(total_levels) / 4.0
	for i in 4:
		var r = RivalScript.new()
		r.is_player = false
		r.track = self
		r.configure(GameData.car_info(RIVAL_CARS[i]))
		r.skill = RIVAL_SKILL[i]
		r.aggression = RIVAL_AGGRESSION[i]
		r.level = 0.6 + avg_level * RIVAL_SKILL[i]
		r.paint_color = RIVAL_COLORS[i]
		add_child(r)
		racers.append(r)
	for r in racers:
		if r != car:
			r.racers = racers


func _build_camera() -> void:
	camera = Camera3D.new()
	camera.fov = 62.0
	camera.near = 0.2
	camera.far = 3200.0
	add_child(camera)
	camera.current = true
	_cam_dir = car.global_transform.basis.z
	_update_camera(1.0)


func _build_hud() -> void:
	hud = HudScript.new()
	add_child(hud)
	hud.garage_toggled.connect(_on_garage_toggled)
	hud.reset_pressed.connect(reset_car)
	hud.repair_pressed.connect(_on_repair)
	hud.race_again_pressed.connect(_start_race)
	hud.track_selected.connect(_on_track_selected)


# ---------------------------------------------------------------- the race --
## Starting grid: two columns, 3 rows, just behind the start line.
func _grid_xform(slot: int) -> Transform3D:
	var row := slot / 2
	var col := slot % 2
	var back_m := 9.0 + 8.5 * float(row)               # metres behind the line
	var t: float = -back_m / float(world.lap_length) * TAU
	var lane := -3.0 if col == 0 else 3.0
	return track_xform(t, lane, car.rest_height() + 0.04)


func _teleport(c, xf: Transform3D) -> void:
	c.global_transform = xf          # moves the node (needed right after spawning)
	PhysicsServer3D.body_set_state(c.get_rid(), PhysicsServer3D.BODY_STATE_TRANSFORM, xf)
	PhysicsServer3D.body_set_state(c.get_rid(), PhysicsServer3D.BODY_STATE_LINEAR_VELOCITY, Vector3.ZERO)
	PhysicsServer3D.body_set_state(c.get_rid(), PhysicsServer3D.BODY_STATE_ANGULAR_VELOCITY, Vector3.ZERO)
	c.steering = 0.0


func respawn_on_track(c, lane: float) -> void:
	var t := nearest_t(c.global_position)
	_teleport(c, track_xform(t, clampf(lane, -4.5, 4.5), c.rest_height() + 0.04))
	if race_state.has(c):
		race_state[c]["last_t"] = t


func _start_race() -> void:
	state = "countdown"
	countdown = 4.0
	_last_count_shown = -1
	finished_count = 0
	race_time = 0.0
	race_state.clear()
	for i in racers.size():
		var r = racers[i]
		var slot := 4 if i == 0 else i - 1       # you start last: overtake them!
		var xf := _grid_xform(slot)
		_teleport(r, xf)
		var t0 := nearest_t(xf.origin)
		race_state[r] = {"next_gate": 1, "laps": 0, "gates": 0, "ang": 0.0,
			"last_t": t0, "finished": false, "place": 0}
		if r != car:
			r.repair()
			r.active = false
			r.lane = -3.0 if slot % 2 == 0 else 3.0
			r.reset_ai(t0)
	last_safe_xform = _grid_xform(4)
	hud.show_race_again(false)
	_cam_dir = car.global_transform.basis.z
	_update_gate_colors()


func _go() -> void:
	state = "racing"
	for r in racers:
		if r != car:
			r.active = true
	hud.show_big("GO!", 1.0)
	_update_gate_colors()


func _ordinal(n: int) -> String:
	match n:
		1: return "1st"
		2: return "2nd"
		3: return "3rd"
	return "%dth" % n


func _is_ahead(a, b) -> bool:
	var sa: Dictionary = race_state[a]
	var sb: Dictionary = race_state[b]
	if sa["finished"] and sb["finished"]:
		return sa["place"] < sb["place"]
	if sa["finished"]:
		return true
	if sb["finished"]:
		return false
	if sa["laps"] != sb["laps"]:
		return sa["laps"] > sb["laps"]
	if sa["gates"] != sb["gates"]:
		return sa["gates"] > sb["gates"]
	return sa["ang"] > sb["ang"]


func _player_position() -> int:
	var order := racers.duplicate()
	order.sort_custom(_is_ahead)
	return order.find(car) + 1


func _update_progress() -> void:
	for r in racers:
		var st: Dictionary = race_state[r]
		var t := nearest_t(r.global_position, st["last_t"])
		st["ang"] += wrapf(t - st["last_t"], -PI, PI)
		st["last_t"] = t


func _on_gate_entered(body: Node, index: int) -> void:
	if state != "racing" or not race_state.has(body):
		return
	var st: Dictionary = race_state[body]
	if st["finished"]:
		return
	if index == 0:
		if st["next_gate"] == 4:
			st["laps"] += 1
			st["gates"] = 0
			st["next_gate"] = 1
			if st["laps"] >= TOTAL_LAPS:
				_racer_finished(body)
			elif body == car:
				hud.show_message("Lap %d / %d" % [st["laps"] + 1, TOTAL_LAPS], 2.0)
	elif index == st["next_gate"]:
		st["next_gate"] += 1
		st["gates"] += 1
		if body == car:
			last_safe_xform = track_xform(GATE_FRACTIONS[index] * TAU, 0.0, car.rest_height() + 0.04)
			hud.show_message("Checkpoint %d / 3" % index, 1.2)
			if st["next_gate"] == 4:
				hud.show_message("Cross the white line!", 1.5)
	_update_gate_colors()


func _racer_finished(body: Node) -> void:
	finished_count += 1
	var st: Dictionary = race_state[body]
	st["finished"] = true
	st["place"] = finished_count
	if body == car:
		var place: int = finished_count
		var prize: int = PRIZES[mini(place - 1, PRIZES.size() - 1)]
		GameData.add_money(prize)
		state = "finished"
		hud.show_message("%s PLACE!\nYou won %s" % [_ordinal(place), GameData.format_ksh(prize)], 6.0)
		hud.show_race_again(true)
		_update_gate_colors()


# --------------------------------------------------------------- game loop --
func _physics_process(delta: float) -> void:
	if not _ready_done:
		return
	if state == "countdown":
		car.steer_input = 0.0
		car.throttle_input = 0.0
		car.brake_input = 0.0
		car.handbrake_input = true
		countdown -= delta
		var n := int(ceil(countdown)) - 1
		if n != _last_count_shown and n >= 1:
			_last_count_shown = n
			hud.show_big(str(n), 1.0)
		if countdown <= 1.0:
			_go()
	else:
		# keyboard (PC) + touch (phone) controls
		var steer: float = Input.get_axis("steer_left", "steer_right") + hud.steer
		var gas: float = maxf(Input.get_action_strength("accelerate"), hud.gas)
		var brk: float = maxf(Input.get_action_strength("brake"), hud.brake)
		car.steer_input = clampf(steer, -1.0, 1.0)
		car.throttle_input = gas
		car.brake_input = brk
		car.handbrake_input = Input.is_action_pressed("handbrake")
		if Input.is_action_just_pressed("reset_car"):
			reset_car()
		if state == "racing":
			race_time += delta
			_update_progress()

	if car.global_transform.basis.y.y < 0.2 and car.linear_velocity.length() < 2.0:
		hud.show_message("Upside down? Tap RESET (or press R)", 1.0)

	_update_camera(delta)
	hud.set_speed(car.speed_kmh())
	hud.set_damage(car.damage)
	hud.set_money(GameData.money)
	var st: Dictionary = race_state[car]
	hud.set_race_info(_player_position(), racers.size(), mini(int(st["laps"]) + 1, TOTAL_LAPS), TOTAL_LAPS, race_time, state)


func _update_camera(delta: float) -> void:
	var fwd: Vector3 = car.global_transform.basis.z
	fwd.y = 0.0
	if fwd.length() < 0.01:
		fwd = _cam_dir
	fwd = fwd.normalized()
	_cam_dir = _cam_dir.lerp(fwd, clampf(5.0 * delta, 0.0, 1.0)).normalized()
	var speed_kmh: float = car.speed_kmh()
	var zoom_factor: float = 0.85 + GameData.car_view_scale * 0.5
	var dist: float = (GameData.cam_dist + clampf(speed_kmh / 200.0, 0.0, 1.0) * 1.5) / zoom_factor
	var height := 1.5 + dist * 0.2
	var target_pos: Vector3 = car.global_position - _cam_dir * dist + Vector3(0, height, 0)
	camera.global_position = camera.global_position.lerp(target_pos, clampf(8.0 * delta, 0.0, 1.0))
	if _shake > 0.0:
		camera.global_position += Vector3(_rng.randf_range(-1, 1), _rng.randf_range(-1, 1), _rng.randf_range(-1, 1)) * _shake * 0.3
		_shake = maxf(0.0, _shake - delta * 2.5)
	camera.look_at(car.global_position + _cam_dir * 4.0 + Vector3(0, 0.9, 0), Vector3.UP)
	var target_fov: float = 62.0 - (GameData.car_view_scale - 0.5) * 12.0 + clampf(speed_kmh / 250.0, 0.0, 1.0) * 12.0
	camera.fov = lerpf(camera.fov, target_fov, clampf(3.0 * delta, 0.0, 1.0))


func reset_car() -> void:
	if state == "countdown":
		return
	_teleport(car, last_safe_xform)
	_cam_dir = last_safe_xform.basis.z


# ------------------------------------------------------------ UI callbacks --
func _on_car_damaged(total: float) -> void:
	_shake = clampf(_shake + 0.6, 0.0, 1.2)
	if total >= 100.0:
		hud.show_message("Car wrecked! Open the GARAGE to repair", 3.0)


func _on_garage_toggled(is_open: bool) -> void:
	get_tree().paused = is_open


func _on_garage_changed() -> void:
	car.apply_upgrades()


func _on_track_selected(id: String) -> void:
	if GameData.set_track(id):
		get_tree().paused = false
		get_tree().reload_current_scene()


func _on_repair() -> void:
	var cost: int = car.repair_cost()
	if cost <= 0:
		hud.show_message("No damage to repair", 1.5)
	elif GameData.spend_money(cost):
		car.repair()
		hud.show_message("Repaired for %s" % GameData.format_ksh(cost), 2.0)
	else:
		hud.show_message("Not enough KSh to repair", 2.0)
	hud.refresh_garage()

extends Node
## Additive racing features. This node is attached beneath Main so the original
## driving, checkpoint, garage and prize systems remain untouched.

const ENGINE_RATE := 22050
const TRACK_A := 260.0
const TRACK_B := 200.0
const ROAD_W := 16.0
const AI_COUNT := 7
const OPPONENT_MODEL_PATHS := [
	"res://assets/vehicles/user/1985_ferrari_288_gto.glb",
	"res://assets/vehicles/user/2023_land_rover_range_rover_evoque.glb",
	"res://assets/vehicles/user/2025_volkswagen_jetta_gli.glb",
]
const GRID_T := PI * 0.5 - 0.05
const ROAD_MODEL_PATH := "res://Texture/road/road__avenue__street.glb"
const ROAD_TILE_COUNT := 72

var main
var _engine_player: AudioStreamPlayer
var _engine_playback: AudioStreamGeneratorPlayback
var _phase := 0.0
var _engine_level := 0.0
var _engine_frequency := 55.0
var _engine_gain := 0.0
var _player_progress := 0.0
var _player_last_t := GRID_T
var _player_progress_initialized := false
var _settings_backdrop: ColorRect
var _volume := 0.95
var _camera_distance := 8.5
var _settings_panel: PanelContainer
var _volume_slider: HSlider
var _distance_slider: HSlider
var _track_option: OptionButton
var _volume_label: Label
var _distance_label: Label
var _race_state := 0 # 0 waiting for grid, 1 countdown, 2 race running
var _countdown := 3.0
var _ai: Array[Dictionary] = []
var _ai_model_counter := 0
var _race_message_time := 0.0


func _ready() -> void:
	main = get_parent()
	# Child _ready runs before Main._ready in Godot; defer until the original
	# world, player car and HUD have been constructed.
	call_deferred("_initialize_features")


func _initialize_features() -> void:
	if not is_instance_valid(main) or not is_instance_valid(main.car) or not is_instance_valid(main.hud):
		call_deferred("_initialize_features")
		return
	_load_settings()
	_correct_imported_road_tiles()
	main.camera_follow_distance = _camera_distance
	_add_engine_audio()
	_build_ai_grid()
	_build_finish_line()
	_add_soft_car_shadow()
	_open_junction_wall_gaps()
	_build_junction_roads()
	_apply_grass_visual()
	_build_settings_ui()
	main.hud.set_race_position(1, AI_COUNT + 1)
	# Hold the original start/finish sensor until the grid is ready.
	if main.gates.size() > 0:
		main.gates[0].monitoring = false
	main.hud.show_message("Line up at the starting grid. Race begins when all cars are ready.", 5.0)


func _load_settings() -> void:
	var cfg := ConfigFile.new()
	if cfg.load("user://race_settings.cfg") == OK:
		_volume = clampf(float(cfg.get_value("audio", "engine_volume", 0.95)), 0.0, 1.0)
		var saved_distance := float(cfg.get_value("camera", "follow_distance", 8.5))
		# Reset the old close-up preset so the player car and AI share a
		# balanced perspective instead of the player's car filling the view.
		if saved_distance < 7.0 or saved_distance > 12.0:
			saved_distance = 8.5
		_camera_distance = clampf(saved_distance, 7.0, 12.0)


func _save_settings() -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("audio", "engine_volume", _volume)
	cfg.set_value("camera", "follow_distance", _camera_distance)
	cfg.save("user://race_settings.cfg")


func _add_engine_audio() -> void:
	var generator := AudioStreamGenerator.new()
	generator.mix_rate = ENGINE_RATE
	generator.buffer_length = 0.5
	# A non-spatial player keeps engine sound clearly audible on phone
	# speakers and avoids 3D distance attenuation from the chase camera.
	_engine_player = AudioStreamPlayer.new()
	_engine_player.name = "ProceduralEngineAudio"
	_engine_player.stream = generator
	_engine_player.volume_db = linear_to_db(maxf(_volume, 0.001))
	main.car.add_child(_engine_player)
	_engine_player.play()
	_engine_playback = _engine_player.get_stream_playback() as AudioStreamGeneratorPlayback


func _process(delta: float) -> void:
	if not is_instance_valid(main) or not is_instance_valid(main.car):
		return
	_update_engine_audio(delta)
	_update_race_start(delta)
	if _race_state == 2:
		_update_player_position()
		
func _physics_process(delta: float) -> void:
	_update_ai(delta)


func _update_engine_audio(delta: float) -> void:
	if not is_instance_valid(_engine_player):
		return
	if not _engine_player.playing:
		_engine_player.play()
		_engine_playback = null

	var throttle: float = clampf(main.car.throttle_input, 0.0, 1.0)
	var speed_ratio: float = clampf(main.car.speed_kmh() / 170.0, 0.0, 1.0)
	var target_level := 0.14 + throttle * 0.48 + speed_ratio * 0.28
	_engine_level = lerpf(_engine_level, target_level, clampf(delta * 3.2, 0.0, 1.0))
	var target_frequency := 48.0 + speed_ratio * 78.0 + throttle * 34.0
	_engine_player.pitch_scale = 1.0
	_engine_player.volume_db = linear_to_db(maxf(_volume, 0.001))

	# Generator playback can be null immediately after play(); reacquire it
	# during later frames rather than permanently leaving the engine silent.
	if _engine_playback == null:
		_engine_playback = _engine_player.get_stream_playback() as AudioStreamGeneratorPlayback
		if _engine_playback == null:
			return

	var frames := mini(_engine_playback.get_frames_available(), maxi(256, int(ENGINE_RATE * delta * 1.25)))
	if frames <= 0:
		return
	var samples := PackedVector2Array()
	samples.resize(frames)
	var start_frequency := _engine_frequency
	var start_gain := _engine_gain
	var end_gain := minf(0.46, _engine_level * 0.48)
	for i in frames:
		var blend: float = float(i + 1) / float(frames)
		var frequency := lerpf(start_frequency, target_frequency, blend)
		_engine_gain = lerpf(start_gain, end_gain, blend)
		_phase = fposmod(_phase + TAU * frequency / float(ENGINE_RATE), TAU)
		var tone := sin(_phase) * 0.62 + sin(_phase * 2.0) * 0.26 + sin(_phase * 3.0) * 0.12
		var sample := tone * _engine_gain
		samples[i] = Vector2(sample, sample)
	_engine_frequency = target_frequency
	_engine_gain = end_gain
	_engine_playback.push_buffer(samples)


func _correct_imported_road_tiles() -> void:
	# The imported road's GLB root already rotates its Z-up source into Godot's
	# Y-up space. Its measured bounds are therefore X=width, Y=thickness,
	# Z=length. The earlier code swapped Y and Z and collapsed the road surface.
	var packed := load(ROAD_MODEL_PATH) as PackedScene
	if packed == null:
		push_warning("Road GLB failed to load for scale correction: " + ROAD_MODEL_PATH)
		return
	var probe := packed.instantiate() as Node3D
	if probe == null:
		push_warning("Road GLB root is not Node3D")
		return
	var bounds := _measure_ai_model_bounds(probe, Transform3D.IDENTITY)
	probe.free()
	if bounds.size.x < 0.01 or bounds.size.y < 0.01 or bounds.size.z < 0.01:
		push_warning("Road GLB has invalid measured bounds")
		return

	var local_center := bounds.position + bounds.size * 0.5
	var width_scale := ROAD_W / bounds.size.x
	var thickness_scale := 0.08 / bounds.size.y
	for i in ROAD_TILE_COUNT:
		var t0 := TAU * float(i) / float(ROAD_TILE_COUNT)
		var t1 := TAU * float(i + 1) / float(ROAD_TILE_COUNT)
		var center: Vector3 = (main.track_pos(t0) + main.track_pos(t1)) * 0.5
		var tangent: Vector3 = main.track_tangent((t0 + t1) * 0.5).normalized()
		var segment_length: float = main.track_pos(t0).distance_to(main.track_pos(t1)) + 0.35
		var length_scale := segment_length / bounds.size.z
		# Local +Z follows the track tangent; local +Y remains vertical.
		var basis := Basis.looking_at(-tangent, Vector3.UP)
		basis = basis * Basis().scaled(Vector3(width_scale, thickness_scale, length_scale))
		var tile_name := "ImportedRoadTile_%02d" % i
		var road := main.get_node_or_null(tile_name) as Node3D
		if road == null:
			road = packed.instantiate() as Node3D
			if road == null:
				continue
			road.name = tile_name
			main.add_child(road)
		var road_center := center + Vector3(0, 0.055, 0)
		road.transform = Transform3D(basis, road_center - basis * local_center)


func _build_ai_grid() -> void:
	var colors := [
		Color(0.9, 0.12, 0.08), Color(0.08, 0.3, 0.95), Color(0.95, 0.7, 0.08),
		Color(0.72, 0.72, 0.78), Color(0.12, 0.72, 0.32), Color(0.85, 0.32, 0.82),
		Color(0.08, 0.72, 0.78)
	]
	var lanes := [-4.8, 4.8, -1.6, 1.6, -4.8, 1.6, -1.6]
	for i in AI_COUNT:
		var racer := CharacterBody3D.new()
		racer.name = "Racer_%02d" % (i + 1)
		racer.collision_layer = 1
		racer.collision_mask = 1
		var collision := CollisionShape3D.new()
		var hull := BoxShape3D.new()
		hull.size = Vector3(2.35, 1.45, 5.0)
		collision.shape = hull
		collision.position.y = 0.73
		racer.add_child(collision)
		_make_ai_car(racer, colors[i])
		main.add_child(racer)
		# Keep the seven imported opponents close enough to read as a real grid.
		var progress := 0.028 * float(i + 1)
		var t := fposmod(GRID_T + progress, TAU)
		var lane: float = lanes[i]
		racer.global_transform = main.track_xform(t, lane, 0.0)
		_ai.append({"node": racer, "t": t, "lane": lane, "speed": 20.0 + float(i % 4) * 1.8, "progress": progress})


func _make_ai_car(root: Node3D, color: Color) -> void:
	var model_path: String = OPPONENT_MODEL_PATHS[_ai_model_counter % OPPONENT_MODEL_PATHS.size()]
	_ai_model_counter += 1
	var packed := ResourceLoader.load(model_path) as PackedScene
	if packed == null:
		push_warning("Could not load AI vehicle model: " + model_path)
		return
	var model := packed.instantiate() as Node3D
	if model == null:
		push_warning("AI vehicle model is not a Node3D: " + model_path)
		return
	model.name = "ImportedOpponentCar"
	root.add_child(model)
	_tint_model_paint(model, color)
	var bounds := _measure_ai_model_bounds(model, Transform3D.IDENTITY)
	if bounds.size.length() < 0.01:
		model.scale = Vector3.ONE * 0.5
		model.position.y = 0.1
		return
	var fit := minf(5.2 / maxf(bounds.size.z, 0.01), 2.3 / maxf(bounds.size.x, 0.01))
	fit = minf(fit, 2.05 / maxf(bounds.size.y, 0.01))
	model.scale = Vector3.ONE * fit
	# AI cars sit at route height zero; align their lowest tyre to the road.
	model.position.y = -bounds.position.y * fit


func _tint_model_paint(node: Node, color: Color) -> void:
	if node is MeshInstance3D and node.mesh != null:
		var mesh_instance := node as MeshInstance3D
		for surface in mesh_instance.mesh.get_surface_count():
			var source: Material = mesh_instance.get_surface_override_material(surface)
			if source == null:
				source = mesh_instance.mesh.surface_get_material(surface)
			var surface_name: String = mesh_instance.mesh.get_surface_name(surface).to_lower()
			if source != null:
				surface_name += " " + source.resource_name.to_lower()
			if not surface_name.contains("paint"):
				continue
			if source is StandardMaterial3D:
				var painted := (source as StandardMaterial3D).duplicate() as StandardMaterial3D
				painted.albedo_color = color
				mesh_instance.set_surface_override_material(surface, painted)
	for child in node.get_children():
		_tint_model_paint(child, color)


func _measure_ai_model_bounds(node: Node3D, parent_xform: Transform3D) -> AABB:
	var combined := AABB()
	var found := false
	var node_xform := parent_xform * node.transform
	if node is MeshInstance3D and node.mesh != null:
		combined = node.mesh.get_aabb() * node_xform
		found = true
	for child in node.get_children():
		if child is Node3D:
			var child_bounds := _measure_ai_model_bounds(child, node_xform)
			if child_bounds.size.length() > 0.001:
				combined = combined.merge(child_bounds) if found else child_bounds
				found = true
	return combined if found else AABB()


func _update_race_start(delta: float) -> void:
	if _race_state == 2:
		return
	var grid_position: Vector3 = main.track_pos(GRID_T)
	grid_position.y = main.car.global_position.y
	var aligned: bool = main.car.global_position.distance_to(grid_position) < 5.5
	var stopped: bool = main.car.linear_velocity.length() < 1.6
	if _race_state == 0:
		if aligned and stopped:
			_race_state = 1
			_countdown = 3.0
			_race_message_time = 0.0
			main.hud.show_message("GRID READY\n3", 1.1)
		return
	if not aligned or not stopped:
		_race_state = 0
		main.hud.show_message("Return to the starting grid to line up", 2.0)
		return
	_countdown -= delta
	var count := ceili(_countdown)
	if count > 0 and count != int(_race_message_time):
		_race_message_time = float(count)
		main.hud.show_message("GRID READY\n%d" % count, 1.0)
	if _countdown <= 0.0:
		_race_state = 2
		_player_progress = 0.0
		_player_last_t = GRID_T
		_player_progress_initialized = true
		if main.gates.size() > 0:
			main.gates[0].monitoring = true
		main.hud.show_message("GO!  RACE STARTED", 2.5)


func _update_ai(delta: float) -> void:
	if _race_state != 2:
		return
	for racer in _ai:
		var progress: float = float(racer["progress"])
		var current_t := fposmod(GRID_T + progress, TAU)
		var speed: float = float(racer["speed"])
		var lane: float = float(racer["lane"])
		var arc_rate: float = (main.track_pos(current_t + 0.001) - main.track_pos(current_t - 0.001)).length() / 0.002
		var advance := speed * delta / maxf(arc_rate, 1.0)
		var target_t := fposmod(current_t + advance, TAU)
		var target_xform := main.track_xform(target_t, lane, 0.0)
		var node: CharacterBody3D = racer["node"]
		# Move through the physics server so opponents block and bump one another.
		node.global_transform = Transform3D(target_xform.basis, node.global_position)
		var displacement: Vector3 = target_xform.origin - node.global_position
		var collision: KinematicCollision3D = node.move_and_collide(displacement)
		if collision == null:
			progress += advance
		else:
			var actual_t := _estimate_t_at_position(node.global_position)
			progress += wrapf(actual_t - current_t, -PI, PI)
		racer["progress"] = progress
		racer["t"] = fposmod(GRID_T + progress, TAU)
		var facing := main.track_xform(float(racer["t"]), lane, 0.0)
		node.global_transform = Transform3D(facing.basis, node.global_position)

func _update_player_position() -> void:
	var current_t := _estimate_player_t()
	if not _player_progress_initialized:
		_player_last_t = current_t
		_player_progress_initialized = true
	var delta_t := wrapf(current_t - _player_last_t, -PI, PI)
	_player_progress += delta_t
	_player_last_t = current_t
	var position := 1
	for racer in _ai:
		if float(racer["progress"]) > _player_progress:
			position += 1
	main.hud.set_race_position(position, AI_COUNT + 1)


func _estimate_player_t() -> float:
	return _estimate_t_at_position(main.car.global_position)


func _estimate_t_at_position(world_position: Vector3) -> float:
	var car_pos: Vector2 = Vector2(world_position.x, world_position.z)
	var best_t := GRID_T
	var best_distance := INF
	const SAMPLES := 96
	for i in SAMPLES:
		var t := TAU * float(i) / float(SAMPLES)
		var p: Vector3 = main.track_pos(t)
		var distance := car_pos.distance_squared_to(Vector2(p.x, p.z))
		if distance < best_distance:
			best_distance = distance
			best_t = t
	return best_t


func _build_finish_line() -> void:
	var holder := Node3D.new()
	holder.name = "VisibleStartFinishLine"
	holder.global_transform = main.track_xform(PI * 0.5, 0.0, 0.04)
	main.add_child(holder)
	var colors := [Color.WHITE, Color(0.08, 0.08, 0.08)]
	for block in 8:
		var stripe := MeshInstance3D.new()
		var mesh := BoxMesh.new()
		mesh.size = Vector3(ROAD_W / 8.0, 0.08, 1.0)
		stripe.mesh = mesh
		var material := StandardMaterial3D.new()
		material.albedo_color = colors[block % 2]
		material.roughness = 0.65
		stripe.material_override = material
		stripe.position.x = -ROAD_W * 0.5 + (float(block) + 0.5) * ROAD_W / 8.0
		holder.add_child(stripe)
	var label := Label3D.new()
	label.text = "START / FINISH"
	label.font_size = 42
	label.outline_size = 8
	label.modulate = Color(1.0, 0.92, 0.3)
	label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	label.position = Vector3(0, 7.0, 0)
	holder.add_child(label)


func _add_soft_car_shadow() -> void:
	var shadow := MeshInstance3D.new()
	shadow.name = "SoftGroundContactShadow"
	var quad := QuadMesh.new()
	quad.size = Vector2(3.2, 5.2)
	shadow.mesh = quad
	shadow.rotation.x = -PI * 0.5
	shadow.position.y = -0.56
	shadow.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var shader := Shader.new()
	shader.code = """
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled;
void fragment() {
	vec2 p = (UV - vec2(0.5)) * 2.0;
	float d = length(p);
	float alpha = (1.0 - smoothstep(0.10, 1.0, d)) * 0.30;
	ALBEDO = vec3(0.015, 0.02, 0.025);
	ALPHA = alpha;
}
"""
	var material := ShaderMaterial.new()
	material.shader = shader
	shadow.material_override = material
	main.car.add_child(shadow)


func _open_junction_wall_gaps() -> void:
	# Open indexed wall segments at the four branch-road connections.
	var wall_body: StaticBody3D
	for candidate in main.get_children():
		if candidate is StaticBody3D:
			var shape_count := 0
			for child in candidate.get_children():
				if child is CollisionShape3D:
					shape_count += 1
			if shape_count > 50:
				wall_body = candidate
				break
	if wall_body != null:
		for segment in 96:
			if _is_junction_segment(segment) and segment < wall_body.get_child_count():
				var collision := wall_body.get_child(segment) as CollisionShape3D
				if collision != null:
					collision.disabled = true
	for child in main.get_children():
		if child is MeshInstance3D and child.has_meta("track_wall_segment"):
			if _is_junction_segment(int(child.get_meta("track_wall_segment"))):
				child.visible = false


func _is_junction_segment(segment: int) -> bool:
	for center_index in [0, 24, 48, 72]:
		var distance := absi(segment - center_index)
		distance = mini(distance, 96 - distance)
		if distance <= 1:
			return true
	return false


func _build_junction_roads() -> void:
	# Branch roads use the selected circuit's local tangent rather than assuming
	# the oval's radial geometry, so each circuit gets connected junctions.
	var branch_ends: Array[Vector3] = []
	for junction_index in 4:
		var t := TAU * float(junction_index) / 4.0
		var center: Vector3 = main.track_pos(t)
		var tangent: Vector3 = main.track_tangent(t).normalized()
		var outward: Vector3 = -tangent.cross(Vector3.UP).normalized()
		var p1 := center + outward * 18.0
		var p2 := center + outward * 42.0
		var p3 := center + outward * 68.0 + tangent * 22.0
		var p4 := center + outward * 96.0 + tangent * 22.0
		var route: Array[Vector3] = [center, p1, p2, p3, p4]
		_add_road_ribbon(route, 12.0, Color(0.12, 0.12, 0.14), 0.07, 0.0)
		_add_road_ribbon(route, 0.3, Color(0.92, 0.92, 0.88), 0.09, -5.65)
		_add_road_ribbon(route, 0.3, Color(0.92, 0.92, 0.88), 0.09, 5.65)
		_add_road_ribbon(route, 0.22, Color(0.95, 0.8, 0.1), 0.09, 0.0)
		var spur: Array[Vector3] = [p2, p2 + tangent * 26.0]
		_add_road_ribbon(spur, 10.0, Color(0.12, 0.12, 0.14), 0.075, 0.0)
		_add_road_ribbon(spur, 0.3, Color(0.92, 0.92, 0.88), 0.09, -4.65)
		_add_road_ribbon(spur, 0.3, Color(0.92, 0.92, 0.88), 0.09, 4.65)
		branch_ends.append(p4)
	var east_end: Vector3 = branch_ends[0]
	var west_end: Vector3 = branch_ends[2]
	var connector: Array[Vector3] = [
		east_end,
		east_end + Vector3(0, 0, 55),
		(east_end + west_end) * 0.5 + Vector3(0, 0, 75),
		west_end + Vector3(0, 0, 55),
		west_end
	]
	_add_road_ribbon(connector, 12.0, Color(0.12, 0.12, 0.14), 0.07, 0.0)


func _add_road_ribbon(points: Array[Vector3], width: float, color: Color, y: float, lateral_offset: float) -> void:
	if points.size() < 2:
		return
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var half := width * 0.5
	for i in range(points.size() - 1):
		var tangent := (points[i + 1] - points[i]).normalized()
		var side := tangent.cross(Vector3.UP).normalized()
		var a := points[i] + side * (lateral_offset - half) + Vector3(0, y, 0)
		var b := points[i] + side * (lateral_offset + half) + Vector3(0, y, 0)
		var c := points[i + 1] + side * (lateral_offset - half) + Vector3(0, y, 0)
		var d := points[i + 1] + side * (lateral_offset + half) + Vector3(0, y, 0)
		_add_top_triangle(st, a, b, c)
		_add_top_triangle(st, b, d, c)
	var mesh := st.commit()
	var instance := MeshInstance3D.new()
	instance.mesh = mesh
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.roughness = 0.9
	instance.material_override = material
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	main.add_child(instance)


func _add_top_triangle(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3) -> void:
	if (b - a).cross(c - a).y < 0.0:
		var swap := b
		b = c
		c = swap
	st.set_normal(Vector3.UP)
	st.add_vertex(a)
	st.set_normal(Vector3.UP)
	st.add_vertex(b)
	st.set_normal(Vector3.UP)
	st.add_vertex(c)


func _apply_grass_visual() -> void:
	# Procedural detailed grass shading over the existing large terrain plane.
	# It stays offline and avoids a stretched single-color ground.
	var grass_shader := Shader.new()
	grass_shader.code = """
shader_type spatial;
render_mode cull_disabled, diffuse_burley, specular_schlick_ggx;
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
	float broad = noise2(p * 0.055);
	float mid = noise2(p * 0.42);
	float fine = noise2(p * 2.6);
	vec3 grass = mix(vec3(0.075, 0.19, 0.045), vec3(0.24, 0.39, 0.085), broad);
	grass = mix(grass, vec3(0.31, 0.43, 0.13), mid * 0.28);
	grass *= 0.82 + fine * 0.34;

	vec2 cell = floor(p * 1.75);
	vec2 local = fract(p * 1.75);
	float rnd = hash21(cell);
	float blade_x = 0.5 + (rnd - 0.5) * 0.34 + sin(rnd * 6.283) * (local.y - 0.5) * 0.16;
	float blade = smoothstep(0.055, 0.0, abs(local.x - blade_x));
	blade *= smoothstep(0.98, 0.15, local.y);
	float blade_color = hash21(cell + 17.7);
	vec3 blade_tint = mix(vec3(0.12, 0.28, 0.045), vec3(0.34, 0.49, 0.14), blade_color);
	grass = mix(grass, blade_tint, blade * 0.7);

	ALBEDO = grass;
	ROUGHNESS = 1.0;
}
"""
	for child in main.get_children():
		if child is MeshInstance3D and child.mesh is PlaneMesh:
			var plane := child.mesh as PlaneMesh
			if plane.size.x >= 1000.0 and plane.size.y >= 1000.0:
				var material := ShaderMaterial.new()
				material.shader = grass_shader
				child.material_override = material
				break


func _build_settings_ui() -> void:
	var ui_layer := CanvasLayer.new()
	ui_layer.layer = 20
	add_child(ui_layer)
	var root := Control.new()
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ui_layer.add_child(root)
	var button := Button.new()
	button.text = "⚙  SETTINGS"
	button.position = Vector2(-166, 16)
	button.size = Vector2(150, 54)
	button.add_theme_font_size_override("font_size", 18)
	var settings_button_style := StyleBoxFlat.new()
	settings_button_style.bg_color = Color(0.055, 0.065, 0.10, 0.92)
	settings_button_style.border_color = Color(0.82, 0.66, 0.20, 0.95)
	settings_button_style.set_border_width_all(2)
	settings_button_style.set_corner_radius_all(14)
	button.add_theme_stylebox_override("normal", settings_button_style)
	button.add_theme_stylebox_override("hover", settings_button_style)
	button.add_theme_stylebox_override("pressed", settings_button_style)
	button.anchor_left = 1.0
	button.anchor_right = 1.0
	button.add_theme_font_size_override("font_size", 20)
	button.pressed.connect(_toggle_settings)
	root.add_child(button)

	_settings_panel = PanelContainer.new()
	_settings_panel.anchor_left = 0.5
	_settings_panel.anchor_right = 0.5
	_settings_panel.anchor_top = 0.5
	_settings_panel.anchor_bottom = 0.5
	_settings_panel.offset_left = -300
	_settings_panel.offset_right = 300
	_settings_panel.offset_top = -260
	_settings_panel.offset_bottom = 260
	_settings_panel.visible = false
	_settings_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	var panel_style := StyleBoxFlat.new()
	panel_style.bg_color = Color(0.055, 0.065, 0.10, 0.97)
	panel_style.border_color = Color(0.82, 0.66, 0.20, 0.95)
	panel_style.set_border_width_all(2)
	panel_style.set_corner_radius_all(22)
	panel_style.shadow_color = Color(0, 0, 0, 0.55)
	panel_style.shadow_size = 24
	panel_style.content_margin_left = 20
	panel_style.content_margin_right = 20
	panel_style.content_margin_top = 18
	panel_style.content_margin_bottom = 18
	_settings_panel.add_theme_stylebox_override("panel", panel_style)
	root.add_child(_settings_panel)
	_settings_backdrop = ColorRect.new()
	_settings_backdrop.color = Color(0.01, 0.015, 0.03, 0.62)
	_settings_backdrop.set_anchors_preset(Control.PRESET_FULL_RECT)
	_settings_backdrop.visible = false
	_settings_backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	root.add_child(_settings_backdrop)
	_settings_panel.move_to_front()
	var margins := MarginContainer.new()
	margins.add_theme_constant_override("margin_left", 12)
	margins.add_theme_constant_override("margin_right", 12)
	margins.add_theme_constant_override("margin_top", 8)
	margins.add_theme_constant_override("margin_bottom", 8)
	_settings_panel.add_child(margins)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 12)
	margins.add_child(vb)
	var title := Label.new()
	title.text = "RACE SETTINGS"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 32)
	title.add_theme_color_override("font_color", Color(1.0, 0.84, 0.28))
	vb.add_child(title)
	var track_label := Label.new()
	track_label.text = "Choose circuit (reloads race)"
	track_label.add_theme_font_size_override("font_size", 18)
	vb.add_child(track_label)
	_track_option = OptionButton.new()
	_track_option.custom_minimum_size.y = 44
	var selected_index := 0
	for track_id in GameData.TRACKS.keys():
		var option_index := _track_option.item_count
		_track_option.add_item(str(GameData.TRACKS[track_id]))
		_track_option.set_item_metadata(option_index, track_id)
		if track_id == GameData.track_name:
			selected_index = option_index
	_track_option.select(selected_index)
	_track_option.item_selected.connect(_on_track_selected)
	_style_settings_button(_track_option)
	vb.add_child(_track_option)
	var garage_button := Button.new()
	garage_button.text = "OPEN GARAGE / CAR DEALER"
	garage_button.custom_minimum_size.y = 48
	garage_button.add_theme_font_size_override("font_size", 17)
	_style_settings_button(garage_button)
	garage_button.pressed.connect(_open_garage_from_settings)
	vb.add_child(garage_button)
	_volume_label = Label.new()
	_volume_label.add_theme_font_size_override("font_size", 17)
	_volume_label.add_theme_color_override("font_color", Color(0.86, 0.88, 0.94))
	vb.add_child(_volume_label)
	_volume_slider = HSlider.new()
	_volume_slider.min_value = 0.0
	_volume_slider.max_value = 1.0
	_volume_slider.step = 0.05
	_volume_slider.value = _volume
	_volume_slider.value_changed.connect(_on_volume_changed)
	vb.add_child(_volume_slider)
	_distance_label = Label.new()
	_distance_label.add_theme_font_size_override("font_size", 17)
	_distance_label.add_theme_color_override("font_color", Color(0.86, 0.88, 0.94))
	vb.add_child(_distance_label)
	_distance_slider = HSlider.new()
	_distance_slider.min_value = 7.0
	_distance_slider.max_value = 12.0
	_distance_slider.step = 0.5
	_distance_slider.value = _camera_distance
	_distance_slider.value_changed.connect(_on_distance_changed)
	vb.add_child(_distance_slider)
	var close := Button.new()
	close.text = "SAVE & CLOSE"
	close.custom_minimum_size.y = 52
	close.add_theme_font_size_override("font_size", 19)
	_style_settings_button(close)
	close.pressed.connect(_toggle_settings)
	vb.add_child(close)
	_update_setting_labels()


func _style_settings_button(button: Button) -> void:
	var normal := StyleBoxFlat.new()
	normal.bg_color = Color(0.09, 0.11, 0.17, 0.98)
	normal.border_color = Color(0.55, 0.62, 0.72, 0.82)
	normal.set_border_width_all(1)
	normal.set_corner_radius_all(12)
	normal.content_margin_left = 14
	normal.content_margin_right = 14
	normal.content_margin_top = 8
	normal.content_margin_bottom = 8
	var hover := normal.duplicate() as StyleBoxFlat
	hover.bg_color = Color(0.16, 0.19, 0.27, 1.0)
	hover.border_color = Color(0.95, 0.78, 0.28, 1.0)
	var pressed := normal.duplicate() as StyleBoxFlat
	pressed.bg_color = Color(0.22, 0.20, 0.13, 1.0)
	button.add_theme_stylebox_override("normal", normal)
	button.add_theme_stylebox_override("hover", hover)
	button.add_theme_stylebox_override("pressed", pressed)
	button.add_theme_stylebox_override("disabled", normal)
	button.add_theme_color_override("font_color", Color(0.95, 0.96, 1.0))
	button.add_theme_color_override("font_hover_color", Color(1.0, 0.88, 0.38))
	button.focus_mode = Control.FOCUS_NONE


func _open_garage_from_settings() -> void:
	_settings_panel.visible = false
	_settings_backdrop.visible = false
	if is_instance_valid(main.hud):
		main.hud.toggle_garage()


func _on_track_selected(index: int) -> void:
	if _track_option == null:
		return
	var track_id := str(_track_option.get_item_metadata(index))
	if GameData.set_track(track_id):
		get_tree().paused = false
		get_tree().reload_current_scene()


func _toggle_settings() -> void:
	_settings_panel.visible = not _settings_panel.visible
	_settings_backdrop.visible = _settings_panel.visible
	if _settings_panel.visible:
		_settings_panel.move_to_front()


func _on_volume_changed(value: float) -> void:
	_volume = clampf(value, 0.0, 1.0)
	_update_setting_labels()
	_save_settings()


func _on_distance_changed(value: float) -> void:
	_camera_distance = clampf(value, 7.0, 12.0)
	main.camera_follow_distance = _camera_distance
	_update_setting_labels()
	_save_settings()


func _update_setting_labels() -> void:
	if _volume_label != null:
		_volume_label.text = "Engine sound volume: %d%%" % int(_volume * 100.0)
	if _distance_label != null:
		_distance_label.text = "Camera framing: %.1f m  ·  balanced" % _camera_distance

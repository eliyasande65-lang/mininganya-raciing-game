extends Node
## Additive racing features. This node is attached beneath Main so the original
## driving, checkpoint, garage and prize systems remain untouched.

const ENGINE_RATE := 22050
const TRACK_A := 260.0
const TRACK_B := 200.0
const AI_COUNT := 4
const OPPONENT_MODEL_PATHS := [
	"res://assets/vehicles/opponentsrandomcars/suv-01.glb",
	"res://assets/vehicles/opponentsrandomcars/pickup-truck-01.glb",
	"res://assets/vehicles/opponentsrandomcars/box-truck-01.glb",
	"res://assets/vehicles/police-car-01.glb",
]
const GRID_T := PI * 0.5 - 0.05

var main
var _engine_player: AudioStreamPlayer3D
var _engine_playback: AudioStreamGeneratorPlayback
var _phase := 0.0
var _engine_level := 0.0
var _engine_frequency := 55.0
var _volume := 0.72
var _camera_distance := 7.5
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
	_add_engine_audio()
	_build_ai_grid()
	_open_junction_wall_gaps()
	_build_junction_roads()
	_apply_grass_visual()
	_build_settings_ui()
	# Hold the original start/finish sensor until the grid is ready.
	if main.gates.size() > 0:
		main.gates[0].monitoring = false
	main.hud.show_message("Line up at the starting grid. Race begins when all cars are ready.", 5.0)


func _load_settings() -> void:
	var cfg := ConfigFile.new()
	if cfg.load("user://race_settings.cfg") == OK:
		_volume = clampf(float(cfg.get_value("audio", "engine_volume", 0.72)), 0.0, 1.0)
		_camera_distance = clampf(float(cfg.get_value("camera", "follow_distance", 7.5)), 4.5, 15.0)


func _save_settings() -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("audio", "engine_volume", _volume)
	cfg.set_value("camera", "follow_distance", _camera_distance)
	cfg.save("user://race_settings.cfg")


func _add_engine_audio() -> void:
	var generator := AudioStreamGenerator.new()
	generator.mix_rate = ENGINE_RATE
	generator.buffer_length = 0.35
	_engine_player = AudioStreamPlayer3D.new()
	_engine_player.name = "ProceduralEngineAudio"
	_engine_player.stream = generator
	_engine_player.unit_size = 18.0
	_engine_player.max_distance = 100.0
	_engine_player.volume_db = linear_to_db(maxf(_volume, 0.001))
	main.car.add_child(_engine_player)
	_engine_player.play()
	_engine_playback = _engine_player.get_stream_playback() as AudioStreamGeneratorPlayback


func _process(delta: float) -> void:
	if not is_instance_valid(main) or not is_instance_valid(main.car):
		return
	_update_engine_audio(delta)
	_update_camera_distance(delta)
	_update_race_start(delta)
	_update_ai(delta)


func _update_engine_audio(delta: float) -> void:
	var throttle: float = clampf(main.car.throttle_input, 0.0, 1.0)
	var speed_ratio: float = clampf(main.car.speed_kmh() / 180.0, 0.0, 1.0)
	var target_level := 0.12 + throttle * 0.58 + speed_ratio * 0.20
	_engine_level = lerpf(_engine_level, target_level, clampf(delta * (3.8 if throttle > 0.05 else 1.8), 0.0, 1.0))
	var target_frequency := 52.0 + speed_ratio * 92.0 + throttle * 42.0
	_engine_frequency = lerpf(_engine_frequency, target_frequency, clampf(delta * 4.5, 0.0, 1.0))
	# Frequency is generated sample-by-sample below. Keep player pitch fixed
	# to avoid double pitch modulation and the buzzy/rattling artefact.
	_engine_player.pitch_scale = 1.0
	_engine_player.volume_db = linear_to_db(maxf(_volume, 0.001))
	if _engine_playback == null:
		return
	var frames := mini(_engine_playback.get_frames_available(), 768)
	if frames <= 0:
		return
	var samples := PackedVector2Array()
	samples.resize(frames)
	var gain := minf(0.36, _engine_level * 0.28)
	for i in frames:
		_phase = fposmod(_phase + TAU * _engine_frequency / float(ENGINE_RATE), TAU)
		# Soft, even harmonic stack with a quiet low-frequency engine bed.
		var fundamental := sin(_phase)
		var second := sin(_phase * 2.0 + 0.08)
		var third := sin(_phase * 3.0 + 0.16)
		var bass := sin(_phase * 0.5)
		var tone := fundamental * 0.72 + second * 0.18 + third * 0.06 + bass * 0.10
		var sample := tone * gain
		samples[i] = Vector2(sample, sample)
	_engine_playback.push_buffer(samples)


func _update_camera_distance(delta: float) -> void:
	var direction: Vector3 = main.car.global_transform.basis.z
	direction.y = 0.0
	if direction.length_squared() < 0.001:
		return
	direction = direction.normalized()
	var speed_extra := clampf(main.car.speed_kmh() / 200.0, 0.0, 1.0) * 2.5
	var target: Vector3 = main.car.global_position - direction * (_camera_distance + speed_extra) + Vector3(0, 3.0, 0)
	main.camera.global_position = main.camera.global_position.lerp(target, clampf(delta * 8.0, 0.0, 1.0))
	main.camera.look_at(main.car.global_position + direction * 4.0 + Vector3(0, 1.0, 0), Vector3.UP)


func _build_ai_grid() -> void:
	var colors := [Color(0.9, 0.12, 0.08), Color(0.08, 0.3, 0.95), Color(0.95, 0.7, 0.08), Color(0.72, 0.72, 0.78)]
	for i in AI_COUNT:
		var racer := Node3D.new()
		racer.name = "Racer_%02d" % (i + 1)
		_make_ai_car(racer, colors[i])
		main.add_child(racer)
		var t := GRID_T - 0.045 * float(i + 1)
		var lane: float = [-4.2, 4.2, -4.2, 4.2][i]
		racer.global_transform = main.track_xform(t, lane, 0.0)
		_ai.append({"node": racer, "t": t, "lane": lane, "speed": 23.0 + float(i % 3) * 2.0, "grid_t": t})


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
		if main.gates.size() > 0:
			main.gates[0].monitoring = true
		main.hud.show_message("GO!  RACE STARTED", 2.5)


func _update_ai(delta: float) -> void:
	if _race_state != 2:
		return
	for racer in _ai:
		var t: float = float(racer["t"])
		var speed: float = float(racer["speed"])
		var lane: float = float(racer["lane"])
		var arc_rate: float = (main.track_pos(t + 0.001) - main.track_pos(t - 0.001)).length() / 0.002
		t = fposmod(t + speed * delta / maxf(arc_rate, 1.0), TAU)
		racer["t"] = t
		var node: Node3D = racer["node"]
		node.global_transform = main.track_xform(t, lane, 0.0)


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
	button.text = "SETTINGS"
	button.position = Vector2(-425, 16)
	button.size = Vector2(125, 56)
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
	_settings_panel.offset_left = -280
	_settings_panel.offset_right = 280
	_settings_panel.offset_top = -240
	_settings_panel.offset_bottom = 240
	_settings_panel.visible = false
	_settings_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	root.add_child(_settings_panel)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 14)
	_settings_panel.add_child(vb)
	var title := Label.new()
	title.text = "RACE SETTINGS"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 30)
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
	vb.add_child(_track_option)
	var garage_button := Button.new()
	garage_button.text = "OPEN GARAGE / CAR DEALER"
	garage_button.custom_minimum_size.y = 48
	garage_button.pressed.connect(_open_garage_from_settings)
	vb.add_child(garage_button)
	_volume_label = Label.new()
	vb.add_child(_volume_label)
	_volume_slider = HSlider.new()
	_volume_slider.min_value = 0.0
	_volume_slider.max_value = 1.0
	_volume_slider.step = 0.05
	_volume_slider.value = _volume
	_volume_slider.value_changed.connect(_on_volume_changed)
	vb.add_child(_volume_slider)
	_distance_label = Label.new()
	vb.add_child(_distance_label)
	_distance_slider = HSlider.new()
	_distance_slider.min_value = 4.5
	_distance_slider.max_value = 15.0
	_distance_slider.step = 0.5
	_distance_slider.value = _camera_distance
	_distance_slider.value_changed.connect(_on_distance_changed)
	vb.add_child(_distance_slider)
	var close := Button.new()
	close.text = "SAVE & CLOSE"
	close.custom_minimum_size.y = 52
	close.pressed.connect(_toggle_settings)
	vb.add_child(close)
	_update_setting_labels()


func _open_garage_from_settings() -> void:
	_settings_panel.visible = false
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
	if _settings_panel.visible:
		_settings_panel.move_to_front()


func _on_volume_changed(value: float) -> void:
	_volume = clampf(value, 0.0, 1.0)
	_update_setting_labels()
	_save_settings()


func _on_distance_changed(value: float) -> void:
	_camera_distance = clampf(value, 4.5, 15.0)
	_update_setting_labels()
	_save_settings()


func _update_setting_labels() -> void:
	if _volume_label != null:
		_volume_label.text = "Engine sound volume: %d%%" % int(_volume * 100.0)
	if _distance_label != null:
		_distance_label.text = "Camera follow distance: %.1f m" % _camera_distance

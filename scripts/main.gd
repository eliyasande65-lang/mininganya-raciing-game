extends Node3D
## Builds the whole world in code: track, scenery, car, camera, race logic.
## Race: drive through the glowing gates in order. Finish a lap to win KSh.

const CarScript := preload("res://scripts/car.gd")
const HudScript := preload("res://scripts/hud.gd")

const TRACK_A := 260.0        # half-width of the oval track (metres)
const TRACK_B := 200.0        # half-depth of the oval
const ROAD_W := 10.5
const ROAD_MODEL_PATH := "res://Texture/road/american_road (1).glb"
const TREE_MODEL_PATH := "res://assets/trees/tree.glb"
const TREE_ANIMATED_MODEL_PATH := "res://assets/trees/tree_animate.glb"
const SEGMENTS := 96
const WALL_OFFSET := 15.0
const PARKED_MODEL_PATHS := [
	"res://assets/vehicles/user/1985_ferrari_288_gto.glb",
	"res://assets/vehicles/user/2023_land_rover_range_rover_evoque.glb",
	"res://assets/vehicles/user/2025_volkswagen_jetta_gli.glb"
]
const BASE_PRIZE := 15000     # KSh for finishing a lap
const BONUS_PER_SECOND := 400 # KSh per second faster than PAR_TIME
const PAR_TIME := 90.0

var car
var hud
var camera: Camera3D
var gates: Array[Area3D] = []
var gate_mats: Array[StandardMaterial3D] = []

var lap_running := false
var lap_time := 0.0
var next_gate := 1                  # gates 1..3 are checkpoints, 0 is start/finish
var last_safe_xform: Transform3D
var _cam_dir := Vector3.FORWARD
var camera_follow_distance := 10.5
var _rng := RandomNumberGenerator.new()
var _route_points: Array[Vector3] = []
var _parked_model_index := 0


func _ready() -> void:
	_rng.seed = 2026
	_build_environment()
	_build_ground()
	_build_open_world_network()
	_build_open_world_scenery()
	_spawn_open_world_car()
	_build_camera()
	_build_hud()
	GameData.garage_changed.connect(_on_garage_changed)
	hud.show_message("OPEN WORLD\nExplore the connected roads. No laps, no boundaries.", 6.0)


# ------------------------------------------------------------ track maths --
func _make_route_points() -> Array[Vector3]:
	var points: Array[Vector3] = []
	match GameData.track_name:
		"mountain":
			points = [
				Vector3(-220, 0, -130), Vector3(-165, 0, -190), Vector3(-35, 0, -155),
				Vector3(70, 0, -205), Vector3(190, 0, -155), Vector3(235, 0, -45),
				Vector3(145, 0, 15), Vector3(220, 0, 135), Vector3(90, 0, 195),
				Vector3(-60, 0, 145), Vector3(-205, 0, 175), Vector3(-240, 0, 35)
			]
		"city":
			points = [
				Vector3(-230, 0, -160), Vector3(-85, 0, -160), Vector3(-25, 0, -85),
				Vector3(105, 0, -160), Vector3(220, 0, -125), Vector3(220, 0, 80),
				Vector3(130, 0, 155), Vector3(0, 0, 155), Vector3(-90, 0, 75),
				Vector3(-230, 0, 115), Vector3(-230, 0, -20), Vector3(-105, 0, -20)
			]
		"figure8":
			points = [
				Vector3(-220, 0, 0), Vector3(-145, 0, -145), Vector3(0, 0, 0),
				Vector3(145, 0, -145), Vector3(220, 0, 0), Vector3(145, 0, 145),
				Vector3(0, 0, 0), Vector3(-145, 0, 145)
			]
	return points


func _sample_route_raw(t: float) -> Vector3:
	if _route_points.is_empty():
		return Vector3(TRACK_A * cos(t), 0.0, TRACK_B * sin(t))
	var count := _route_points.size()
	var u := fposmod(t, TAU) / TAU * float(count)
	var index := floori(u)
	var blend := u - float(index)
	var p0 := _route_points[(index - 1 + count) % count]
	var p1 := _route_points[index % count]
	var p2 := _route_points[(index + 1) % count]
	var p3 := _route_points[(index + 2) % count]
	var blend2 := blend * blend
	var blend3 := blend2 * blend
	return 0.5 * ((2.0 * p1) + (-p0 + p2) * blend + (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * blend2 + (-p0 + 3.0 * p1 - 3.0 * p2 + p3) * blend3)


func track_pos(t: float, off: float = 0.0) -> Vector3:
	if _route_points.is_empty():
		return Vector3((TRACK_A + off) * cos(t), 0.0, (TRACK_B + off) * sin(t))
	var center := _sample_route_raw(t)
	if absf(off) > 0.001:
		center += track_tangent(t).cross(Vector3.UP).normalized() * off
	return center


func track_tangent(t: float) -> Vector3:
	if _route_points.is_empty():
		return Vector3(-TRACK_A * sin(t), 0.0, TRACK_B * cos(t)).normalized()
	var step := 0.001
	return (_sample_route_raw(t + step) - _sample_route_raw(t - step)).normalized()


## A transform that sits on the track with its +Z (car forward) along the road.
func track_xform(t: float, off: float = 0.0, y: float = 0.0) -> Transform3D:
	var p := track_pos(t, off) + Vector3(0, y, 0)
	return Transform3D(Basis.looking_at(-track_tangent(t), Vector3.UP), p)


# ---------------------------------------------------------- world building --
func _mat(color: Color, rough: float = 0.9, metal: float = 0.0) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.roughness = rough
	m.metallic = metal
	return m


func _build_environment() -> void:
	var sky_mat := ProceduralSkyMaterial.new()
	sky_mat.sky_top_color = Color(0.25, 0.45, 0.8)
	sky_mat.sky_horizon_color = Color(0.7, 0.8, 0.9)
	sky_mat.ground_horizon_color = Color(0.7, 0.8, 0.9)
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
	env.fog_light_color = Color(0.7, 0.8, 0.9)
	env.fog_density = 0.0012
	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)

	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50, -35, 0)
	sun.light_size = 2.0
	sun.light_energy = 1.2
	sun.shadow_enabled = true
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
	sun.directional_shadow_max_distance = 48.0
	sun.shadow_bias = 0.035
	sun.shadow_normal_bias = 1.0
	sun.shadow_blur = 2.0
	sun.shadow_opacity = 0.72
	add_child(sun)


func _build_ground() -> void:
	var body := StaticBody3D.new()
	var pm := PhysicsMaterial.new()
	pm.friction = 1.0
	body.physics_material_override = pm
	var cs := CollisionShape3D.new()
	var shape := BoxShape3D.new()
	shape.size = Vector3(2400, 2, 2400)
	cs.shape = shape
	cs.position = Vector3(0, -1, 0)
	body.add_child(cs)
	add_child(body)

	var mi := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = Vector2(2400, 2400)
	mi.mesh = plane
	var ground_material := StandardMaterial3D.new()
	ground_material.albedo_color = Color(0.78, 0.82, 0.72)
	ground_material.roughness = 1.0
	ground_material.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	var grass_texture := load("res://Texture/patchy-grass-and-dirt-2k.jpg") as Texture2D
	if grass_texture != null:
		ground_material.albedo_texture = grass_texture
		ground_material.uv1_scale = Vector3(105.0, 105.0, 1.0)
	else:
		push_error("REQUIRED GRASS TEXTURE MISSING: res://Texture/patchy-grass-and-dirt-2k.jpg")
	mi.material_override = ground_material
	add_child(mi)


## One smooth ribbon of triangles that follows the oval. [offset] moves it
## sideways, [width] is how wide it is. One mesh = one draw call (fast on phones).
func _ribbon(offset: float, width: float, color: Color, y: float, dashed: bool = false) -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var half := width * 0.5
	for i in SEGMENTS:
		if dashed and i % 2 == 1:
			continue
		var t0 := TAU * float(i) / SEGMENTS
		var t1 := TAU * float(i + 1) / SEGMENTS
		var c0 := track_pos(t0, offset)
		var c1 := track_pos(t1, offset)
		var n0 := track_tangent(t0).cross(Vector3.UP) * half
		var n1 := track_tangent(t1).cross(Vector3.UP) * half
		var a := c0 + n0 + Vector3(0, y, 0)
		var b := c0 - n0 + Vector3(0, y, 0)
		var c := c1 + n1 + Vector3(0, y, 0)
		var d := c1 - n1 + Vector3(0, y, 0)
		_tri(st, a, b, c)
		_tri(st, b, d, c)
	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	mi.material_override = _mat(color, 0.85)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)


func _tri(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3) -> void:
	# Godot draws the side whose vertices go clockwise. Make sure that's the top.
	var n := (b - a).cross(c - a)
	if n.y > 0.0:
		var tmp := b
		b = c
		c = tmp
	st.set_normal(Vector3.UP)
	st.add_vertex(a)
	st.set_normal(Vector3.UP)
	st.add_vertex(b)
	st.set_normal(Vector3.UP)
	st.add_vertex(c)



var _open_road_paths: Array = []


func _build_open_world_network() -> void:
	# Connected open-world street graph. Each road section is a BoxMesh so
	# it cannot disappear from SurfaceTool winding/back-face issues.
	_open_road_paths = [
		[Vector3(-520,0,0),Vector3(-360,0,0),Vector3(-180,0,0),Vector3(0,0,0),Vector3(180,0,0),Vector3(360,0,0),Vector3(520,0,0)],
		[Vector3(0,0,-520),Vector3(0,0,-350),Vector3(0,0,-180),Vector3(0,0,0),Vector3(0,0,180),Vector3(0,0,350),Vector3(0,0,520)],
		[Vector3(0,0,-180),Vector3(95,0,-235),Vector3(210,0,-285),Vector3(360,0,-285),Vector3(485,0,-220)],
		[Vector3(0,0,180),Vector3(-95,0,235),Vector3(-220,0,295),Vector3(-370,0,295),Vector3(-485,0,225)],
		[Vector3(180,0,0),Vector3(180,0,-95),Vector3(285,0,-95),Vector3(390,0,-95),Vector3(390,0,0),Vector3(390,0,105),Vector3(285,0,105),Vector3(180,0,105),Vector3(180,0,0)],
		[Vector3(-180,0,0),Vector3(-180,0,110),Vector3(-285,0,110),Vector3(-390,0,110),Vector3(-390,0,0),Vector3(-390,0,-110),Vector3(-285,0,-110),Vector3(-180,0,-110),Vector3(-180,0,0)],
		[Vector3(-520,0,-250),Vector3(-420,0,-330),Vector3(-300,0,-370),Vector3(-180,0,-330),Vector3(-95,0,-255),Vector3(0,0,-180)],
		[Vector3(0,0,350),Vector3(115,0,405),Vector3(245,0,435),Vector3(370,0,405),Vector3(520,0,330)]
	]
	for path in _open_road_paths:
		_add_open_road(path, 13.0)
	# Broad, flat junction surfaces join the intersecting road strips.
	for junction in [Vector3.ZERO,Vector3(180,0,0),Vector3(-180,0,0),Vector3(0,0,-180),Vector3(0,0,180)]:
		var junction_mesh := BoxMesh.new()
		junction_mesh.size = Vector3(26.0, 0.20, 26.0)
		var junction_instance := MeshInstance3D.new()
		junction_instance.name = "OpenWorld_Junction"
		junction_instance.mesh = junction_mesh
		junction_instance.position = junction + Vector3(0, 0.12, 0)
		junction_instance.material_override = _mat(Color(0.075, 0.078, 0.085), 0.92)
		junction_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(junction_instance)
	print("OPEN WORLD: road graph created; routes=", _open_road_paths.size())


func _add_open_road(points: Array, width: float) -> void:
	var asphalt_material := _mat(Color(0.075, 0.078, 0.085), 0.92)
	var marking_material := _mat(Color(0.92, 0.93, 0.88), 0.72)
	var center_material := _mat(Color(0.96, 0.72, 0.12), 0.72)
	for i in range(points.size() - 1):
		var a: Vector3 = points[i]
		var b: Vector3 = points[i + 1]
		var delta := b - a
		var segment_length := delta.length()
		if segment_length < 1.0:
			continue
		var direction := delta / segment_length
		var basis := Basis.looking_at(direction, Vector3.UP)
		var midpoint := (a + b) * 0.5

		var road_mesh := BoxMesh.new()
		road_mesh.size = Vector3(width, 0.20, segment_length + 0.6)
		var road_instance := MeshInstance3D.new()
		road_instance.name = "OpenWorld_RoadSegment"
		road_instance.mesh = road_mesh
		road_instance.transform = Transform3D(basis, midpoint + Vector3(0, 0.12, 0))
		road_instance.material_override = asphalt_material
		road_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(road_instance)

		# Solid white edge lines are separate thin boxes, safely above asphalt.
		for edge_sign_value in [-1.0, 1.0]:
			var edge_sign: float = float(edge_sign_value)
			var edge_mesh := BoxMesh.new()
			edge_mesh.size = Vector3(0.16, 0.025, segment_length)
			var edge_instance := MeshInstance3D.new()
			edge_instance.name = "OpenWorld_RoadEdge"
			edge_instance.mesh = edge_mesh
			var edge_local := Vector3(edge_sign * (width * 0.5 - 0.32), 0.235, 0)
			edge_instance.transform = Transform3D(basis, midpoint + basis * edge_local)
			edge_instance.material_override = marking_material
			edge_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			add_child(edge_instance)

		# Broken centre line follows each individual road segment.
		var dash_count := maxi(1, int(segment_length / 12.0))
		for dash in range(dash_count):
			if dash % 2 == 1:
				continue
			var dash_length := minf(4.2, segment_length / float(dash_count) * 0.72)
			var dash_mesh := BoxMesh.new()
			dash_mesh.size = Vector3(0.14, 0.025, dash_length)
			var dash_instance := MeshInstance3D.new()
			dash_instance.name = "OpenWorld_CentreDash"
			dash_instance.mesh = dash_mesh
			var dash_t := (float(dash) + 0.5) / float(dash_count)
			var dash_position := a.lerp(b, dash_t) + Vector3(0, 0.238, 0)
			dash_instance.transform = Transform3D(basis, dash_position)
			dash_instance.material_override = center_material
			dash_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			add_child(dash_instance)


func _add_open_triangle(st: SurfaceTool,a: Vector3,b: Vector3,c: Vector3) -> void:
	if (b-a).cross(c-a).y < 0.0:
		var swap := b
		b = c
		c = swap
	st.set_normal(Vector3.UP)
	st.add_vertex(a)
	st.set_normal(Vector3.UP)
	st.add_vertex(b)
	st.set_normal(Vector3.UP)
	st.add_vertex(c)


func _add_open_mesh(mesh: ArrayMesh,material: Material,node_name: String) -> void:
	var instance := MeshInstance3D.new()
	instance.name = node_name
	instance.mesh = mesh
	instance.material_override = material
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(instance)


func _build_open_world_scenery() -> void:
	var packed := ResourceLoader.load(TREE_MODEL_PATH) as PackedScene
	if packed == null:
		push_error("OPEN WORLD: uploaded tree GLB failed to load: " + TREE_MODEL_PATH)
		return

	var placements: Array[Vector3] = []
	for path in _open_road_paths:
		for segment in range(path.size() - 1):
			var a: Vector3 = path[segment]
			var b: Vector3 = path[segment + 1]
			var delta := b - a
			var length := delta.length()
			if length < 30.0:
				continue
			var side := delta.normalized().cross(Vector3.UP).normalized()
			var count := maxi(2, int(length / 38.0))
			for n in range(1, count):
				var base := a.lerp(b, float(n) / float(count))
				for side_sign_value in [-1.0, 1.0]:
					var side_sign: float = float(side_sign_value)
					var p := base + side * side_sign * _rng.randf_range(15.0, 21.0)
					var clear := true
					for prior in placements:
						if prior.distance_to(p) < 16.0:
							clear = false
							break
					if clear:
						placements.append(p)

	var created := 0
	for p in placements:
		var tree := packed.instantiate() as Node3D
		if tree == null:
			continue
		tree.name = "UploadedTree_%03d" % created
		tree.visible = true
		var bounds := _measure_vehicle_bounds(tree, Transform3D.IDENTITY)
		var up_rotation := Basis.IDENTITY
		var tree_scale := 1.0
		if bounds.size.length() > 0.01:
			if bounds.size.z > bounds.size.y * 1.35 and bounds.size.z >= bounds.size.x:
				up_rotation = Basis(Vector3.RIGHT, -PI * 0.5)
			elif bounds.size.x > bounds.size.y * 1.35 and bounds.size.x >= bounds.size.z:
				up_rotation = Basis(Vector3.FORWARD, PI * 0.5)
			var oriented_bounds: AABB = bounds * Transform3D(up_rotation, Vector3.ZERO)
			tree_scale = _rng.randf_range(8.0, 12.0) / maxf(oriented_bounds.size.y, 0.01)
		else:
			push_warning("OPEN WORLD: tree GLB has no measurable mesh bounds; using its imported scale.")

		var yaw := _rng.randf_range(0.0, TAU)
		var basis := Basis(Vector3.UP, yaw).scaled(Vector3.ONE * tree_scale) * up_rotation
		var final_bounds := _measure_vehicle_bounds(tree, Transform3D(basis, Vector3.ZERO))
		var ground_y := 0.0
		if final_bounds.size.length() > 0.01:
			ground_y = -final_bounds.position.y
		add_child(tree)
		tree.transform = Transform3D(basis, Vector3(p.x, ground_y, p.z))
		_set_geometry_shadow(tree, GeometryInstance3D.SHADOW_CASTING_SETTING_OFF)
		created += 1
	print("OPEN WORLD: uploaded tree GLB instantiated: ", created, " / ", placements.size())


func _spawn_open_world_car() -> void:
	car = CarScript.new()
	add_child(car)
	var direction := Vector3.RIGHT
	var start_position := Vector3(-430,0.58,0)
	last_safe_xform=Transform3D(Basis.looking_at(-direction,Vector3.UP),start_position)
	car.global_transform=last_safe_xform
	car.damaged.connect(_on_car_damaged)


func _build_imported_road_segments() -> bool:
	var packed := load(ROAD_MODEL_PATH) as PackedScene
	if packed == null:
		push_warning("Road GLB failed to load: " + ROAD_MODEL_PATH)
		return false
	var probe := packed.instantiate() as Node3D
	if probe == null:
		push_warning("Road GLB root is not Node3D")
		return false
	var bounds := _measure_vehicle_bounds(probe, Transform3D.IDENTITY)
	probe.free()
	if bounds.size.length() < 0.01 or bounds.size.x < 0.01 or bounds.size.z < 0.01:
		push_warning("Road GLB has no measurable width/length bounds")
		return false

	# GLB's internal orientation makes X the width, Y thickness, and Z length.
	var local_center := bounds.position + bounds.size * 0.5
	var width_scale := ROAD_W / maxf(bounds.size.x, 0.01)
	var thickness_scale := width_scale # Preserve the GLB's real vertical profile; never flatten the road.
	const ROAD_TILES := 96
	for i in ROAD_TILES:
		var t0 := TAU * float(i) / float(ROAD_TILES)
		var t1 := TAU * float(i + 1) / float(ROAD_TILES)
		var center := (track_pos(t0) + track_pos(t1)) * 0.5
		var tangent := track_tangent((t0 + t1) * 0.5)
		var segment_length := track_pos(t0).distance_to(track_pos(t1)) + 0.25
		var length_scale := segment_length / maxf(bounds.size.z, 0.01)
		var yaw := atan2(-tangent.x, -tangent.z)
		var basis := Basis(Vector3.UP, yaw).scaled(Vector3(width_scale, thickness_scale, length_scale))
		var road := packed.instantiate() as Node3D
		if road == null:
			continue
		road.name = "UploadedRoadTile_%03d" % i
		_set_geometry_shadow(road, GeometryInstance3D.SHADOW_CASTING_SETTING_OFF)
		add_child(road)
		var road_center := center + Vector3(0, 0.04, 0)
		road.transform = Transform3D(basis, road_center - basis * local_center)
	return true


func _set_geometry_shadow(node: Node, setting: int) -> void:
	if node is GeometryInstance3D:
		(node as GeometryInstance3D).cast_shadow = setting
	for child in node.get_children():
		_set_geometry_shadow(child, setting)


func _build_walls() -> void:
	var body := StaticBody3D.new()
	add_child(body)
	var wall_mat_a := _mat(Color(0.85, 0.1, 0.1))
	var wall_mat_b := _mat(Color(0.95, 0.95, 0.95))
	for i in SEGMENTS:
		var t0 := TAU * float(i) / SEGMENTS
		var t1 := TAU * float(i + 1) / SEGMENTS
		var p0 := track_pos(t0, WALL_OFFSET)
		var p1 := track_pos(t1, WALL_OFFSET)
		var mid := (p0 + p1) * 0.5
		var len := p0.distance_to(p1) + 0.6
		var xf := Transform3D(Basis.looking_at(p1 - p0, Vector3.UP), mid + Vector3(0, 0.7, 0))
		var cs := CollisionShape3D.new()
		var sh := BoxShape3D.new()
		sh.size = Vector3(1.0, 1.4, len)
		cs.shape = sh
		cs.transform = xf
		body.add_child(cs)
		var mi := MeshInstance3D.new()
		var bm := BoxMesh.new()
		bm.size = Vector3(1.0, 1.4, len)
		mi.mesh = bm
		mi.material_override = wall_mat_a if i % 2 == 0 else wall_mat_b
		mi.transform = xf
		mi.set_meta("track_wall_segment", i)
		add_child(mi)


func _multimesh(mesh: Mesh, mat: Material, xforms: Array[Transform3D]) -> void:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = mesh
	mm.instance_count = xforms.size()
	for i in xforms.size():
		mm.set_instance_transform(i, xforms[i])
	var inst := MultiMeshInstance3D.new()
	inst.multimesh = mm
	inst.material_override = mat
	add_child(inst)


func _build_scenery() -> void:
	var static_tree := ResourceLoader.load(TREE_MODEL_PATH) as PackedScene
	# Accept the hyphenated uploaded filename too; this repo currently uses underscore.
	var animated_path := "res://assets/trees/tree-animate.glb"
	if not ResourceLoader.exists(animated_path):
		animated_path = TREE_ANIMATED_MODEL_PATH
	var animated_tree := ResourceLoader.load(animated_path) as PackedScene
	if static_tree == null and animated_tree == null:
		push_warning("Could not load uploaded trees from assets/trees")
		return

	const TREE_COUNT := 88
	for i in TREE_COUNT:
		var t := TAU * float(i) / float(TREE_COUNT) + _rng.randf_range(-0.018, 0.018)
		var side := -1.0 if i % 2 == 0 else 1.0
		var offset := side * _rng.randf_range(ROAD_W * 0.5 + 7.0, ROAD_W * 0.5 + 22.0)
		var p := track_pos(t, offset) + Vector3(0, 0.02, 0)
		var packed := static_tree
		if animated_tree != null and (i % 10 == 0 or static_tree == null):
			packed = animated_tree
		var tree := packed.instantiate() as Node3D
		if tree == null:
			continue
		tree.name = "UploadedTree_%03d" % i
		var bounds := _measure_vehicle_bounds(tree, Transform3D.IDENTITY)
		if bounds.size.length() < 0.01:
			tree.free()
			continue

		# Rotate Z-up/X-up exports into Godot Y-up, then ground from the
		# rotated bounds so imported trees don't get culled as flat objects.
		var up_rotation := Basis.IDENTITY
		if bounds.size.z > bounds.size.y * 1.35 and bounds.size.z >= bounds.size.x:
			up_rotation = Basis(Vector3.RIGHT, -PI * 0.5)
		elif bounds.size.x > bounds.size.y * 1.35 and bounds.size.x >= bounds.size.z:
			up_rotation = Basis(Vector3.FORWARD, PI * 0.5)
		var oriented_bounds: AABB = bounds * Transform3D(up_rotation, Vector3.ZERO)
		var target_height := _rng.randf_range(8.0, 12.0)
		var tree_scale := target_height / maxf(oriented_bounds.size.y, 0.01)
		var yaw := _rng.randf_range(0.0, TAU)
		var basis := Basis(Vector3.UP, yaw).scaled(Vector3.ONE * tree_scale) * up_rotation
		# Calculate the final transformed mesh bounds and place the lowest
		# point on the terrain; don't rely on the GLB's source pivot.
		var final_bounds: AABB = _measure_vehicle_bounds(tree, Transform3D(basis, Vector3.ZERO))
		if final_bounds.size.length() < 0.01:
			tree.free()
			continue
		var ground_anchor := Vector3(
			final_bounds.position.x + final_bounds.size.x * 0.5,
			final_bounds.position.y,
			final_bounds.position.z + final_bounds.size.z * 0.5
		)
		add_child(tree)
		tree.transform = Transform3D(basis, p - ground_anchor)
		if packed == animated_tree:
			_start_tree_animation(tree)


func _start_tree_animation(node: Node) -> void:
	if node is AnimationPlayer:
		var player := node as AnimationPlayer
		for animation_name in player.get_animation_list():
			if animation_name != "RESET":
				player.play(animation_name)
				return
	for child in node.get_children():
		_start_tree_animation(child)

## Crates and parked cars you can smash into (they are real physics objects).
func _build_obstacles() -> void:
	var crate_mat := _mat(Color(0.6, 0.4, 0.2))
	var stack_ts := [0.35, 0.8, 1.3, 1.9, 2.4, 2.9, 3.5, 4.0, 4.6, 5.2, 5.7, 6.1]
	for k in stack_ts.size():
		var t: float = stack_ts[k]
		var side := 1.0 if k % 2 == 0 else -1.0
		var base := track_xform(t, side * 10.5, 0.0)
		for level in 3:
			for j in (3 - level):
				var local := Vector3((j - (2 - level) * 0.5) * 1.05, 0.5 + level * 1.02, 0)
				_make_crate(base.origin + base.basis * local, base.basis, crate_mat)

	var colors := [Color(0.9, 0.9, 0.9), Color(0.7, 0.1, 0.1), Color(0.1, 0.25, 0.7),
		Color(0.9, 0.7, 0.1), Color(0.2, 0.2, 0.2), Color(0.1, 0.5, 0.3)]
	var car_ts := [0.7, 1.7, 2.7, 3.7, 4.9, 5.9]
	for k in car_ts.size():
		var side := -1.0 if k % 2 == 0 else 1.0
		var xf := track_xform(car_ts[k], side * 5.5, 0.0)
		_make_parked_car(xf, colors[k])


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


func _make_parked_car(xf: Transform3D, _color: Color) -> void:
	var rb := RigidBody3D.new()
	rb.mass = 700.0
	var cs := CollisionShape3D.new()
	var sh := BoxShape3D.new()
	sh.size = Vector3(2.0, 1.1, 4.5)
	cs.shape = sh
	cs.position.y = 0.55
	rb.add_child(cs)

	var model_path: String = PARKED_MODEL_PATHS[_parked_model_index % PARKED_MODEL_PATHS.size()]
	_parked_model_index += 1
	var packed := ResourceLoader.load(model_path) as PackedScene
	if packed != null:
		var model := packed.instantiate() as Node3D
		if model != null:
			model.name = "ParkedImportedVehicle"
			rb.add_child(model)
			var bounds := _measure_vehicle_bounds(model, Transform3D.IDENTITY)
			if bounds.size.length() > 0.01:
				var fit := minf(5.2 / maxf(bounds.size.z, 0.01), 2.3 / maxf(bounds.size.x, 0.01))
				fit = minf(fit, 2.05 / maxf(bounds.size.y, 0.01))
				model.scale = Vector3.ONE * fit
				# Parked vehicles rest on the ground plane, not above it.
				model.position.y = -bounds.position.y * fit
	else:
		push_warning("Could not load parked vehicle model: " + model_path)
	add_child(rb)
	rb.global_transform = xf


func _measure_vehicle_bounds(node: Node3D, parent_xform: Transform3D) -> AABB:
	var combined := AABB()
	var found := false
	var node_xform := parent_xform * node.transform
	if node is MeshInstance3D and node.mesh != null:
		combined = node.mesh.get_aabb() * node_xform
		found = true
	for child in node.get_children():
		if child is Node3D:
			var child_bounds := _measure_vehicle_bounds(child, node_xform)
			if child_bounds.size.length() > 0.001:
				combined = combined.merge(child_bounds) if found else child_bounds
				found = true
	return combined if found else AABB()


func _build_gates() -> void:
	var gate_ts := [PI * 0.5, PI, PI * 1.5, TAU]
	for i in gate_ts.size():
		var xf := track_xform(gate_ts[i])
		var holder := Node3D.new()
		holder.transform = xf
		add_child(holder)

		var mat := StandardMaterial3D.new()
		mat.albedo_color = Color(0.1, 1.0, 0.4)
		mat.emission_enabled = true
		mat.emission = Color(0.1, 1.0, 0.4)
		mat.emission_energy_multiplier = 1.5
		if i == 0:
			mat.albedo_color = Color(1, 1, 1)
			mat.emission = Color(1, 1, 1)
		gate_mats.append(mat)

		var half := ROAD_W * 0.5 + 1.0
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

		var area := Area3D.new()
		var cs := CollisionShape3D.new()
		var sh := BoxShape3D.new()
		sh.size = Vector3(ROAD_W + 4.0, 8.0, 2.0)
		cs.shape = sh
		cs.position = Vector3(0, 4.0, 0)
		area.add_child(cs)
		holder.add_child(area)
		area.body_entered.connect(_on_gate_entered.bind(i))
		gates.append(area)
	_update_gate_colors()


func _update_gate_colors() -> void:
	for i in gate_mats.size():
		var target := (not lap_running and i == 0) or (lap_running and i == next_gate % 4)
		var c := Color(1.0, 0.85, 0.1) if target else Color(0.1, 0.9, 0.4)
		if i == 0 and not target:
			c = Color(1, 1, 1)
		gate_mats[i].albedo_color = c
		gate_mats[i].emission = c
		gate_mats[i].emission_energy_multiplier = 3.0 if target else 1.0


func _spawn_car() -> void:
	car = CarScript.new()
	add_child(car)
	last_safe_xform = track_xform(PI * 0.5 - 0.05, 0.0, 0.58)
	car.global_transform = last_safe_xform
	car.damaged.connect(_on_car_damaged)


func _build_camera() -> void:
	camera = Camera3D.new()
	camera.fov = 54.0
	camera.far = 900.0
	add_child(camera)
	camera.current = true
	_cam_dir = car.global_transform.basis.z
	_cam_dir.y = 0.0
	_cam_dir = _cam_dir.normalized()
	# Start the camera at its final chase position immediately; do not begin
	# from world origin where the player can appear to be missing.
	var initial_target: Vector3 = car.global_position - _cam_dir * camera_follow_distance + Vector3(0, 1.8, 0)
	camera.global_position = initial_target
	camera.look_at(car.global_position + _cam_dir * 1.6 + Vector3(0, 0.8, 0), Vector3.UP)


func _build_hud() -> void:
	hud = HudScript.new()
	add_child(hud)
	hud.garage_toggled.connect(_on_garage_toggled)
	hud.reset_pressed.connect(reset_car)
	hud.repair_pressed.connect(_on_repair)
	hud.camera_distance_changed.connect(_on_camera_distance_changed)


# --------------------------------------------------------------- game loop --
func _physics_process(delta: float) -> void:
	var steer: float = Input.get_axis("steer_left","steer_right")+hud.steer
	var gas: float = maxf(Input.get_action_strength("accelerate"),hud.gas)
	var brk: float = maxf(Input.get_action_strength("brake"),hud.brake)
	car.steer_input=clampf(steer,-1.0,1.0)
	car.throttle_input=gas
	car.brake_input=brk
	car.handbrake_input=Input.is_action_pressed("handbrake")
	if Input.is_action_just_pressed("reset_car"):
		reset_car()
	if car.global_transform.basis.y.y<0.2 and car.linear_velocity.length()<2.0:
		hud.show_message("Upside down? Tap RESET (or press R)",1.0)
	_update_camera(delta)
	hud.set_speed(car.speed_kmh())
	hud.set_damage(car.damage)
	hud.set_money(GameData.money)
	hud.set_lap(0.0,false)


func _update_camera(delta: float) -> void:
	var fwd: Vector3 = car.global_transform.basis.z
	fwd.y = 0.0
	if fwd.length() < 0.01:
		fwd = _cam_dir
	fwd = fwd.normalized()
	_cam_dir = _cam_dir.lerp(fwd, clampf(5.0 * delta, 0.0, 1.0)).normalized()
	var dist := camera_follow_distance
	var target_pos: Vector3 = car.global_position - _cam_dir * dist + Vector3(0, 1.8, 0)
	camera.global_position = camera.global_position.lerp(target_pos, clampf(5.5 * delta, 0.0, 1.0))
	camera.look_at(car.global_position + _cam_dir * 1.6 + Vector3(0, 0.8, 0), Vector3.UP)
	# Keep FOV constant: zoom pumping caused the previous in/out camera shake.
	camera.fov = 54.0


# ------------------------------------------------------------- race rules --
func _on_gate_entered(body: Node, index: int) -> void:
	if body != car:
		return
	if index == 0:
		if lap_running and next_gate == 4:
			_finish_lap()
		elif not lap_running:
			hud.show_message("GO!  Hit the gates in order", 2.5)
		if not lap_running or next_gate == 4:
			lap_running = true
			lap_time = 0.0
			next_gate = 1
			last_safe_xform = track_xform(PI * 0.5, 0.0, 0.58)
	elif lap_running and index == next_gate:
		next_gate += 1
		last_safe_xform = track_xform([0.0, PI, PI * 1.5, TAU][index], 0.0, 0.58)
		hud.show_message("Checkpoint %d / 3" % index, 1.5)
	# gate 3 (index 3) is at TAU; after it the next target is the start line again
	if next_gate == 4:
		hud.show_message("Final stretch - cross the white line!", 2.0)
	_update_gate_colors()


func _finish_lap() -> void:
	var bonus := int(maxf(0.0, PAR_TIME - lap_time) * BONUS_PER_SECOND)
	var prize := BASE_PRIZE + bonus
	GameData.add_money(prize)
	var mins := int(lap_time) / 60
	var secs := fmod(lap_time, 60.0)
	hud.show_message("LAP COMPLETE  %d:%05.2f\nYou won %s" % [mins, secs, GameData.format_ksh(prize)], 5.0)


func reset_car() -> void:
	var xf := last_safe_xform
	PhysicsServer3D.body_set_state(car.get_rid(), PhysicsServer3D.BODY_STATE_TRANSFORM, xf)
	PhysicsServer3D.body_set_state(car.get_rid(), PhysicsServer3D.BODY_STATE_LINEAR_VELOCITY, Vector3.ZERO)
	PhysicsServer3D.body_set_state(car.get_rid(), PhysicsServer3D.BODY_STATE_ANGULAR_VELOCITY, Vector3.ZERO)
	car.steering = 0.0
	_cam_dir = xf.basis.z


# ------------------------------------------------------------ UI callbacks --
func _on_car_damaged(total: float) -> void:
	
	if total >= 100.0:
		hud.show_message("Car wrecked! Open the GARAGE to repair", 3.0)


func _on_garage_toggled(is_open: bool) -> void:
	get_tree().paused = is_open


func _on_garage_changed() -> void:
	car.apply_upgrades()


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


func _on_camera_distance_changed(value: float) -> void:
	camera_follow_distance = clampf(value, 7.0, 20.0)

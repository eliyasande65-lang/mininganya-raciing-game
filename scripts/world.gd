extends Node3D
## The world: a smooth race route, side roads that cross it at junctions,
## roadside lamps, a small town, and a huge forest all around.
## Everything is built from code. The route is stored as a table of points that
## are evenly spaced along the road, so "t" (0..TAU) is distance around the lap.

const ROAD_W := 14.0
const SIDE_W := 11.0
const N := 900                          # points in the route table
const USE_ROAD_MODEL_TEXTURE := true    # use an asphalt texture from the street .glb when it has one

const ASPHALT_SHADER := """
shader_type spatial;
render_mode diffuse_burley;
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
	float broad = noise2(p * 0.05);
	float grain = noise2(p * 7.0);
	float speck = step(0.93, noise2(p * 23.0));
	vec3 c = vec3(0.11, 0.11, 0.125) * (0.85 + 0.3 * broad) * (0.9 + 0.2 * grain);
	c += speck * 0.07;
	ALBEDO = c;
	ROUGHNESS = 0.92;
}
"""

var pts := PackedVector3Array()         # route centre line (evenly spaced)
var tans := PackedVector3Array()
var kappa := PackedFloat32Array()       # curvature (1 / radius) at each point
var lap_length := 0.0
var side_roads: Array = []              # each: {"a": Vector3, "b": Vector3}
var junctions: Array[Vector3] = []
var road_samples: Array[Vector3] = []   # points all along every road (for clearance)
var bounds := Rect2()
var _rng := RandomNumberGenerator.new()
var _block_tree := {}                   # grid cell -> true when too close to a road
var _block_house := {}
var quality := 2                        # 0 low, 1 medium, 2 high (set by main.gd before build)
var _road_cells := {}                   # 20 m cells that contain road (fast 'is this near a road?')
var _near_zone := {}                    # cells within ~160 m of a road (detailed trees go here)
var _tree_asset := {}                   # prepared tree.glb pieces


# ----------------------------------------------------------------- routes --
func _control_points(id: String) -> Array[Vector3]:
	var p: Array[Vector3] = []
	match id:
		"oval":
			for i in 24:
				var a := TAU * float(i) / 24.0
				p.append(Vector3(300.0 * cos(a), 0, 220.0 * sin(a)))
		"mountain":
			p = [Vector3(-300, 0, -170), Vector3(-215, 0, -255), Vector3(-45, 0, -205), Vector3(90, 0, -275),
				Vector3(250, 0, -205), Vector3(335, 0, -45), Vector3(295, 0, 55), Vector3(345, 0, 170),
				Vector3(130, 0, 250), Vector3(-70, 0, 190), Vector3(-270, 0, 235), Vector3(-330, 0, 40)]
		"figure8":
			p = [Vector3(-300, 0, 0), Vector3(-210, 0, -150), Vector3(-80, 0, -120), Vector3(80, 0, 120),
				Vector3(210, 0, 150), Vector3(300, 0, 0), Vector3(210, 0, -150), Vector3(80, 0, -120),
				Vector3(-80, 0, 120), Vector3(-210, 0, 150)]
		_:   # "town"
			p = [Vector3(-330, 0, -215), Vector3(-170, 0, -270), Vector3(20, 0, -235), Vector3(185, 0, -290),
				Vector3(340, 0, -215), Vector3(405, 0, -70), Vector3(330, 0, 55), Vector3(375, 0, 190),
				Vector3(250, 0, 285), Vector3(90, 0, 235), Vector3(-65, 0, 295), Vector3(-215, 0, 240),
				Vector3(-350, 0, 160), Vector3(-405, 0, 10), Vector3(-370, 0, -110)]
	return p


## Side roads as fractions along the lap: [from, to, spur_out_start, spur_out_end]
func _side_defs(id: String) -> Array:
	match id:
		"oval":
			return [[0.10, 0.60, 90.0, 90.0], [0.35, 0.85, 90.0, 90.0]]
		"mountain":
			return [[0.08, 0.58, 80.0, 80.0], [0.30, 0.83, 80.0, 80.0]]
		"figure8":
			return [[0.12, 0.62, 90.0, 90.0], [0.38, 0.88, 90.0, 90.0]]
		_:
			return [[0.04, 0.54, 110.0, 110.0], [0.18, 0.69, 110.0, 110.0], [0.32, 0.84, 110.0, 110.0],
				[0.44, 0.95, 110.0, 110.0]]


func _catmull(p0: Vector3, p1: Vector3, p2: Vector3, p3: Vector3, t: float) -> Vector3:
	var t2 := t * t
	var t3 := t2 * t
	return 0.5 * ((2.0 * p1) + (-p0 + p2) * t + (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * t2 + (-p0 + 3.0 * p1 - 3.0 * p2 + p3) * t3)


func _build_route(id: String) -> void:
	var cps := _control_points(id)
	var count := cps.size()
	var dense := PackedVector3Array()
	var per := 40
	for i in count:
		var p0 := cps[(i - 1 + count) % count]
		var p1 := cps[i]
		var p2 := cps[(i + 1) % count]
		var p3 := cps[(i + 2) % count]
		for k in per:
			dense.append(_catmull(p0, p1, p2, p3, float(k) / float(per)))
	# measure and resample at even spacing
	var m := dense.size()
	var cum := PackedFloat32Array()
	cum.resize(m + 1)
	for i in m:
		cum[i + 1] = cum[i] + dense[i].distance_to(dense[(i + 1) % m])
	lap_length = cum[m]
	pts.resize(N)
	var j := 0
	for i in N:
		var target := lap_length * float(i) / float(N)
		while j < m - 1 and cum[j + 1] < target:
			j += 1
		var seg := maxf(cum[j + 1] - cum[j], 0.0001)
		var f := (target - cum[j]) / seg
		pts[i] = dense[j].lerp(dense[(j + 1) % m], f)
	tans.resize(N)
	for i in N:
		tans[i] = (pts[(i + 1) % N] - pts[(i - 1 + N) % N]).normalized()
	var raw := PackedFloat32Array()
	raw.resize(N)
	var ds := lap_length / float(N)
	for i in N:
		var a := tans[(i - 2 + N) % N]
		var b := tans[(i + 2) % N]
		raw[i] = acos(clampf(a.dot(b), -1.0, 1.0)) / (4.0 * ds)
	kappa.resize(N)
	for i in N:      # smooth it a little
		var s := 0.0
		for k in range(-6, 7):
			s += raw[(i + k + N) % N]
		kappa[i] = s / 13.0


# ---- route access (t is 0..TAU = one lap) ----
func _idx(t: float) -> float:
	return fposmod(t, TAU) / TAU * float(N)


func pos_at(t: float) -> Vector3:
	var u := _idx(t)
	var i := int(floor(u))
	return pts[i % N].lerp(pts[(i + 1) % N], u - float(i))


func tangent_at(t: float) -> Vector3:
	var u := _idx(t)
	var i := int(floor(u))
	return tans[i % N].lerp(tans[(i + 1) % N], u - float(i)).normalized()


func curvature_at(t: float) -> float:
	var u := _idx(t)
	var i := int(floor(u))
	return lerpf(kappa[i % N], kappa[(i + 1) % N], u - float(i))


## sideways direction (positive offsets move to this side)
func normal_at(t: float) -> Vector3:
	return tangent_at(t).cross(Vector3.UP).normalized()


## Which part of the lap is [p] closest to? [hint] makes it fast and stops it
## jumping to another stretch of road at crossings.
func nearest_t(p: Vector3, hint: float = -1.0) -> float:
	var best := 0
	var best_d := INF
	if hint < 0.0:
		for i in N:
			var d := Vector2(pts[i].x - p.x, pts[i].z - p.z).length_squared()
			if d < best_d:
				best_d = d
				best = i
	else:
		var c := int(round(_idx(hint)))
		for k in range(-45, 46):
			var i := (c + k + N * 4) % N
			var d := Vector2(pts[i].x - p.x, pts[i].z - p.z).length_squared()
			if d < best_d:
				best_d = d
				best = i
	return float(best) / float(N) * TAU


# ------------------------------------------------------------------ build --
## Builds everything, a piece per frame so the phone never freezes, and reports progress.
func build(id: String, ground_material: Material, progress: Callable = Callable()) -> void:
	_rng.seed = 7777
	_report(progress, "Planning the roads...", 0.05)
	_build_route(id)
	_build_side_roads(id)
	_compute_bounds()
	_index_roads()
	await get_tree().process_frame
	_report(progress, "Laying the ground...", 0.15)
	_build_ground(ground_material)
	await get_tree().process_frame
	_report(progress, "Paving roads and junctions...", 0.3)
	_build_roads()
	await get_tree().process_frame
	_report(progress, "Lamps and houses...", 0.45)
	_build_lamps()
	_build_town()
	await get_tree().process_frame
	_report(progress, "Planting the forest...", 0.6)
	_build_forest()
	await get_tree().process_frame
	_report(progress, "Mountains on the horizon...", 0.85)
	_build_mountains()
	_build_boundary()
	await get_tree().process_frame


func _report(progress: Callable, text: String, amount: float) -> void:
	if progress.is_valid():
		progress.call(text, amount)


func _build_side_roads(id: String) -> void:
	side_roads.clear()
	junctions.clear()
	for d in _side_defs(id):
		var a := pos_at(float(d[0]) * TAU)
		var b := pos_at(float(d[1]) * TAU)
		var dir := (b - a).normalized()
		var a2 := a - dir * float(d[2])
		var b2 := b + dir * float(d[3])
		side_roads.append({"a": a2, "b": b2, "ja": a, "jb": b})
		junctions.append(a)
		junctions.append(b)
	# where side roads cross each other
	for i in side_roads.size():
		for k in range(i + 1, side_roads.size()):
			var x = _segment_cross(side_roads[i]["a"], side_roads[i]["b"], side_roads[k]["a"], side_roads[k]["b"])
			if x != null:
				junctions.append(x)
	if id == "figure8":
		var self_cross = _route_self_cross()
		if self_cross != null:
			junctions.append(self_cross)


func _segment_cross(a: Vector3, b: Vector3, c: Vector3, d: Vector3):
	var r := Vector2(b.x - a.x, b.z - a.z)
	var s := Vector2(d.x - c.x, d.z - c.z)
	var den := r.cross(s)
	if absf(den) < 0.0001:
		return null
	var qp := Vector2(c.x - a.x, c.z - a.z)
	var t := qp.cross(s) / den
	var u := qp.cross(r) / den
	if t < 0.0 or t > 1.0 or u < 0.0 or u > 1.0:
		return null
	return Vector3(a.x + r.x * t, 0.0, a.z + r.y * t)


func _route_self_cross():
	for i in range(0, N, 3):
		for k in range(i + 60, N, 3):
			if absi(i - k) > N - 60:
				continue
			var x = _segment_cross(pts[i], pts[(i + 3) % N], pts[k % N], pts[(k + 3) % N])
			if x != null:
				return x
	return null


func _compute_bounds() -> void:
	var mn := Vector2(INF, INF)
	var mx := Vector2(-INF, -INF)
	for p in pts:
		mn = Vector2(minf(mn.x, p.x), minf(mn.y, p.z))
		mx = Vector2(maxf(mx.x, p.x), maxf(mx.y, p.z))
	for s in side_roads:
		for key in ["a", "b"]:
			var p: Vector3 = s[key]
			mn = Vector2(minf(mn.x, p.x), minf(mn.y, p.z))
			mx = Vector2(maxf(mx.x, p.x), maxf(mx.y, p.z))
	bounds = Rect2(mn, mx - mn)


func _cell(p: Vector3, size: float) -> Vector2i:
	return Vector2i(int(floor(p.x / size)), int(floor(p.z / size)))


func _mark(p: Vector3) -> void:
	var z := _cell(p, 40.0)
	for dx in range(-4, 5):
		for dz in range(-4, 5):
			_near_zone[Vector2i(z.x + dx, z.y + dz)] = true
	var c := _cell(p, 10.0)
	for dx in range(-1, 2):
		for dz in range(-1, 2):
			_block_tree[Vector2i(c.x + dx, c.y + dz)] = true
	var h := _cell(p, 20.0)
	for dx in range(-2, 3):
		for dz in range(-2, 3):
			_block_house[Vector2i(h.x + dx, h.y + dz)] = true


func _index_roads() -> void:
	road_samples.clear()
	_road_cells.clear()
	for p in pts:
		_mark(p)
	for s in side_roads:
		var a: Vector3 = s["a"]
		var b: Vector3 = s["b"]
		var len := a.distance_to(b)
		var steps := int(len / 6.0) + 1
		for i in steps + 1:
			var p := a.lerp(b, float(i) / float(steps))
			road_samples.append(p)
			_mark(p)
	for p in pts:
		road_samples.append(p)
	for q in road_samples:
		_road_cells[_cell(q, 20.0)] = true


func _near_road(p: Vector3, clearance: float) -> bool:
	# grid lookup (about as exact as needed, and thousands of times faster)
	var c := _cell(p, 20.0)
	var n := int(ceil(clearance / 20.0))
	for dx in range(-n, n + 1):
		for dz in range(-n, n + 1):
			if _road_cells.has(Vector2i(c.x + dx, c.y + dz)):
				return true
	return false


# -------------------------------------------------------------- materials --
func _mat(color: Color, rough: float = 0.9, metal: float = 0.0) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.roughness = rough
	m.metallic = metal
	return m


func _build_ground(ground_material: Material) -> void:
	var body := StaticBody3D.new()
	var pm := PhysicsMaterial.new()
	pm.friction = 1.0
	body.physics_material_override = pm
	var cs := CollisionShape3D.new()
	var shape := BoxShape3D.new()
	shape.size = Vector3(4000, 2, 4000)
	cs.shape = shape
	cs.position = Vector3(0, -1, 0)
	body.add_child(cs)
	add_child(body)

	var mi := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = Vector2(9000, 9000)
	mi.mesh = plane
	if ground_material != null:
		mi.material_override = ground_material
	else:
		mi.material_override = _mat(Color(0.22, 0.45, 0.2), 1.0)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)


# ----------------------------------------------------------------- roads --
func _tri(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3) -> void:
	# Godot draws the side whose vertices go clockwise: make sure that's the top.
	if (b - a).cross(c - a).y > 0.0:
		var tmp := b
		b = c
		c = tmp
	for v in [a, b, c]:
		st.set_normal(Vector3.UP)
		st.add_vertex(v)


func _quad(st: SurfaceTool, p0: Vector3, p1: Vector3, n0: Vector3, n1: Vector3, half: float, y: float) -> void:
	var a := p0 + n0 * half + Vector3(0, y, 0)
	var b := p0 - n0 * half + Vector3(0, y, 0)
	var c := p1 + n1 * half + Vector3(0, y, 0)
	var d := p1 - n1 * half + Vector3(0, y, 0)
	_tri(st, a, b, c)
	_tri(st, b, d, c)


func _near_junction(p: Vector3, r: float) -> bool:
	for j in junctions:
		if Vector2(j.x - p.x, j.z - p.z).length_squared() < r * r:
			return true
	return false


func _add_mesh(st: SurfaceTool, color: Color, shadow: bool = false, material: Material = null) -> void:
	var mesh := st.commit()
	if mesh == null or mesh.get_surface_count() == 0:
		return
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = material if material != null else _mat(color, 0.85)
	if not shadow:
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)


func _build_roads() -> void:
	# ---- route tarmac + markings (markings stop at junctions) ----
	var tar := SurfaceTool.new(); tar.begin(Mesh.PRIMITIVE_TRIANGLES)
	var edge := SurfaceTool.new(); edge.begin(Mesh.PRIMITIVE_TRIANGLES)
	var dash := SurfaceTool.new(); dash.begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in N:
		var k := (i + 1) % N
		var n0 := tans[i].cross(Vector3.UP).normalized()
		var n1 := tans[k].cross(Vector3.UP).normalized()
		_quad(tar, pts[i], pts[k], n0, n1, ROAD_W * 0.5, 0.06)
		var mid := pts[i].lerp(pts[k], 0.5)
		if _near_junction(mid, 13.0):
			continue
		for side in [-1.0, 1.0]:
			var o: float = side * (ROAD_W * 0.5 - 0.6)
			_quad(edge, pts[i] + n0 * o, pts[k] + n1 * o, n0, n1, 0.2, 0.08)
		if (i / 2) % 2 == 0:
			_quad(dash, pts[i], pts[k], n0, n1, 0.15, 0.09)
	var road_mat := _road_material()
	_add_mesh(tar, Color(0.13, 0.13, 0.15), false, road_mat)
	_add_mesh(edge, Color(0.95, 0.95, 0.95))
	_add_mesh(dash, Color(0.95, 0.8, 0.1))

	# ---- side roads (a little higher so they cover the route's lines at junctions) ----
	var s_tar := SurfaceTool.new(); s_tar.begin(Mesh.PRIMITIVE_TRIANGLES)
	var s_edge := SurfaceTool.new(); s_edge.begin(Mesh.PRIMITIVE_TRIANGLES)
	var s_dash := SurfaceTool.new(); s_dash.begin(Mesh.PRIMITIVE_TRIANGLES)
	var s_zebra := SurfaceTool.new(); s_zebra.begin(Mesh.PRIMITIVE_TRIANGLES)
	for sr in side_roads:
		var a: Vector3 = sr["a"]
		var b: Vector3 = sr["b"]
		var dir := (b - a).normalized()
		var nrm := dir.cross(Vector3.UP).normalized()
		_quad(s_tar, a, b, nrm, nrm, SIDE_W * 0.5, 0.075)
		var len := a.distance_to(b)
		var step := 3.0
		var count := int(len / step)
		for i in count:
			var p0 := a + dir * (float(i) * step)
			var p1 := a + dir * (float(i + 1) * step)
			var mid := (p0 + p1) * 0.5
			if _near_junction(mid, 11.0):
				continue
			for side in [-1.0, 1.0]:
				var o: float = side * (SIDE_W * 0.5 - 0.5)
				_quad(s_edge, p0 + nrm * o, p1 + nrm * o, nrm, nrm, 0.18, 0.095)
			if i % 2 == 0:
				_quad(s_dash, p0, p1, nrm, nrm, 0.13, 0.1)
		# zebra crossings next to each junction on this road
		for j in junctions:
			var along := (j - a).dot(dir)
			if along < 0.0 or along > len:
				continue
			var off := (j - a) - dir * along
			if off.length() > 3.0:
				continue
			for end in [-1.0, 1.0]:
				var base: Vector3 = a + dir * (along + end * (ROAD_W * 0.5 + 3.0))
				for st in 7:
					var o2: float = (float(st) - 3.0) * 1.4
					_zebra_stripe(s_zebra, base + nrm * o2, dir, nrm)
	_add_mesh(s_tar, Color(0.14, 0.14, 0.16), false, road_mat)
	_add_mesh(s_edge, Color(0.95, 0.95, 0.95))
	_add_mesh(s_dash, Color(0.95, 0.8, 0.1))
	_add_mesh(s_zebra, Color(0.93, 0.93, 0.93))

	# round turn-around pads at the ends of the long spurs
	var pad := SurfaceTool.new(); pad.begin(Mesh.PRIMITIVE_TRIANGLES)
	for sr in side_roads:
		for key in ["a", "b"]:
			var c: Vector3 = sr[key]
			for s in 20:
				var a0 := TAU * float(s) / 20.0
				var a1 := TAU * float(s + 1) / 20.0
				_tri(pad, c + Vector3(0, 0.07, 0), c + Vector3(cos(a0), 0, sin(a0)) * 11.0 + Vector3(0, 0.07, 0),
					c + Vector3(cos(a1), 0, sin(a1)) * 11.0 + Vector3(0, 0.07, 0))
	_add_mesh(pad, Color(0.14, 0.14, 0.16), false, road_mat)


func _zebra_stripe(st: SurfaceTool, c: Vector3, dir: Vector3, nrm: Vector3) -> void:
	var h := 0.45
	var l := 1.3
	var y := Vector3(0, 0.11, 0)
	_tri(st, c - nrm * h - dir * l + y, c + nrm * h - dir * l + y, c + nrm * h + dir * l + y)
	_tri(st, c - nrm * h - dir * l + y, c + nrm * h + dir * l + y, c - nrm * h + dir * l + y)


# -------------------------------------------------------- lamps and town --
func _build_lamps() -> void:
	var poles: Array[Transform3D] = []
	var heads: Array[Transform3D] = []
	for i in range(0, N, 24):
		var side := 1.0 if (i / 24) % 2 == 0 else -1.0
		var n := tans[i].cross(Vector3.UP).normalized()
		var p := pts[i] + n * side * (ROAD_W * 0.5 + 3.0)
		if _near_junction(p, 18.0):
			continue
		poles.append(Transform3D(Basis(), p + Vector3(0, 4.0, 0)))
		heads.append(Transform3D(Basis(), p + Vector3(0, 8.1, 0)))
	var pole_mesh := CylinderMesh.new()
	pole_mesh.top_radius = 0.1
	pole_mesh.bottom_radius = 0.16
	pole_mesh.height = 8.0
	var head_mesh := BoxMesh.new()
	head_mesh.size = Vector3(0.9, 0.25, 0.5)
	var head_mat := _mat(Color(1, 0.95, 0.75), 0.4)
	head_mat.emission_enabled = true
	head_mat.emission = Color(1, 0.9, 0.6)
	head_mat.emission_energy_multiplier = 1.2
	_multimesh(pole_mesh, _mat(Color(0.25, 0.27, 0.3), 0.6, 0.5), poles, 500.0)
	_multimesh(head_mesh, head_mat, heads, 500.0)


func _multimesh(mesh: Mesh, mat: Material, xforms: Array[Transform3D], vis_end: float = 0.0,
		colors: PackedColorArray = PackedColorArray()) -> void:
	if xforms.is_empty():
		return
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = colors.size() == xforms.size()
	mm.mesh = mesh
	mm.instance_count = xforms.size()
	for i in xforms.size():
		mm.set_instance_transform(i, xforms[i])
		if mm.use_colors:
			mm.set_instance_color(i, colors[i])
	var inst := MultiMeshInstance3D.new()
	inst.multimesh = mm
	inst.material_override = mat
	if vis_end > 0.0:
		inst.visibility_range_end = vis_end
	add_child(inst)


func _build_town() -> void:
	# Houses and shops between the roads. They have real collision.
	var xf: Array[Transform3D] = []
	var cols := PackedColorArray()
	var body := StaticBody3D.new()
	add_child(body)
	var palette := [Color(0.93, 0.85, 0.68), Color(0.85, 0.55, 0.4), Color(0.6, 0.75, 0.85), Color(0.9, 0.9, 0.82),
		Color(0.95, 0.75, 0.3), Color(0.55, 0.7, 0.55), Color(0.8, 0.45, 0.45)]
	var tries := 0
	var placed := 0
	var inner := Rect2(bounds.position + Vector2(60, 60), bounds.size - Vector2(120, 120))
	var house_target: int = [22, 38, 55][quality]
	while placed < house_target and tries < 1500:
		tries += 1
		var p := Vector3(_rng.randf_range(inner.position.x, inner.end.x), 0, _rng.randf_range(inner.position.y, inner.end.y))
		if _block_house.has(_cell(p, 20.0)):
			continue
		var w := _rng.randf_range(9.0, 18.0)
		var d := _rng.randf_range(9.0, 16.0)
		var h := _rng.randf_range(5.0, 12.0)
		var yaw := _rng.randf_range(0.0, PI)
		var basis := Basis(Vector3.UP, yaw).scaled(Vector3(w, h, d))
		xf.append(Transform3D(basis, p + Vector3(0, h * 0.5, 0)))
		cols.append(palette[_rng.randi() % palette.size()])
		var cs := CollisionShape3D.new()
		var sh := BoxShape3D.new()
		sh.size = Vector3(w, h, d)
		cs.shape = sh
		cs.transform = Transform3D(Basis(Vector3.UP, yaw), p + Vector3(0, h * 0.5, 0))
		body.add_child(cs)
		# mark so houses do not overlap each other
		_block_house[_cell(p, 20.0)] = true
		placed += 1
	var bm := BoxMesh.new()
	bm.size = Vector3(1, 1, 1)
	var mat := _mat(Color.WHITE, 0.9)
	mat.vertex_color_use_as_albedo = true
	_multimesh(bm, mat, xf, 0.0, cols)
	# roofs
	var roofs: Array[Transform3D] = []
	for t in xf:
		var b := t.basis
		var size_y := b.y.length()
		roofs.append(Transform3D(b.scaled(Vector3(1.06, 0.06 / size_y, 1.06)), t.origin + Vector3(0, size_y * 0.5 + 0.03, 0)))
	_multimesh(bm, _mat(Color(0.35, 0.18, 0.15), 0.9), roofs)


# ----------------------------------------------------------- asset helpers --
func _rel_all(node: Node3D) -> Transform3D:
	# transform of [node] including every parent up to the top of its model
	var xf := Transform3D.IDENTITY
	var p: Node = node
	while p != null:
		if p is Node3D:
			xf = (p as Node3D).transform * xf
		p = p.get_parent()
	return xf


func _collect_meshes(node: Node, out: Array) -> void:
	if node is MeshInstance3D and (node as MeshInstance3D).mesh != null:
		out.append(node)
	for c in node.get_children():
		_collect_meshes(c, out)


## Loads a .glb and turns it into a list of meshes scaled to [target_h] metres tall,
## standing on y = 0 and centred. Works whatever unit/orientation the model uses.
func _prepare_pieces(path: String, target_h: float) -> Dictionary:
	if path == "" or not ResourceLoader.exists(path):
		return {}
	var packed := ResourceLoader.load(path) as PackedScene
	if packed == null:
		return {}
	var root := packed.instantiate() as Node3D
	if root == null:
		return {}
	var meshes: Array = []
	_collect_meshes(root, meshes)
	if meshes.is_empty():
		root.free()
		return {}
	var all := AABB()
	var first := true
	var pieces: Array = []
	var tris := 0
	for mi in meshes:
		var m := mi as MeshInstance3D
		var xf := _rel_all(m)
		var ab := xf * m.mesh.get_aabb()
		all = ab if first else all.merge(ab)
		first = false
		pieces.append({"mesh": m.mesh, "xf": xf, "override": m.material_override})
		if m.mesh is ArrayMesh:
			var am := m.mesh as ArrayMesh
			for i in am.get_surface_count():
				var n := am.surface_get_array_index_len(i)
				if n == 0:
					n = am.surface_get_array_len(i)
				tris += n / 3
	var s0 := target_h / maxf(all.size.y, 0.001)
	var base := Transform3D(Basis().scaled(Vector3.ONE * s0),
		Vector3(-all.get_center().x * s0, -all.position.y * s0, -all.get_center().z * s0))
	for pc in pieces:
		pc["xf"] = base * (pc["xf"] as Transform3D)
	root.free()
	return {"pieces": pieces, "tris": tris, "height": target_h, "radius": maxf(all.size.x, all.size.z) * s0 * 0.5}


## Road texture taken from the street model, if it has a clearly asphalt-like material.
func _road_material() -> Material:
	var path: String = GameData.ROAD_MODEL
	if USE_ROAD_MODEL_TEXTURE and ResourceLoader.exists(path):
		var packed := ResourceLoader.load(path) as PackedScene
		if packed != null:
			var root := packed.instantiate() as Node3D
			var meshes: Array = []
			if root != null:
				_collect_meshes(root, meshes)
			for mi in meshes:
				var m := mi as MeshInstance3D
				for i in m.mesh.get_surface_count():
					var mat := m.get_active_material(i)
					if mat is BaseMaterial3D and (mat as BaseMaterial3D).albedo_texture != null:
						var nm := mat.resource_name.to_lower()
						if nm.contains("asphalt") or nm.contains("tarmac") or nm.contains("bitumen"):
							var sm := StandardMaterial3D.new()
							sm.albedo_texture = (mat as BaseMaterial3D).albedo_texture
							sm.uv1_triplanar = true
							sm.uv1_world_triplanar = true
							sm.uv1_scale = Vector3(0.12, 0.12, 0.12)
							sm.roughness = 0.9
							root.free()
							return sm
			if root != null:
				root.free()
	# default: procedural asphalt (grainy, slightly lighter in the middle of each lane)
	var sh := Shader.new()
	sh.code = ASPHALT_SHADER
	var m2 := ShaderMaterial.new()
	m2.shader = sh
	return m2


# ----------------------------------------------------------------- forest --
func _build_forest() -> void:
	# --- detailed trees from tree.glb (near the roads) -------------------------
	_tree_asset = _prepare_pieces(GameData.TREE_MODEL, 9.0)
	var glb_budget := 0
	if not _tree_asset.is_empty():
		# keep the number of triangles phone-friendly whatever the model's detail
		# The uploaded GLB is the primary tree model at every quality level.
		# Budget by triangles so dense forests remain manageable on phones and PCs.
		glb_budget = clampi(int(float([800000, 3500000, 10000000][quality]) / maxf(float(_tree_asset["tris"]), 1.0)), 0, [120, 500, 1400][quality])

	# --- cheap stand-in trees for the distant forest ----------------------------
	var bark := StandardMaterial3D.new()
	var bark_tex := load("res://Texture/Bark___0.jpg") as Texture2D
	if bark_tex != null:
		bark.albedo_texture = bark_tex
	bark.albedo_color = Color(0.92, 0.86, 0.72)
	bark.roughness = 0.96
	var leaf := StandardMaterial3D.new()
	var leaf_tex := load("res://Texture/Oak_Leav.jpg") as Texture2D
	if leaf_tex != null:
		leaf.albedo_texture = leaf_tex
	leaf.albedo_color = Color(0.75, 0.92, 0.7)
	leaf.roughness = 1.0
	leaf.uv1_scale = Vector3(2, 2, 1)
	var leaf_dark := leaf.duplicate() as StandardMaterial3D
	leaf_dark.albedo_color = Color(0.5, 0.75, 0.5)

	var trunk_mesh := CylinderMesh.new()
	trunk_mesh.top_radius = 0.22
	trunk_mesh.bottom_radius = 0.38
	trunk_mesh.height = 3.0
	trunk_mesh.radial_segments = 6
	trunk_mesh.rings = 1
	var round_mesh := SphereMesh.new()
	round_mesh.radius = 2.2
	round_mesh.height = 4.2
	round_mesh.radial_segments = 8
	round_mesh.rings = 4
	var cone_mesh := CylinderMesh.new()
	cone_mesh.top_radius = 0.0
	cone_mesh.bottom_radius = 2.0
	cone_mesh.height = 6.5
	cone_mesh.radial_segments = 7
	cone_mesh.rings = 1

	var chunks := {}                  # simple trees, grouped in 300 m squares
	var glb_chunks := {}              # detailed trees, same grouping
	var coll_body := StaticBody3D.new()
	add_child(coll_body)

	# (a) detailed trees: only in the zone around the roads
	var placed_glb := 0
	var tries := 0
	var near_area := Rect2(bounds.position - Vector2(170, 170), bounds.size + Vector2(340, 340))
	while placed_glb < glb_budget and tries < glb_budget * 60:
		tries += 1
		var p := Vector3(_rng.randf_range(near_area.position.x, near_area.end.x), 0, _rng.randf_range(near_area.position.y, near_area.end.y))
		if not _near_zone.has(_cell(p, 40.0)) or _block_tree.has(_cell(p, 10.0)):
			continue
		if _block_house.has(_cell(p, 20.0)) and bounds.grow(-40.0).has_point(Vector2(p.x, p.z)):
			continue
		var sc := _rng.randf_range(0.8, 1.35)
		var key := Vector2i(int(floor(p.x / 300.0)), int(floor(p.z / 300.0)))
		if not glb_chunks.has(key):
			glb_chunks[key] = []
		var tree_xf := Transform3D(Basis(Vector3.UP, _rng.randf() * TAU).scaled(Vector3(sc, sc, sc)), p)
		glb_chunks[key].append(tree_xf)
		if _near_road(p, 40.0) and coll_body.get_child_count() < 260:
			var cs := CollisionShape3D.new()
			var cyl := CylinderShape3D.new()
			cyl.radius = 0.35 * sc
			cyl.height = 4.0
			cs.shape = cyl
			cs.position = p + Vector3(0, 2.0, 0)
			coll_body.add_child(cs)
		var tree_cell := _cell(p, 10.0)
		for dx in range(-1, 2):
			for dz in range(-1, 2):
				_block_tree[Vector2i(tree_cell.x + dx, tree_cell.y + dz)] = true
		placed_glb += 1

	# (b) simple trees fill the gaps between detailed trees, including near the roads
	var margin := 1100.0
	var area := Rect2(bounds.position - Vector2(margin, margin), bounds.size + Vector2(margin, margin) * 2.0)
	var placed := 0
	tries = 0
	# Simple procedural trees are now a sparse far-distance fill only.
	var target: int = [100, 180, 300][quality]
	var tree_vis: float = [250.0, 400.0, 600.0][quality]
	while placed < target and tries < target * 5:
		tries += 1
		var p := Vector3(_rng.randf_range(area.position.x, area.end.x), 0, _rng.randf_range(area.position.y, area.end.y))
		if _block_tree.has(_cell(p, 10.0)):
			continue
		if _block_house.has(_cell(p, 20.0)) and bounds.grow(-40.0).has_point(Vector2(p.x, p.z)):
			continue
		var s := _rng.randf_range(0.8, 1.9)
		var key := Vector2i(int(floor(p.x / 300.0)), int(floor(p.z / 300.0)))
		if not chunks.has(key):
			chunks[key] = {"trunk": [], "round": [], "cone": []}
		var yaw := Basis(Vector3.UP, _rng.randf() * TAU)
		var b := yaw.scaled(Vector3(s, s, s))
		chunks[key]["trunk"].append(Transform3D(b, p + Vector3(0, 1.5 * s, 0)))
		if _rng.randf() < 0.55:
			chunks[key]["round"].append(Transform3D(b, p + Vector3(0, 4.6 * s, 0)))
		else:
			chunks[key]["cone"].append(Transform3D(b, p + Vector3(0, 5.6 * s, 0)))
		if absf(p.x) < 700.0 and absf(p.z) < 700.0 and coll_body.get_child_count() < 320:
			if _near_road(p, 40.0):
				var cs2 := CollisionShape3D.new()
				var cyl2 := CylinderShape3D.new()
				cyl2.radius = 0.5 * s
				cyl2.height = 4.0
				cs2.shape = cyl2
				cs2.position = p + Vector3(0, 2.0, 0)
				coll_body.add_child(cs2)
		placed += 1

	for key in chunks.keys():
		var c: Dictionary = chunks[key]
		var tt: Array[Transform3D] = []
		tt.assign(c["trunk"])
		var rr: Array[Transform3D] = []
		rr.assign(c["round"])
		var cc: Array[Transform3D] = []
		cc.assign(c["cone"])
		_multimesh(trunk_mesh, bark, tt, tree_vis)
		_multimesh(round_mesh, leaf, rr, tree_vis)
		_multimesh(cone_mesh, leaf_dark, cc, tree_vis)

	# the detailed trees: one MultiMesh per mesh-part of the model, per chunk
	for key in glb_chunks.keys():
		var trees: Array = glb_chunks[key]
		for pc in _tree_asset["pieces"]:
			var xs: Array[Transform3D] = []
			for tx in trees:
				xs.append((tx as Transform3D) * (pc["xf"] as Transform3D))
			_multimesh_mesh(pc["mesh"], pc["override"], xs, [0.0, 520.0, 900.0][quality])

	if quality >= 1:
		_build_animated_trees()


func _multimesh_mesh(mesh: Mesh, mat_override: Material, xforms: Array[Transform3D], vis_end: float) -> void:
	if xforms.is_empty():
		return
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = mesh
	mm.instance_count = xforms.size()
	for i in xforms.size():
		mm.set_instance_transform(i, xforms[i])
	var inst := MultiMeshInstance3D.new()
	inst.multimesh = mm
	if mat_override != null:
		inst.material_override = mat_override
	inst.visibility_range_end = vis_end
	add_child(inst)


## A few swaying trees (tree_animate.glb) near the start. Optional.
func _build_animated_trees() -> void:
	var path: String = GameData.TREE_ANIMATED_MODEL
	if not ResourceLoader.exists(path):
		return
	var packed := ResourceLoader.load(path) as PackedScene
	if packed == null:
		return
	for i in 8:
		var inst := packed.instantiate() as Node3D
		if inst == null:
			return
		var meshes: Array = []
		_collect_meshes(inst, meshes)
		if meshes.is_empty():
			inst.free()
			return
		var all := AABB()
		var first := true
		for mi in meshes:
			var m := mi as MeshInstance3D
			var ab := _rel_all(m) * m.mesh.get_aabb()
			all = ab if first else all.merge(ab)
			first = false
		var s0 := 9.0 / maxf(all.size.y, 0.001)
		var u := (float(i) + 0.5) / 8.0
		var t := TAU * (0.02 + 0.2 * u)
		var side := 1.0 if i % 2 == 0 else -1.0
		var p := pos_at(t) + normal_at(t) * side * (ROAD_W * 0.5 + 9.0 + float(i % 3) * 4.0)
		var holder := Node3D.new()
		holder.position = p
		holder.rotation.y = _rng.randf() * TAU
		inst.scale = Vector3.ONE * s0
		inst.position = Vector3(-all.get_center().x * s0, -all.position.y * s0, -all.get_center().z * s0)
		holder.add_child(inst)
		add_child(holder)
		for ap in inst.find_children("*", "AnimationPlayer", true, false):
			var player := ap as AnimationPlayer
			var names := player.get_animation_list()
			if names.size() > 0:
				var anim := player.get_animation(names[0])
				if anim != null:
					anim.loop_mode = Animation.LOOP_LINEAR
				player.play(names[0])
				player.seek(_rng.randf() * maxf(anim.length, 0.1) if anim != null else 0.0)


func _build_mountains() -> void:
	# Big soft hills on the horizon (hidden in the haze until you look far)
	var hills: Array[Transform3D] = []
	var cols := PackedColorArray()
	var c := bounds.get_center()
	var hill_count: int = [14, 20, 26][quality]
	for i in hill_count:
		var a := TAU * float(i) / float(hill_count) + _rng.randf_range(-0.08, 0.08)
		var r := _rng.randf_range(2200.0, 2600.0)
		var w := _rng.randf_range(420.0, 800.0)
		var h := _rng.randf_range(160.0, 380.0)
		var p := Vector3(c.x + cos(a) * r, h * 0.25 - 20.0, c.y + sin(a) * r)
		hills.append(Transform3D(Basis().scaled(Vector3(w, h, w)), p))
		cols.append(Color(0.30, 0.42, 0.34).lerp(Color(0.38, 0.5, 0.58), _rng.randf()))
	var sm := SphereMesh.new()
	sm.radius = 0.5
	sm.height = 1.0
	sm.radial_segments = 10
	sm.rings = 5
	var mat := _mat(Color.WHITE, 1.0)
	mat.vertex_color_use_as_albedo = true
	_multimesh(sm, mat, hills, 0.0, cols)


func _build_boundary() -> void:
	# invisible walls so nobody drives off the end of the world
	var body := StaticBody3D.new()
	add_child(body)
	var c := bounds.get_center()
	var hx := bounds.size.x * 0.5 + 520.0
	var hz := bounds.size.y * 0.5 + 520.0
	for side in 4:
		var cs := CollisionShape3D.new()
		var sh := BoxShape3D.new()
		var along_x := side < 2
		sh.size = Vector3(hx * 2.0 + 40.0, 30.0, 4.0) if along_x else Vector3(4.0, 30.0, hz * 2.0 + 40.0)
		cs.shape = sh
		if side == 0:
			cs.position = Vector3(c.x, 15.0, c.y - hz)
		elif side == 1:
			cs.position = Vector3(c.x, 15.0, c.y + hz)
		elif side == 2:
			cs.position = Vector3(c.x - hx, 15.0, c.y)
		else:
			cs.position = Vector3(c.x + hx, 15.0, c.y)
		body.add_child(cs)

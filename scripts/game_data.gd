extends Node
## Global game data: money (KSh), upgrades, paint colour, saving/loading.
## Registered as an autoload called "GameData", so any script can use it.

signal money_changed
signal garage_changed

const SAVE_PATH := "user://save.json"
const MAX_LEVEL := 5
const REPAIR_COST_PER_PERCENT := 120   # KSh per 1% of damage
const UPGRADE_NAMES := {
	"engine": "Engine",
	"tires": "Tyres",
	"suspension": "Suspension",
	"brakes": "Brakes",
}
const PAINTS := {
	"Original": Color(1, 1, 1),
	"Green": Color(0.05, 0.55, 0.35),
	"Red": Color(0.8, 0.08, 0.08),
	"Blue": Color(0.1, 0.3, 0.85),
	"Yellow": Color(0.95, 0.75, 0.05),
	"Black": Color(0.06, 0.06, 0.08),
	"White": Color(0.92, 0.92, 0.92),
}

## Every car: model file, price, and how it drives.
## length   - the car is scaled to this length in metres (works for any model size)
## power/top/grip multiply the base car; armor < 1 means it takes less crash damage;
## mass is in kg and com_y lowers the centre of mass (tall cars need it low).
## "yaw" (optional, 0 or 180): turn the model round if it drives backwards.
## "rival_only": true = computer racers only (not sold at the dealer).
const DEFAULT_CAR := "jetta"
const CAR_CATALOG := {
	"jetta": {"find": ["jetta"], "name": "VW Jetta GLI", "path": "res://assets/vehicles/user/2025_volkswagen_jetta_gli.glb", "price": 0,
		"length": 4.75, "power": 1.00, "top": 1.00, "grip": 1.00, "armor": 0.90, "mass": 1300.0, "com_y": -0.20,
		"note": "Balanced starter"},
	"evoque": {"find": ["evoque", "range_rover"], "name": "Range Rover Evoque", "path": "res://assets/vehicles/user/2023_land_rover_range_rover_evoque.glb", "price": 45000,
		"length": 4.37, "power": 1.00, "top": 0.94, "grip": 1.00, "armor": 0.70, "mass": 1750.0, "com_y": -0.30,
		"note": "Tough SUV"},
	"ferrari": {"find": ["ferrari"], "name": "Ferrari 288 GTO", "path": "res://assets/vehicles/user/1985_ferrari_288_gto.glb", "price": 120000,
		"length": 4.29, "power": 1.18, "top": 1.12, "grip": 1.05, "armor": 1.15, "mass": 1150.0, "com_y": -0.12,
		"note": "Fastest, fragile"},
	"police": {"find": ["police"], "name": "Police Interceptor", "path": "res://assets/vehicles/police-car-01.glb", "price": 0, "rival_only": true,
		"length": 4.9, "power": 1.05, "top": 1.03, "grip": 1.0, "armor": 0.9, "mass": 1050.0, "com_y": -0.15},
	"suv": {"find": ["suv"], "name": "SUV", "path": "res://assets/vehicles/opponentsrandomcars/suv-01.glb", "price": 0, "rival_only": true,
		"length": 4.86, "power": 0.97, "top": 0.92, "grip": 0.98, "armor": 0.8, "mass": 1250.0, "com_y": -0.2},
	"pickup": {"find": ["pickup"], "name": "Pickup", "path": "res://assets/vehicles/opponentsrandomcars/pickup-truck-01.glb", "price": 0, "rival_only": true,
		"length": 5.4, "power": 1.0, "top": 0.93, "grip": 0.98, "armor": 0.7, "mass": 1350.0, "com_y": -0.22},
}
## Other world pieces (all optional: the game uses simple stand-ins if one is missing)
const TREE_MODEL := "res://assets/trees/tree.glb"
const TREE_ANIMATED_MODEL := "res://assets/trees/tree_animate.glb"
const ROAD_MODEL := "res://Texture/road/road__avenue__street.glb"
const GRASS_TEXTURE := "res://Texture/patchy-grass-and-dirt-2k.jpg"

const TRACKS := {
	"town": "Nganya Town (junctions)",
	"oval": "Classic Oval",
	"mountain": "Mountain Run",
	"figure8": "Figure Eight",
}

var money: int = 20000
var upgrades := {"engine": 0, "tires": 0, "suspension": 0, "brakes": 0}
var paint_name: String = "Original"
var owned_cars: Array[String] = ["jetta"]
var selected_car: String = "jetta"
var track_name: String = "town"
var volume: float = 0.9              # engine sound 0..1
var quality: int = 1 if OS.has_feature("mobile") else 2   # 0 low, 1 medium, 2 high
var cam_dist: float = 6.5            # chase camera distance (metres)
var car_view_scale: float = 0.7      # closer chase-camera framing (50..100%)


func _ready() -> void:
	_setup_inputs()
	load_game()


func car_info(car_id: String) -> Dictionary:
	return CAR_CATALOG.get(car_id, {})


func owns_car(car_id: String) -> bool:
	return owned_cars.has(car_id)


func buy_car(car_id: String) -> bool:
	var info: Dictionary = car_info(car_id)
	if info.is_empty() or owns_car(car_id):
		return false
	var price := int(info.get("price", 0))
	if money < price:
		return false
	money -= price
	owned_cars.append(car_id)
	money_changed.emit()
	garage_changed.emit()
	save_game()
	return true


func select_car(car_id: String) -> bool:
	if not owns_car(car_id) or not CAR_CATALOG.has(car_id):
		return false
	selected_car = car_id
	garage_changed.emit()
	save_game()
	return true


func set_track(track_id: String) -> bool:
	if not TRACKS.has(track_id):
		return false
	track_name = track_id
	save_game()
	return true


func set_quality(q: int) -> void:
	quality = clampi(q, 0, 2)
	save_game()


func set_volume(v: float) -> void:
	volume = clampf(v, 0.0, 1.0)
	save_game()


func set_cam_dist(d: float) -> void:
	cam_dist = clampf(d, 4.0, 12.0)
	save_game()


func set_car_view_scale(v: float) -> void:
	car_view_scale = clampf(v, 0.5, 1.0)
	save_game()


func paint_color() -> Color:
	return PAINTS.get(paint_name, PAINTS["Original"])


func level(key: String) -> int:
	return upgrades[key]


func upgrade_cost(key: String) -> int:
	return 10000 * (level(key) + 1)


func can_upgrade(key: String) -> bool:
	return level(key) < MAX_LEVEL and money >= upgrade_cost(key)


func buy_upgrade(key: String) -> bool:
	if not can_upgrade(key):
		return false
	money -= upgrade_cost(key)
	upgrades[key] += 1
	money_changed.emit()
	garage_changed.emit()
	save_game()
	return true


func set_paint(name: String) -> void:
	paint_name = name
	garage_changed.emit()
	save_game()


func add_money(amount: int) -> void:
	money += amount
	money_changed.emit()
	save_game()


func spend_money(amount: int) -> bool:
	if money < amount:
		return false
	money -= amount
	money_changed.emit()
	save_game()
	return true


static func format_ksh(amount: int) -> String:
	# 12345 -> "KSh 12,345"
	var s := str(abs(amount))
	var out := ""
	var count := 0
	for i in range(s.length() - 1, -1, -1):
		out = s[i] + out
		count += 1
		if count % 3 == 0 and i != 0:
			out = "," + out
	return "KSh " + ("-" if amount < 0 else "") + out


func save_game() -> void:
	var f := FileAccess.open(SAVE_PATH, FileAccess.WRITE)
	if f:
		f.store_string(JSON.stringify({"money": money, "upgrades": upgrades, "paint": paint_name, "owned_cars": owned_cars, "selected_car": selected_car, "track": track_name, "volume": volume, "cam_dist": cam_dist, "car_view_scale": car_view_scale, "quality": quality}))


func load_game() -> void:
	if not FileAccess.file_exists(SAVE_PATH):
		return
	var f := FileAccess.open(SAVE_PATH, FileAccess.READ)
	if not f:
		return
	var data = JSON.parse_string(f.get_as_text())
	if typeof(data) != TYPE_DICTIONARY:
		return
	money = int(data.get("money", money))
	paint_name = str(data.get("paint", paint_name))
	owned_cars.clear()
	owned_cars.append(DEFAULT_CAR)
	var saved_cars = data.get("owned_cars", [])
	if saved_cars is Array:
		for car_id in saved_cars:
			var id := str(car_id)
			if CAR_CATALOG.has(id) and not owned_cars.has(id):
				owned_cars.append(id)
	var requested_car := str(data.get("selected_car", DEFAULT_CAR))
	selected_car = requested_car if owned_cars.has(requested_car) else DEFAULT_CAR
	var requested_track := str(data.get("track", "town"))
	track_name = requested_track if TRACKS.has(requested_track) else "town"
	volume = clampf(float(data.get("volume", volume)), 0.0, 1.0)
	cam_dist = clampf(float(data.get("cam_dist", cam_dist)), 4.0, 12.0)
	car_view_scale = clampf(float(data.get("car_view_scale", car_view_scale)), 0.5, 1.0)
	quality = clampi(int(data.get("quality", quality)), 0, 2)
	var saved: Dictionary = data.get("upgrades", {})
	for k in upgrades.keys():
		upgrades[k] = clampi(int(saved.get(k, 0)), 0, MAX_LEVEL)


# --- Keyboard controls for testing on PC -------------------------------------
func _setup_inputs() -> void:
	_add_key("accelerate", [KEY_W, KEY_UP])
	_add_key("brake", [KEY_S, KEY_DOWN])
	_add_key("steer_left", [KEY_A, KEY_LEFT])
	_add_key("steer_right", [KEY_D, KEY_RIGHT])
	_add_key("handbrake", [KEY_SPACE])
	_add_key("reset_car", [KEY_R])


func _add_key(action: String, keys: Array) -> void:
	if not InputMap.has_action(action):
		InputMap.add_action(action)
	for k in keys:
		var ev := InputEventKey.new()
		ev.physical_keycode = k
		InputMap.action_add_event(action, ev)

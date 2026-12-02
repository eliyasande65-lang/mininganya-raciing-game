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
	"Green": Color(0.05, 0.55, 0.35),
	"Red": Color(0.8, 0.08, 0.08),
	"Blue": Color(0.1, 0.3, 0.85),
	"Yellow": Color(0.95, 0.75, 0.05),
	"Black": Color(0.06, 0.06, 0.08),
	"White": Color(0.92, 0.92, 0.92),
}

const CAR_CATALOG := {
	"ferrari": {"name": "Ferrari 288 GTO", "path": "res://assets/vehicles/user/1985_ferrari_288_gto.glb", "price": 0},
	"range_rover": {"name": "Range Rover Evoque", "path": "res://assets/vehicles/user/2023_land_rover_range_rover_evoque.glb", "price": 30000},
	"jetta": {"name": "Volkswagen Jetta GLI", "path": "res://assets/vehicles/user/2025_volkswagen_jetta_gli.glb", "price": 45000},
}
const TRACKS := {
	"oval": "Classic Oval",
	"mountain": "Mountain Run",
	"city": "City Junctions",
	"figure8": "Figure Eight",
}

var money: int = 20000
var upgrades := {"engine": 0, "tires": 0, "suspension": 0, "brakes": 0}
var paint_name: String = "Green"
var owned_cars: Array[String] = ["ferrari"]
var selected_car: String = "ferrari"
var track_name: String = "oval"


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


func paint_color() -> Color:
	return PAINTS.get(paint_name, PAINTS["Green"])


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
		f.store_string(JSON.stringify({"money": money, "upgrades": upgrades, "paint": paint_name, "owned_cars": owned_cars, "selected_car": selected_car, "track": track_name}))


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
	owned_cars.append("ferrari")
	var legacy_ids := {
		"rally": "ferrari",
		"suv": "range_rover",
		"pickup": "jetta",
		"box_truck": "range_rover",
		"police": "jetta"
	}
	var saved_cars = data.get("owned_cars", [])
	if saved_cars is Array:
		for car_id in saved_cars:
			var old_id := str(car_id)
			var id := str(legacy_ids.get(old_id, old_id))
			if CAR_CATALOG.has(id) and not owned_cars.has(id):
				owned_cars.append(id)
	var old_selected := str(data.get("selected_car", "ferrari"))
	var requested_car := str(legacy_ids.get(old_selected, old_selected))
	selected_car = requested_car if owned_cars.has(requested_car) else "ferrari"
	var requested_track := str(data.get("track", "oval"))
	track_name = requested_track if TRACKS.has(requested_track) else "oval"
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

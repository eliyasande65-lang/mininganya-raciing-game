extends CanvasLayer
## On-screen display: speed, damage, KSh, lap time, phone touch controls and
## the Garage (upgrades, repair, paint). Everything is built in code.

signal garage_toggled(is_open: bool)
signal reset_pressed
signal repair_pressed
signal camera_distance_changed(value: float)

# Read by main.gd every frame (from the touch buttons)
var steer := 0.0
var gas := 0.0
var brake := 0.0

const NAVY := Color("1a1535")
const GREEN := Color(0.15, 0.85, 0.45)
const TEAL := Color(0.1, 0.7, 0.7)

var _root: Control
var _touches := {}                 # finger index -> screen position
var _zones := {}                   # "left"/"right"/"brake"/"gas" -> Panel
var _speed_label: Label
var _money_label: Label
var _lap_label: Label
var _race_position_label: Label
var _dmg_bar: ProgressBar
var _dmg_fill: StyleBoxFlat
var _msg_label: Label
var _msg_time := 0.0
var _garage: PanelContainer
var _garage_btn: Button
var _settings_btn: Button
var _settings_panel: PanelContainer
var _balance_label: Label
var _upgrade_buttons := {}         # key -> Button
var _repair_btn: Button
var _paint_buttons := {}           # name -> Button
var _car_buttons := {}              # car id -> dealership Button
var _damage := 0.0


func _ready() -> void:
	layer = 10
	process_mode = Node.PROCESS_MODE_ALWAYS     # keep working while the game is paused
	_root = Control.new()
	_root.set_anchors_preset(Control.PRESET_FULL_RECT)
	_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_root)
	_build_stats()
	_build_buttons()
	_build_touch_zones()
	_build_garage()
	_build_settings()
	GameData.money_changed.connect(refresh_garage)
	GameData.garage_changed.connect(refresh_garage)
	refresh_garage()


# --------------------------------------------------------------- helpers --
func _style(bg: Color, border: Color = Color(0, 0, 0, 0), radius: int = 12, border_w: int = 0) -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = bg
	s.border_color = border
	s.set_border_width_all(border_w)
	s.set_corner_radius_all(radius)
	s.content_margin_left = 12
	s.content_margin_right = 12
	s.content_margin_top = 8
	s.content_margin_bottom = 8
	return s


func _label(text: String, size: int, color: Color = Color.WHITE) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", color)
	l.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.85))
	l.add_theme_constant_override("outline_size", 4)
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return l


func _button(text: String, size: int = 22) -> Button:
	var b := Button.new()
	b.text = text
	b.add_theme_font_size_override("font_size", size)
	b.add_theme_stylebox_override("normal", _style(NAVY, GREEN, 10, 2))
	b.add_theme_stylebox_override("hover", _style(Color(0.2, 0.17, 0.4), GREEN, 10, 2))
	b.add_theme_stylebox_override("pressed", _style(GREEN.darkened(0.4), GREEN, 10, 2))
	b.add_theme_stylebox_override("disabled", _style(Color(0.15, 0.14, 0.22), Color(0.3, 0.3, 0.4), 10, 2))
	b.add_theme_color_override("font_color", Color.WHITE)
	b.add_theme_color_override("font_disabled_color", Color(0.55, 0.55, 0.65))
	b.focus_mode = Control.FOCUS_NONE
	return b


# ------------------------------------------------------------ HUD pieces --
func _build_stats() -> void:
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override("panel", _style(Color(NAVY, 0.82), GREEN, 12, 2))
	panel.position = Vector2(16, 16)
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.add_child(panel)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 4)
	panel.add_child(vb)
	_money_label = _label("KSh 0", 30, GREEN)
	vb.add_child(_money_label)
	vb.add_child(_label("DAMAGE", 16, Color(0.8, 0.8, 0.9)))
	_dmg_bar = ProgressBar.new()
	_dmg_bar.custom_minimum_size = Vector2(240, 18)
	_dmg_bar.show_percentage = false
	_dmg_bar.max_value = 100.0
	_dmg_bar.add_theme_stylebox_override("background", _style(Color(0.05, 0.05, 0.1), Color(0, 0, 0, 0), 6, 0))
	_dmg_fill = _style(GREEN, Color(0, 0, 0, 0), 6, 0)
	_dmg_bar.add_theme_stylebox_override("fill", _dmg_fill)
	_dmg_bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vb.add_child(_dmg_bar)
	_lap_label = _label("OPEN WORLD  ·  FREE DRIVE", 20)
	vb.add_child(_lap_label)

	_race_position_label = _label("OPEN WORLD", 30, Color(1.0, 0.86, 0.24))
	_race_position_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_race_position_label.anchor_left = 0.5
	_race_position_label.anchor_right = 0.5
	_race_position_label.anchor_top = 0.0
	_race_position_label.anchor_bottom = 0.0
	_race_position_label.offset_left = -180
	_race_position_label.offset_right = 180
	_race_position_label.offset_top = 18
	_race_position_label.offset_bottom = 62
	_race_position_label.visible = true
	_root.add_child(_race_position_label)
	_lap_label.text = "OPEN WORLD  ·  FREE DRIVE"

	_speed_label = _label("0 km/h", 54)
	_speed_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_speed_label.anchor_left = 0.5
	_speed_label.anchor_right = 0.5
	_speed_label.anchor_top = 1.0
	_speed_label.anchor_bottom = 1.0
	_speed_label.offset_left = -170
	_speed_label.offset_right = 170
	_speed_label.offset_top = -100
	_speed_label.offset_bottom = -20
	_root.add_child(_speed_label)

	_msg_label = _label("", 32, Color(1, 0.95, 0.5))
	_msg_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_msg_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_msg_label.anchor_left = 0.15
	_msg_label.anchor_right = 0.85
	_msg_label.anchor_top = 0.14
	_msg_label.anchor_bottom = 0.14
	_msg_label.offset_bottom = 120
	_msg_label.visible = false
	_root.add_child(_msg_label)


func _build_buttons() -> void:
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 10)
	hb.anchor_left = 1.0
	hb.anchor_right = 1.0
	hb.offset_left = -390
	hb.offset_right = -16
	hb.offset_top = 16
	hb.offset_bottom = 72
	_root.add_child(hb)
	var reset_btn := _button("RESET")
	reset_btn.custom_minimum_size = Vector2(92, 54)
	reset_btn.pressed.connect(func(): reset_pressed.emit())
	hb.add_child(reset_btn)
	_garage_btn = _button("GARAGE")
	_garage_btn.custom_minimum_size = Vector2(112, 54)
	_garage_btn.pressed.connect(toggle_garage)
	hb.add_child(_garage_btn)
	_settings_btn = _button("SETTINGS")
	_settings_btn.custom_minimum_size = Vector2(132, 54)
	_settings_btn.pressed.connect(toggle_settings)
	hb.add_child(_settings_btn)



func _build_settings() -> void:
	_settings_panel = PanelContainer.new()
	_settings_panel.add_theme_stylebox_override("panel", _style(Color(NAVY, 0.97), GREEN, 16, 3))
	_settings_panel.anchor_left = 0.5
	_settings_panel.anchor_right = 0.5
	_settings_panel.anchor_top = 0.5
	_settings_panel.anchor_bottom = 0.5
	_settings_panel.offset_left = -230
	_settings_panel.offset_right = 230
	_settings_panel.offset_top = -155
	_settings_panel.offset_bottom = 155
	_settings_panel.visible = false
	_settings_panel.z_index = 30
	_root.add_child(_settings_panel)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 14)
	_settings_panel.add_child(vb)
	var heading := _label("DRIVING SETTINGS", 28, GREEN)
	heading.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	vb.add_child(heading)
	vb.add_child(_label("Camera distance", 18))
	var camera_slider := HSlider.new()
	camera_slider.min_value = 7.0
	camera_slider.max_value = 20.0
	camera_slider.step = 0.5
	camera_slider.value = 11.5
	camera_slider.value_changed.connect(func(value: float): camera_distance_changed.emit(value))
	vb.add_child(camera_slider)
	var close := _button("CLOSE", 20)
	close.custom_minimum_size = Vector2(0, 52)
	close.pressed.connect(toggle_settings)
	vb.add_child(close)


func toggle_settings() -> void:
	_settings_panel.visible = not _settings_panel.visible
	if _settings_panel.visible:
		_touches.clear()


func _build_touch_zones() -> void:
	# Smaller, shaped controls in fixed pixel sizes:
	# round steering buttons (bottom-left), brake and gas pedals (bottom-right).
	# name, text, anchor (0 = left, 1 = right), x1, x2, top, bottom, colour, corner radius
	var defs := [
		["left", "<", 0, 30, 130, -130, -30, TEAL, 50],
		["right", ">", 0, 150, 250, -130, -30, TEAL, 50],
		["brake", "BRAKE", 1, -250, -135, -120, -30, Color(0.9, 0.25, 0.2), 18],
		["gas", "GAS", 1, -115, -25, -190, -30, GREEN, 18],
	]
	for d in defs:
		var r := Panel.new()
		var is_round: bool = d[8] >= 50
		r.anchor_left = d[2]
		r.anchor_right = d[2]
		r.anchor_top = 1.0
		r.anchor_bottom = 1.0
		r.offset_left = d[3]
		r.offset_right = d[4]
		r.offset_top = d[5]
		r.offset_bottom = d[6]
		r.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_root.add_child(r)
		_zones[d[0]] = r
		r.set_meta("base", d[7])
		r.set_meta("radius", d[8])
		_set_zone_look(r, false)
		var l := _label(d[1], 40 if is_round else 18)
		l.set_anchors_preset(Control.PRESET_FULL_RECT)
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		if not is_round:
			l.vertical_alignment = VERTICAL_ALIGNMENT_BOTTOM
			# pedal grip ridges
			for k in 4:
				var ridge := ColorRect.new()
				ridge.color = Color(0, 0, 0, 0.35)
				ridge.mouse_filter = Control.MOUSE_FILTER_IGNORE
				ridge.anchor_left = 0.15
				ridge.anchor_right = 0.85
				ridge.anchor_top = 0.12 + 0.14 * k
				ridge.anchor_bottom = 0.12 + 0.14 * k
				ridge.offset_bottom = 5
				r.add_child(ridge)
		r.add_child(l)


func _set_zone_look(r: Panel, is_pressed: bool) -> void:
	var base: Color = r.get_meta("base")
	var sb := _style(Color(base, 0.7 if is_pressed else 0.3), Color(base, 0.95), int(r.get_meta("radius")), 3)
	r.add_theme_stylebox_override("panel", sb)


# ---------------------------------------------------------------- garage --
func _build_garage() -> void:
	_garage = PanelContainer.new()
	_garage.add_theme_stylebox_override("panel", _style(Color(NAVY, 0.96), GREEN, 16, 3))
	_garage.anchor_left = 0.5
	_garage.anchor_right = 0.5
	_garage.anchor_top = 0.5
	_garage.anchor_bottom = 0.5
	_garage.offset_left = -330
	_garage.offset_right = 330
	_garage.offset_top = -350
	_garage.offset_bottom = 350
	_garage.visible = false
	_root.add_child(_garage)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 8)
	_garage.add_child(vb)

	var title := _label("GARAGE", 38, GREEN)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	vb.add_child(title)
	_balance_label = _label("", 24)
	_balance_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	vb.add_child(_balance_label)

	var dealer_title := _label("CAR DEALER  ·  BUY / SELECT", 20, Color(0.8, 0.8, 0.9))
	dealer_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	vb.add_child(dealer_title)
	var dealer_grid := GridContainer.new()
	dealer_grid.columns = 2
	dealer_grid.add_theme_constant_override("h_separation", 8)
	dealer_grid.add_theme_constant_override("v_separation", 6)
	vb.add_child(dealer_grid)
	for car_id in GameData.CAR_CATALOG.keys():
		var car_button := _button("", 17)
		car_button.custom_minimum_size = Vector2(290, 58)
		car_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		car_button.pressed.connect(_on_car_button_pressed.bind(car_id))
		dealer_grid.add_child(car_button)
		_car_buttons[car_id] = car_button

	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 10)
	grid.add_theme_constant_override("v_separation", 10)
	vb.add_child(grid)
	for key in GameData.UPGRADE_NAMES.keys():
		var b := _button("", 20)
		b.custom_minimum_size = Vector2(300, 72)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.pressed.connect(func(): GameData.buy_upgrade(key))
		grid.add_child(b)
		_upgrade_buttons[key] = b

	_repair_btn = _button("", 22)
	_repair_btn.custom_minimum_size = Vector2(0, 56)
	_repair_btn.pressed.connect(func(): repair_pressed.emit())
	vb.add_child(_repair_btn)

	vb.add_child(_label("PAINT", 20, Color(0.8, 0.8, 0.9)))
	var paints := HBoxContainer.new()
	paints.add_theme_constant_override("separation", 6)
	vb.add_child(paints)
	for pname in GameData.PAINTS.keys():
		var pb := Button.new()
		pb.text = pname
		pb.custom_minimum_size = Vector2(0, 48)
		pb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		pb.focus_mode = Control.FOCUS_NONE
		pb.add_theme_font_size_override("font_size", 16)
		pb.pressed.connect(func(): GameData.set_paint(pname))
		paints.add_child(pb)
		_paint_buttons[pname] = pb

	var close := _button("BACK TO DRIVING", 26)
	close.custom_minimum_size = Vector2(0, 60)
	close.pressed.connect(toggle_garage)
	vb.add_child(close)


func _on_car_button_pressed(car_id: String) -> void:
	if GameData.owns_car(car_id):
		if not GameData.select_car(car_id):
			return
	else:
		if not GameData.buy_car(car_id):
			refresh_garage()
			return
		GameData.select_car(car_id)
	# The imported model is instantiated when the vehicle node is created.
	# Reload after purchase/selection so the new visual is active immediately.
	get_tree().paused = false
	get_tree().reload_current_scene()


func toggle_garage() -> void:
	_garage.visible = not _garage.visible
	_garage_btn.text = "CLOSE" if _garage.visible else "GARAGE"
	if _garage.visible:
		_touches.clear()
		refresh_garage()
	garage_toggled.emit(_garage.visible)


func refresh_garage() -> void:
	if _balance_label == null:
		return
	_balance_label.text = "Balance: " + GameData.format_ksh(GameData.money)
	for car_id in _car_buttons.keys():
		var cb: Button = _car_buttons[car_id]
		var info: Dictionary = GameData.car_info(car_id)
		var car_name := str(info.get("name", car_id))
		var price := int(info.get("price", 0))
		if GameData.selected_car == car_id:
			cb.text = car_name + "\nSELECTED"
			cb.disabled = true
		elif GameData.owns_car(car_id):
			cb.text = car_name + "\nSELECT"
			cb.disabled = false
		else:
			cb.text = car_name + "\nBUY  " + GameData.format_ksh(price)
			cb.disabled = GameData.money < price
	for key in _upgrade_buttons.keys():
		var b: Button = _upgrade_buttons[key]
		var lvl: int = GameData.level(key)
		var head: String = "%s   Lv %d / %d" % [GameData.UPGRADE_NAMES[key], lvl, GameData.MAX_LEVEL]
		if lvl >= GameData.MAX_LEVEL:
			b.text = head + "\nMAXED"
			b.disabled = true
		else:
			b.text = head + "\nUpgrade: " + GameData.format_ksh(GameData.upgrade_cost(key))
			b.disabled = not GameData.can_upgrade(key)
	var cost := int(_damage * GameData.REPAIR_COST_PER_PERCENT)
	_repair_btn.text = "Repair car: " + GameData.format_ksh(cost) if cost > 0 else "Car is in perfect shape"
	_repair_btn.disabled = cost <= 0 or GameData.money < cost
	for pname in _paint_buttons.keys():
		var pb: Button = _paint_buttons[pname]
		var c: Color = GameData.PAINTS[pname]
		var selected: bool = (pname == GameData.paint_name)
		var fc := Color.BLACK if c.get_luminance() > 0.5 else Color.WHITE
		pb.add_theme_color_override("font_color", fc)
		pb.add_theme_color_override("font_hover_color", fc)
		pb.add_theme_color_override("font_pressed_color", fc)
		var sb := _style(c, Color.WHITE if selected else Color(0, 0, 0, 0.5), 8, 4 if selected else 1)
		pb.add_theme_stylebox_override("normal", sb)
		pb.add_theme_stylebox_override("hover", sb)
		pb.add_theme_stylebox_override("pressed", sb)


# ---------------------------------------------------- called from main.gd --
func set_speed(kmh: float) -> void:
	_speed_label.text = "%d km/h" % int(kmh)


func set_damage(d: float) -> void:
	_damage = d
	_dmg_bar.value = d
	_dmg_fill.bg_color = GREEN.lerp(Color(0.95, 0.15, 0.1), clampf(d / 100.0, 0.0, 1.0))


func set_money(amount: int) -> void:
	_money_label.text = GameData.format_ksh(amount)


func set_lap(t: float, running: bool) -> void:
	if running:
		_lap_label.text = "LAP  %d:%05.2f" % [int(t) / 60, fmod(t, 60.0)]
	else:
		_lap_label.text = "OPEN WORLD  ·  FREE DRIVE"

func set_race_position(position: int, total: int) -> void:
	if _race_position_label != null:
		_race_position_label.text = "POSITION  %d / %d" % [clampi(position, 1, total), total]


func show_message(text: String, seconds: float = 2.5) -> void:
	_msg_label.text = text
	_msg_label.visible = true
	_msg_time = seconds


# ----------------------------------------------------------------- input --
func _input(event: InputEvent) -> void:
	if event is InputEventScreenTouch:
		if event.pressed:
			_touches[event.index] = event.position
		else:
			_touches.erase(event.index)
	elif event is InputEventScreenDrag:
		_touches[event.index] = event.position


func _process(delta: float) -> void:
	if _msg_time > 0.0:
		_msg_time -= delta
		if _msg_time <= 0.0:
			_msg_label.visible = false

	var pressed := {"left": false, "right": false, "brake": false, "gas": false}
	if not _garage.visible:
		for pos in _touches.values():
			for zname in _zones.keys():
				if _zones[zname].get_global_rect().grow(14.0).has_point(pos):
					pressed[zname] = true
	steer = (1.0 if pressed["right"] else 0.0) - (1.0 if pressed["left"] else 0.0)
	gas = 1.0 if pressed["gas"] else 0.0
	brake = 1.0 if pressed["brake"] else 0.0
	for zname in _zones.keys():
		var r: Panel = _zones[zname]
		if r.get_meta("down", false) != pressed[zname]:
			r.set_meta("down", pressed[zname])
			_set_zone_look(r, pressed[zname])

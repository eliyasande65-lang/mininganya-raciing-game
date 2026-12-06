extends CanvasLayer
## On-screen display: speed, damage, KSh, lap time, phone touch controls and
## the Garage (upgrades, repair, paint). Everything is built in code.

signal garage_toggled(is_open: bool)
signal reset_pressed
signal repair_pressed
signal track_selected(id: String)
signal race_again_pressed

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
var _dmg_bar: ProgressBar
var _dmg_fill: StyleBoxFlat
var _msg_label: Label
var _msg_time := 0.0
var _big_label: Label
var _big_time := 0.0
var _pos_label: Label
var _again_btn: Button
var _garage: PanelContainer
var _garage_btn: Button
var _settings: PanelContainer
var _settings_btn: Button
var _car_buttons := {}              # car id -> dealer Button
var _balance_label: Label
var _upgrade_buttons := {}         # key -> Button
var _repair_btn: Button
var _paint_buttons := {}           # name -> Button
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
	_apply_button_style(b, size)
	return b


func _apply_button_style(b: Button, size: int = 22) -> void:
	b.add_theme_font_size_override("font_size", size)
	b.add_theme_stylebox_override("normal", _style(NAVY, GREEN, 10, 2))
	b.add_theme_stylebox_override("hover", _style(Color(0.2, 0.17, 0.4), GREEN, 10, 2))
	b.add_theme_stylebox_override("pressed", _style(GREEN.darkened(0.4), GREEN, 10, 2))
	b.add_theme_stylebox_override("disabled", _style(Color(0.15, 0.14, 0.22), Color(0.3, 0.3, 0.4), 10, 2))
	b.add_theme_color_override("font_color", Color.WHITE)
	b.add_theme_color_override("font_disabled_color", Color(0.55, 0.55, 0.65))
	b.focus_mode = Control.FOCUS_NONE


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
	_lap_label = _label("LAP 1/2", 20)
	vb.add_child(_lap_label)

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

	_big_label = _label("", 140, Color(1, 0.95, 0.4))
	_big_label.add_theme_constant_override("outline_size", 10)
	_big_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_big_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_big_label.anchor_left = 0.5
	_big_label.anchor_right = 0.5
	_big_label.anchor_top = 0.4
	_big_label.anchor_bottom = 0.4
	_big_label.offset_left = -300
	_big_label.offset_right = 300
	_big_label.offset_top = -100
	_big_label.offset_bottom = 100
	_big_label.visible = false
	_root.add_child(_big_label)

	_pos_label = _label("POS 5 / 5", 44, Color(1, 0.95, 0.4))
	_pos_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_pos_label.anchor_left = 0.5
	_pos_label.anchor_right = 0.5
	_pos_label.offset_left = -170
	_pos_label.offset_right = 170
	_pos_label.offset_top = 12
	_pos_label.offset_bottom = 70
	_root.add_child(_pos_label)

	_again_btn = _button("RACE AGAIN", 34)
	_again_btn.anchor_left = 0.5
	_again_btn.anchor_right = 0.5
	_again_btn.anchor_top = 0.62
	_again_btn.anchor_bottom = 0.62
	_again_btn.offset_left = -190
	_again_btn.offset_right = 190
	_again_btn.offset_top = 0
	_again_btn.offset_bottom = 80
	_again_btn.visible = false
	_again_btn.pressed.connect(func(): race_again_pressed.emit())
	_root.add_child(_again_btn)


func _build_buttons() -> void:
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 10)
	hb.anchor_left = 1.0
	hb.anchor_right = 1.0
	hb.offset_left = -470
	hb.offset_right = -16
	hb.offset_top = 16
	hb.offset_bottom = 72
	_root.add_child(hb)
	var reset_btn := _button("RESET")
	reset_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	reset_btn.pressed.connect(func(): reset_pressed.emit())
	hb.add_child(reset_btn)
	_garage_btn = _button("GARAGE")
	_garage_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_garage_btn.pressed.connect(toggle_garage)
	hb.add_child(_garage_btn)
	_settings_btn = _button("SETTINGS")
	_settings_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_settings_btn.pressed.connect(toggle_settings)
	hb.add_child(_settings_btn)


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
	_garage.offset_top = -335
	_garage.offset_bottom = 335
	_garage.visible = false
	_root.add_child(_garage)

	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_garage.add_child(scroll)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 8)
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(vb)

	var title := _label("GARAGE", 38, GREEN)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	vb.add_child(title)
	_balance_label = _label("", 24)
	_balance_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	vb.add_child(_balance_label)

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

	var dealer_title := _label("CAR DEALER  -  BUY / SELECT", 20, Color(0.8, 0.8, 0.9))
	dealer_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	vb.add_child(dealer_title)
	var dealer_grid := GridContainer.new()
	dealer_grid.columns = 1
	dealer_grid.add_theme_constant_override("v_separation", 6)
	vb.add_child(dealer_grid)
	for car_id in GameData.CAR_CATALOG.keys():
		if GameData.CAR_CATALOG[car_id].get("rival_only", false):
			continue
		var car_button := _button("", 18)
		car_button.custom_minimum_size = Vector2(0, 62)
		car_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		car_button.pressed.connect(_on_car_button_pressed.bind(car_id))
		dealer_grid.add_child(car_button)
		_car_buttons[car_id] = car_button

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

	var close := _button("RESUME RACE", 26)
	close.custom_minimum_size = Vector2(0, 60)
	close.pressed.connect(toggle_garage)
	vb.add_child(close)


func toggle_garage() -> void:
	_garage.visible = not _garage.visible
	_garage_btn.text = "CLOSE" if _garage.visible else "GARAGE"
	if _garage.visible:
		_settings.visible = false
		_settings_btn.text = "SETTINGS"
		_touches.clear()
		refresh_garage()
	garage_toggled.emit(_garage.visible or _settings.visible)


func toggle_settings() -> void:
	_settings.visible = not _settings.visible
	_settings_btn.text = "CLOSE" if _settings.visible else "SETTINGS"
	if _settings.visible:
		_garage.visible = false
		_garage_btn.text = "GARAGE"
		_touches.clear()
	garage_toggled.emit(_garage.visible or _settings.visible)


func _on_car_button_pressed(car_id: String) -> void:
	if GameData.owns_car(car_id):
		if not GameData.select_car(car_id):
			return
	else:
		if not GameData.buy_car(car_id):
			refresh_garage()
			return
		GameData.select_car(car_id)
	# the new car is built when the scene starts, so restart the race with it
	get_tree().paused = false
	get_tree().reload_current_scene()


func _build_settings() -> void:
	_settings = PanelContainer.new()
	_settings.add_theme_stylebox_override("panel", _style(Color(NAVY, 0.97), GREEN, 16, 3))
	_settings.anchor_left = 0.5
	_settings.anchor_right = 0.5
	_settings.anchor_top = 0.5
	_settings.anchor_bottom = 0.5
	_settings.offset_left = -300
	_settings.offset_right = 300
	_settings.offset_top = -300
	_settings.offset_bottom = 300
	_settings.visible = false
	_root.add_child(_settings)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 10)
	_settings.add_child(vb)
	var title := _label("SETTINGS", 36, GREEN)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	vb.add_child(title)

	vb.add_child(_label("Circuit (restarts the race)", 18, Color(0.8, 0.8, 0.9)))
	var opt := OptionButton.new()
	opt.custom_minimum_size = Vector2(0, 48)
	_apply_button_style(opt, 20)
	var sel := 0
	for id in GameData.TRACKS.keys():
		var idx := opt.item_count
		opt.add_item(str(GameData.TRACKS[id]))
		opt.set_item_metadata(idx, id)
		if id == GameData.track_name:
			sel = idx
	opt.select(sel)
	opt.item_selected.connect(func(i: int):
		var id := str(opt.get_item_metadata(i))
		if id != GameData.track_name:
			track_selected.emit(id))
	vb.add_child(opt)

	vb.add_child(_label("Graphics (restarts the race)", 18, Color(0.8, 0.8, 0.9)))
	var qual := OptionButton.new()
	qual.custom_minimum_size = Vector2(0, 48)
	_apply_button_style(qual, 20)
	qual.add_item("Low - smoothest")
	qual.add_item("Medium")
	qual.add_item("High - best looking")
	qual.select(GameData.quality)
	qual.item_selected.connect(func(i: int):
		if i != GameData.quality:
			GameData.set_quality(i)
			get_tree().paused = false
			get_tree().reload_current_scene())
	vb.add_child(qual)

	var vol_label := _label("", 18, Color(0.8, 0.8, 0.9))
	vb.add_child(vol_label)
	var vol := HSlider.new()
	vol.min_value = 0.0
	vol.max_value = 1.0
	vol.step = 0.05
	vol.value = GameData.volume
	vol.custom_minimum_size = Vector2(0, 30)
	var upd_vol := func(v: float): vol_label.text = "Sound volume: %d%%" % int(v * 100.0)
	upd_vol.call(vol.value)
	vol.value_changed.connect(func(v: float):
		GameData.set_volume(v)
		upd_vol.call(v))
	vb.add_child(vol)

	var cam_label := _label("", 18, Color(0.8, 0.8, 0.9))
	vb.add_child(cam_label)
	var cam := HSlider.new()
	cam.min_value = 4.0
	cam.max_value = 12.0
	cam.step = 0.5
	cam.value = GameData.cam_dist
	cam.custom_minimum_size = Vector2(0, 30)
	var upd_cam := func(v: float): cam_label.text = "Camera distance: %.1f m" % v
	upd_cam.call(cam.value)
	cam.value_changed.connect(func(v: float):
		GameData.set_cam_dist(v)
		upd_cam.call(v))
	vb.add_child(cam)

	var view_label := _label("", 18, Color(0.8, 0.8, 0.9))
	vb.add_child(view_label)
	var view_scale := HSlider.new()
	view_scale.min_value = 0.5
	view_scale.max_value = 1.0
	view_scale.step = 0.05
	view_scale.value = GameData.car_view_scale
	view_scale.custom_minimum_size = Vector2(0, 30)
	var upd_view := func(v: float): view_label.text = "Car view scale: %d%%" % int(round(v * 100.0))
	upd_view.call(view_scale.value)
	view_scale.value_changed.connect(func(v: float):
		GameData.set_car_view_scale(v)
		upd_view.call(v))
	vb.add_child(view_scale)

	var dealer := _button("OPEN GARAGE / CAR DEALER", 20)
	dealer.custom_minimum_size = Vector2(0, 52)
	dealer.pressed.connect(toggle_garage)
	vb.add_child(dealer)
	var close := _button("SAVE & CLOSE", 24)
	close.custom_minimum_size = Vector2(0, 56)
	close.pressed.connect(toggle_settings)
	vb.add_child(close)


func refresh_garage() -> void:
	if _balance_label == null:
		return
	_balance_label.text = "Balance: " + GameData.format_ksh(GameData.money)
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
	for car_id in _car_buttons.keys():
		var cb: Button = _car_buttons[car_id]
		var info: Dictionary = GameData.car_info(car_id)
		var car_name := str(info.get("name", car_id))
		var note := str(info.get("note", ""))
		if GameData.selected_car == car_id:
			cb.text = "%s   -   IN USE\n%s" % [car_name, note]
			cb.disabled = true
		elif GameData.owns_car(car_id):
			cb.text = "%s   -   TAP TO USE\n%s" % [car_name, note]
			cb.disabled = false
		else:
			cb.text = "%s   -   BUY %s\n%s" % [car_name, GameData.format_ksh(int(info.get("price", 0))), note]
			cb.disabled = GameData.money < int(info.get("price", 0))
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


func set_race_info(pos: int, total: int, lap: int, laps: int, t: float, race_state: String) -> void:
	_pos_label.text = "POS %d / %d" % [pos, total]
	_lap_label.text = "LAP %d / %d     %d:%05.2f" % [lap, laps, int(t) / 60, fmod(t, 60.0)]


func show_big(text: String, seconds: float = 1.0) -> void:
	_big_label.text = text
	_big_label.visible = true
	_big_time = seconds


func show_race_again(v: bool) -> void:
	_again_btn.visible = v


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
	if _big_time > 0.0:
		_big_time -= delta
		if _big_time <= 0.0:
			_big_label.visible = false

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

extends Node

const Link := preload("res://link.gd")
const Graph := preload("res://graph.gd")
const View2D := preload("res://view2d.gd")
const View3D := preload("res://view3d.gd")

const PLAYER_COLORS := [Color("38d6ff"), Color("ffb338"), Color("c77dff"), Color("5dff9b")]
const ZOMBIE_COLORS := [Color("5f9a46"), Color("b0714a"), Color("8a97a3"), Color("e0e4d4"), Color("d63bd6")]
const SECTOR_COLORS := [Color("5ff2c4"), Color("5ab0ff"), Color("ff6a4d"), Color("ffd45c"), Color("b08cff"), Color("3fd8ff"), Color("ff9ec4"), Color("9fd45a"), Color("8cffe0")]
const CAMERA_NAMES := ["First person", "Third person", "Top"]
const LAYOUT_NAMES := ["3D + map", "3D only", "2D only", "3D | 2D"]
const OBJECTIVES := [
	"Recover the 3 power cells (research lab, living quarters, maintenance)",
	"Hold USE at the command console",
	"Hold USE at pump control to start the pumps",
	"Hold USE at reactor control. The noise will draw them in",
	"Destroy the Warden",
	"Get everyone still standing into the escape pod bay"]
const HELP_ONE := "WASD move    mouse or left/right arrows turn (click to grab mouse)\nSpace/click fire    E use or hold    Shift sneak    Q weapon    R reload\nF torch    G sonar    C camera    V layout    M whole 2D map    T chat\nF1 help    F2 graphics    F3 metrics    F4 record    Esc mouse    F10 leave"
const HELP_TWO := "P1: W/S move, A/D turn, Space fire, E use, Q weapon,\nR reload, F torch, Shift sneak\nP2: Up/Down move, Left/Right turn, Enter fire, / use,\n. weapon, , reload, ; torch, ' sneak\nC camera   V layout   T chat   G sonar   F1 help"

var grid: Array = []
var tile := 40.0
var sectors: Array = []
var door_defs: Array = []
var consoles: Array = []
var players := {}
var zombies := {}
var shots: Array = []
var items: Array = []
var goals: Array = []
var water: Array = [0, 0, 0, 0, 0, 0, 0, 0, 0]
var breach: Array = [0, 0, 0, 0, 0, 0, 0, 0, 0]
var door_state: Array = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
var local_slots: Array = []

var links: Array = []
var snapshot := {}
var server := {}
var server_os := ""
var layout := 0
var camera_mode := 0
var yaw := [-PI / 2, -PI / 2]
var yaw_ready := [false, false]
var last_health := [100, 100]
var input_wait := 0.0
var second_wait := 0.0

var frame_times: Array[float] = []
var update_gaps: Array[float] = []
var last_update_at := 0.0
var last_tick := -1
var lost_updates := 0
var snapshot_bytes := 0
var rates := {"in": 0.0, "out": 0.0, "min": 0, "mout": 0, "updates": 0}
var update_count := 0
var previous := [0, 0, 0, 0]
var low_fps := 0.0
var metrics_mode := 1
var log_file: FileAccess
var log_seconds := 0

var boxes_3d: Array = []
var ports_3d: Array = []
var cameras: Array = []
var box_2d: SubViewportContainer
var port_2d: SubViewport
var map_view
var scene_3d
var damage_flash: Array = []
var crosshairs: Array = []
var viewmodels: Array = []

var layer: CanvasLayer
var menu: Control
var address_box: LineEdit
var code_box: LineEdit
var name_box: LineEdit
var two_box: CheckBox
var notice: Label
var top_label: Label
var squad_label: Label
var me_label: Label
var center_label: Label
var help_label: Label
var help_until := 0
var stats_label: Label
var chat_log: Label
var chat_box: LineEdit
var chat_lines: Array = []
var lobby_buttons: HBoxContainer
var end_button: Button
var graphs: VBoxContainer
var graph_list := {}

func _ready() -> void:
	var behind := CanvasLayer.new()
	behind.layer = 0
	add_child(behind)
	var screens := Control.new()
	screens.set_anchors_preset(Control.PRESET_FULL_RECT)
	screens.mouse_filter = Control.MOUSE_FILTER_IGNORE
	behind.add_child(screens)
	for i in 2:
		var pair := _make_screen(screens)
		var port: SubViewport = pair[1]
		port.msaa_3d = Viewport.MSAA_2X
		var camera := Camera3D.new()
		camera.near = 0.05
		if i == 0:
			port.own_world_3d = true
			scene_3d = View3D.new()
			scene_3d.world = self
			port.add_child(scene_3d)
		else:
			port.world_3d = ports_3d[0].find_world_3d()
		port.add_child(camera)
		camera.current = true
		boxes_3d.append(pair[0])
		ports_3d.append(port)
		cameras.append(camera)
		viewmodels.append(_make_viewmodel(camera, i))
	var flat_pair := _make_screen(screens)
	box_2d = flat_pair[0]
	port_2d = flat_pair[1]
	map_view = View2D.new()
	map_view.world = self
	port_2d.add_child(map_view)
	for port in ports_3d + [port_2d]:
		RenderingServer.viewport_set_measure_render_time(port.get_viewport_rid(), true)
	layer = CanvasLayer.new()
	layer.layer = 1
	add_child(layer)
	_build_hud()
	_build_menu()
	get_viewport().size_changed.connect(_arrange)
	_arrange()

func _make_screen(parent: Control) -> Array:
	var box := SubViewportContainer.new()
	box.stretch = true
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var port := SubViewport.new()
	box.add_child(port)
	parent.add_child(box)
	return [box, port]

func _make_viewmodel(camera: Camera3D, index: int) -> Node3D:
	var Models := preload("res://models.gd")
	var root := Node3D.new()
	camera.add_child(root)
	var body: MeshInstance3D = Models.part(root, Models.box(0.07, 0.09, 0.34), Models.material(Color("4a5663"), 0.15), Vector3(0, 0, 0))
	var barrel: MeshInstance3D = Models.part(root, Models.tube(0.022, 0.022, 0.24), Models.material(Color("1c242d")), Vector3(0, 0.025, -0.25), Vector3(PI / 2, 0, 0))
	var sight: MeshInstance3D = Models.part(root, Models.box(0.015, 0.02, 0.03), Models.material(Color("5ee6ff"), 2.0), Vector3(0, 0.065, -0.12))
	var hand: MeshInstance3D = Models.part(root, Models.capsule(0.045, 0.24), Models.material(PLAYER_COLORS[index].darkened(0.3)), Vector3(0.03, -0.11, 0.09), Vector3(0.9, 0, 0))
	var flash: MeshInstance3D = Models.part(root, Models.ball(0.05), Models.material(Color("ffd66b"), 4.0), Vector3(0, 0.025, -0.4))
	flash.name = "Flash"
	for node in [body, barrel, sight, hand, flash]:
		node.layers = 1 << (8 + index)
	root.scale = Vector3.ONE * 0.62
	root.position = Vector3(0.15, -0.13, -0.42)
	return root

func _label(parent: Node, text: String, size: int) -> Label:
	var label := Label.new()
	label.text = text
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.add_theme_font_size_override("font_size", size)
	label.add_theme_color_override("font_outline_color", Color.BLACK)
	label.add_theme_constant_override("outline_size", 5)
	parent.add_child(label)
	return label

func _button(parent: Node, text: String, action: Callable) -> Button:
	var button := Button.new()
	button.text = text
	button.focus_mode = Control.FOCUS_NONE
	button.pressed.connect(action)
	parent.add_child(button)
	return button

func _pin(control: Control, preset: int, rect: Rect2) -> void:
	control.set_anchors_preset(preset)
	control.offset_left = rect.position.x
	control.offset_top = rect.position.y
	control.offset_right = rect.end.x
	control.offset_bottom = rect.end.y

func _build_hud() -> void:
	for i in 2:
		var tint := ColorRect.new()
		tint.color = Color(0.85, 0.05, 0.05, 0.0)
		tint.mouse_filter = Control.MOUSE_FILTER_IGNORE
		layer.add_child(tint)
		damage_flash.append(tint)
		var cross := _label(layer, "+", 28)
		cross.visible = false
		crosshairs.append(cross)
	top_label = _label(layer, "", 18)
	_pin(top_label, Control.PRESET_TOP_LEFT, Rect2(14, 8, 820, 60))
	squad_label = _label(layer, "", 14)
	_pin(squad_label, Control.PRESET_TOP_LEFT, Rect2(14, 102, 420, 110))
	me_label = _label(layer, "", 18)
	_pin(me_label, Control.PRESET_BOTTOM_LEFT, Rect2(14, -62, 900, 56))
	chat_log = _label(layer, "", 15)
	chat_log.vertical_alignment = VERTICAL_ALIGNMENT_BOTTOM
	_pin(chat_log, Control.PRESET_BOTTOM_LEFT, Rect2(14, -250, 560, 140))
	chat_box = LineEdit.new()
	chat_box.max_length = 100
	chat_box.placeholder_text = "Message the squad, then press Enter"
	chat_box.visible = false
	chat_box.text_submitted.connect(_send_chat)
	_pin(chat_box, Control.PRESET_BOTTOM_LEFT, Rect2(14, -104, 460, 34))
	layer.add_child(chat_box)
	center_label = _label(layer, "", 24)
	center_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_pin(center_label, Control.PRESET_CENTER_TOP, Rect2(-500, 110, 1000, 130))
	help_label = _label(layer, "", 13)
	help_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_pin(help_label, Control.PRESET_CENTER_BOTTOM, Rect2(-290, -176, 580, 100))
	stats_label = _label(layer, "", 12)
	stats_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_pin(stats_label, Control.PRESET_TOP_RIGHT, Rect2(-560, 40, 546, 240))
	graphs = VBoxContainer.new()
	_pin(graphs, Control.PRESET_TOP_RIGHT, Rect2(-284, 300, 270, 216))
	layer.add_child(graphs)
	for spec in [["ping", "Ping", Color("5ee6ff")], ["frame", "Frame time", Color("ffd35c")], ["gap", "Update interval", Color("9dff7a")], ["tick", "QNX tick jitter", Color("ff8ad1")]]:
		var graph := Graph.new()
		graph.title = spec[1]
		graph.color = spec[2]
		graph.custom_minimum_size = Vector2(270, 50)
		graph.mouse_filter = Control.MOUSE_FILTER_IGNORE
		graphs.add_child(graph)
		graph_list[spec[0]] = graph
	lobby_buttons = HBoxContainer.new()
	lobby_buttons.alignment = BoxContainer.ALIGNMENT_CENTER
	_pin(lobby_buttons, Control.PRESET_CENTER, Rect2(-300, -20, 600, 44))
	layer.add_child(lobby_buttons)
	_button(lobby_buttons, "Start with bots  (1)", _command.bind(1, 3))
	_button(lobby_buttons, "Start without bots  (2)", _command.bind(1, 0))
	end_button = _button(layer, "Back to lobby  (L)", _command.bind(2, 0))
	_pin(end_button, Control.PRESET_CENTER, Rect2(-120, -20, 240, 44))
	lobby_buttons.visible = false
	end_button.visible = false
	graphs.visible = false

func _build_menu() -> void:
	menu = CenterContainer.new()
	menu.set_anchors_preset(Control.PRESET_FULL_RECT)
	layer.add_child(menu)
	var panel := PanelContainer.new()
	menu.add_child(panel)
	var margin := MarginContainer.new()
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 26)
	panel.add_child(margin)
	var column := VBoxContainer.new()
	column.custom_minimum_size = Vector2(480, 0)
	column.add_theme_constant_override("separation", 9)
	margin.add_child(column)
	_label(column, "TIDEBREAK", 44)
	_label(column, "Zombie survival in a flooding deep-sea station", 15)
	_label(column, "Server address", 13)
	address_box = LineEdit.new()
	address_box.text = "ws://127.0.0.1:8080"
	column.add_child(address_box)
	_label(column, "Room code", 13)
	code_box = LineEdit.new()
	code_box.placeholder_text = "or paste address#code above"
	column.add_child(code_box)
	_label(column, "Your name", 13)
	name_box = LineEdit.new()
	name_box.text = "Diver"
	name_box.max_length = 10
	column.add_child(name_box)
	two_box = CheckBox.new()
	two_box.text = "Two players on this keyboard (split screen)"
	column.add_child(two_box)
	_button(column, "Dive in", _join)
	notice = _label(column, "A QNX game server must be running", 13)

func _join() -> void:
	var url := address_box.text.strip_edges()
	var code := code_box.text.strip_edges()
	if "#" in url:
		code = url.get_slice("#", 1)
		url = url.get_slice("#", 0)
	if url.begins_with("https://"):
		url = "wss://" + url.trim_prefix("https://")
	if not url.begins_with("ws://") and not url.begins_with("wss://"):
		notice.text = "The address must start with ws:// or wss://"
		return
	if code == "":
		notice.text = "Enter the room code shown by the relay"
		return
	_reset()
	var base := name_box.text.strip_edges()
	if base == "":
		base = "Diver"
	var names: Array = [base, base + "_2"] if two_box.button_pressed else [base]
	for wanted in names:
		var link := Link.new()
		if not link.open(url, code, wanted):
			_reset()
			notice.text = "That address is not valid"
			return
		links.append(link)
		local_slots.append(-1)
	camera_mode = 1 if links.size() > 1 else 0
	for control in [address_box, code_box, name_box]:
		control.release_focus()
	notice.text = "Connecting..."
	_arrange()

func _reset() -> void:
	for link in links:
		link.close()
	links.clear()
	local_slots.clear()
	players.clear()
	zombies.clear()
	shots = []
	items = []
	goals = []
	snapshot = {}
	server = {}
	server_os = ""
	last_update_at = 0.0
	last_tick = -1
	lost_updates = 0
	update_gaps.clear()
	previous = [0, 0, 0, 0]
	yaw_ready = [false, false]
	chat_lines.clear()

func _leave(message: String) -> void:
	_reset()
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	menu.visible = true
	lobby_buttons.visible = false
	end_button.visible = false
	graphs.visible = false
	chat_box.visible = false
	for label in [top_label, squad_label, me_label, center_label, help_label, stats_label, chat_log]:
		label.text = ""
	for cross in crosshairs:
		cross.visible = false
	notice.text = message

func _command(code: int, value: int, who := -1) -> void:
	for i in links.size():
		if who == i or (who < 0 and local_slots[i] >= 0 and local_slots[i] == int(snapshot.get("host", -1))):
			links[i].send({"t": "cmd", "c": code, "v": value})

func _send_chat(text: String) -> void:
	var message := text.strip_edges()
	if message != "" and not links.is_empty():
		links[0].send({"t": "chat", "m": message})
	chat_box.text = ""
	chat_box.visible = false
	chat_box.release_focus()

func _arrange() -> void:
	var area := get_viewport().get_visible_rect().size
	var two := links.size() > 1
	var show_3d := layout != 2
	var width: float = area.x / 2.0 if layout == 3 else area.x
	var rects: Array = [Rect2(0, 0, width, area.y), Rect2()]
	if two:
		if layout == 3:
			rects = [Rect2(0, 0, width, area.y / 2 - 1), Rect2(0, area.y / 2 + 1, width, area.y / 2 - 1)]
		else:
			rects = [Rect2(0, 0, area.x / 2 - 1, area.y), Rect2(area.x / 2 + 1, 0, area.x / 2 - 1, area.y)]
	for i in 2:
		var shown: bool = show_3d and (i == 0 or two)
		boxes_3d[i].visible = shown
		boxes_3d[i].position = rects[i].position
		boxes_3d[i].size = rects[i].size
		ports_3d[i].render_target_update_mode = SubViewport.UPDATE_ALWAYS if shown else SubViewport.UPDATE_DISABLED
		damage_flash[i].position = rects[i].position
		damage_flash[i].size = rects[i].size
		crosshairs[i].position = rects[i].get_center() - Vector2(8, 20)
	map_view.mini = layout == 0
	box_2d.visible = layout != 1
	port_2d.render_target_update_mode = SubViewport.UPDATE_ALWAYS if layout != 1 else SubViewport.UPDATE_DISABLED
	if layout == 0:
		var size := Vector2(288, 180)
		box_2d.position = Vector2((area.x - size.x) / 2.0, area.y - size.y - 6) if two else Vector2(area.x - size.x - 10, area.y - size.y - 10)
		box_2d.size = size
		box_2d.modulate = Color(1, 1, 1, 0.92)
	else:
		box_2d.position = Vector2(area.x / 2.0 + 2, 0) if layout == 3 else Vector2.ZERO
		box_2d.size = Vector2(area.x / 2.0 - 2, area.y) if layout == 3 else area
		box_2d.modulate = Color.WHITE

func _process(delta: float) -> void:
	frame_times.append(delta * 1000.0)
	if frame_times.size() > 300:
		frame_times.remove_at(0)
	for i in links.size():
		if i >= links.size():
			return
		var link = links[i]
		for data in link.poll(delta):
			if not _receive(i, data):
				return
		if link.closed_reason != "":
			_leave("Disconnected: " + link.closed_reason)
			return
	if links.is_empty():
		return
	_smooth(delta)
	_turn(delta)
	_place_cameras(delta)
	input_wait -= delta
	if input_wait <= 0.0:
		input_wait = maxf(0.0, input_wait + 0.05)
		_send_inputs()
	for tint in damage_flash:
		tint.color.a = move_toward(tint.color.a, 0.0, delta * 0.9)
	second_wait -= delta
	if second_wait <= 0.0:
		second_wait += 1.0
		_each_second()

func _receive(index: int, data: Dictionary) -> bool:
	match data.get("t"):
		"map":
			server_os = str(data.get("os", ""))
			if not server_os.begins_with("QNX") or data.get("game") != "tidebreak":
				_leave("This game only works with its QNX server")
				return false
			grid = data.grid
			tile = float(data.tile)
			sectors = data.sectors
			door_defs = data.doors
			consoles = data.consoles
		"s":
			if server_os == "":
				return true
			local_slots[index] = int(data.me)
			links[index].acknowledge(int(data.get("ack", 0)))
			if index == 0:
				_apply(data)
			else:
				_merge_zombies(data.z)
		"srv":
			if index == 0:
				server = data
				graph_list.tick.push(float(data.jit))
		"chat":
			if index == 0:
				chat_lines.append({"text": "%s: %s" % [data.name, data.m], "until": Time.get_ticks_msec() + 14000})
				if chat_lines.size() > 6:
					chat_lines.remove_at(0)
				_update_chat()
		"full":
			_leave("The squad is full")
			return false
	return true

func _apply(data: Dictionary) -> void:
	var now := Time.get_ticks_usec() / 1000.0
	if last_update_at > 0.0:
		update_gaps.append(now - last_update_at)
		if update_gaps.size() > 100:
			update_gaps.remove_at(0)
		graph_list.gap.push(now - last_update_at)
	last_update_at = now
	var number := int(data.k)
	if last_tick >= 0 and number > last_tick + 1:
		lost_updates += number - last_tick - 1
	last_tick = number
	update_count += 1
	snapshot_bytes = int(data.bytes)
	snapshot = data
	menu.visible = false
	var seen := {}
	for row in data.pl:
		var slot := int(row[0])
		var target := Vector2(row[2], row[3])
		var old = players.get(slot)
		var start: Vector2 = target if old == null or old.pos.distance_to(target) > 120.0 else old.pos
		var angle := deg_to_rad(float(row[4]))
		players[slot] = {"label": str(row[1]), "pos": start, "target": target,
			"angle": angle if old == null else old.angle, "face": angle, "hp": int(row[5]), "down": int(row[6]) == 1,
			"gun": int(row[7]), "clip": int(row[8]), "shells": int(row[9]), "kills": int(row[10]), "revive": int(row[11]),
			"bot": int(row[12]) == 1, "torch": int(row[13]) == 1, "sneak": int(row[14]) == 1, "reload": int(row[15]) == 1}
		seen[slot] = true
	for slot in players.keys():
		if not seen.has(slot):
			players.erase(slot)
	var alive := {}
	for row in data.z:
		_store_zombie(row, number)
		alive[int(row[0])] = true
	# the second local player may still see zombies the first one cannot
	for id in zombies.keys():
		if not alive.has(id) and number - zombies[id].seen > (1 if links.size() == 1 else 3):
			zombies.erase(id)
	shots = []
	for row in data.sh:
		var slot := int(row[5])
		shots.append({"a": Vector2(row[0], row[1]), "b": Vector2(row[2], row[3]), "gun": int(row[4]), "by": slot})
	items = data.items
	goals = data.goals
	water = data.water
	breach = data.breach
	door_state = data.doors
	for i in local_slots.size():
		var p = players.get(local_slots[i])
		if p != null:
			if p.hp < last_health[i]:
				damage_flash[i].color.a = 0.35
			last_health[i] = p.hp
			if not yaw_ready[i]:
				yaw[i] = p.face
				yaw_ready[i] = true
	_update_hud()

func _store_zombie(row: Array, number: int) -> void:
	var id := int(row[0])
	var target := Vector2(row[2], row[3])
	var old = zombies.get(id)
	var start := target
	if old != null and old.pos.distance_to(target) < 80.0:
		start = old.pos
	zombies[id] = {"type": int(row[1]), "pos": start, "target": target, "face": deg_to_rad(float(row[4])),
		"hp": int(row[5]), "state": int(row[6]), "seen": number}

func _merge_zombies(rows: Array) -> void:
	for row in rows:
		_store_zombie(row, last_tick)

func _smooth(delta: float) -> void:
	var weight := 1.0 - exp(-delta * 20.0)
	for p in players.values():
		p.pos = p.pos.lerp(p.target, weight)
		p.angle = lerp_angle(p.angle, p.face, weight)
	for z in zombies.values():
		z.pos = z.pos.lerp(z.target, weight)
	for i in local_slots.size():
		var me = players.get(local_slots[i])
		if me != null and _relative():
			me.angle = yaw[i]

func _relative() -> bool:
	return layout != 2 and camera_mode != 2

func _key(code: Key) -> bool:
	return Input.is_physical_key_pressed(code)

func _turn(delta: float) -> void:
	if chat_box.visible or not _relative():
		return
	var rate := 2.7 * delta
	if links.size() == 1:
		yaw[0] += (float(_key(KEY_RIGHT)) - float(_key(KEY_LEFT))) * rate
	else:
		yaw[0] += (float(_key(KEY_D)) - float(_key(KEY_A))) * rate
		yaw[1] += (float(_key(KEY_RIGHT)) - float(_key(KEY_LEFT))) * rate

func _input(event: InputEvent) -> void:
	if menu.visible or links.is_empty():
		return
	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED and _relative() and links.size() == 1:
		yaw[0] += event.relative.x * 0.0032

func _place_cameras(delta: float) -> void:
	for i in 2:
		var active: bool = boxes_3d[i].visible and i < local_slots.size() and players.has(local_slots[i])
		crosshairs[i].visible = active and camera_mode == 0
		viewmodels[i].visible = active and camera_mode == 0
		if not active:
			continue
		scene_3d.place_camera(cameras[i], local_slots[i], camera_mode, yaw[i], delta)
		cameras[i].cull_mask = (cameras[i].cull_mask & 0xFF) | (1 << (8 + i)) | 1
		var firing := false
		for shot in shots:
			firing = firing or shot.by == local_slots[i]
		viewmodels[i].get_node("Flash").visible = firing
		viewmodels[i].position.z = lerpf(viewmodels[i].position.z, -0.36 if firing else -0.42, minf(1.0, delta * 25.0))

func _vector(forward: float, strafe: float, angle: float) -> Vector2:
	return Vector2.from_angle(angle) * forward + Vector2.from_angle(angle + PI / 2) * strafe

func _send_inputs() -> void:
	if menu.visible:
		return
	var single := links.size() == 1
	for i in links.size():
		var me = players.get(local_slots[i])
		if me == null:
			continue
		var move := Vector2.ZERO
		var buttons := 0
		var fire := false
		if not chat_box.visible:
			var use_key := false
			var sneak := false
			var up := false
			var down := false
			var left := false
			var right := false
			if i == 0:
				up = _key(KEY_W)
				down = _key(KEY_S)
				left = _key(KEY_A)
				right = _key(KEY_D)
				fire = _key(KEY_SPACE)
				use_key = _key(KEY_E)
				sneak = _key(KEY_SHIFT)
				if single:
					fire = fire or (Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT) and (Input.mouse_mode == Input.MOUSE_MODE_CAPTURED or not _relative()))
			else:
				up = _key(KEY_UP)
				down = _key(KEY_DOWN)
				left = _key(KEY_LEFT)
				right = _key(KEY_RIGHT)
				fire = _key(KEY_ENTER) or _key(KEY_KP_ENTER)
				use_key = _key(KEY_SLASH)
				sneak = _key(KEY_APOSTROPHE)
			var forward := float(up) - float(down)
			var sideways := float(right) - float(left)
			if _relative():
				move = _vector(forward, sideways if single else 0.0, yaw[i])
			else:
				if single:
					sideways = clampf(sideways + float(_key(KEY_RIGHT)) - float(_key(KEY_LEFT)), -1, 1)
					forward = clampf(forward + float(_key(KEY_UP)) - float(_key(KEY_DOWN)), -1, 1)
				move = Vector2(sideways, -forward)
				if move != Vector2.ZERO:
					yaw[i] = move.angle()
				if single and Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT):
					var aim = _mouse_point()
					if aim != null:
						yaw[i] = (aim - me.pos).angle()
			if fire:
				buttons |= 1
			if use_key:
				buttons |= 2
			if sneak:
				buttons |= 4
		# keyboard aiming gets extra help from the server; mouse aiming in first person does not
		if not single or not _relative() or Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
			buttons |= 8
		move = move.limit_length(1.0)
		var heading := posmod(int(round(rad_to_deg(yaw[i]))), 360)
		links[i].send_input(Vector2i(int(move.x * 100), int(move.y * 100)), heading, buttons)

func _mouse_point():
	if box_2d.visible and box_2d.get_global_rect().has_point(box_2d.get_global_mouse_position()) and layout != 0:
		return map_view.mouse_world()
	if boxes_3d[0].visible and camera_mode == 2:
		var mouse: Vector2 = boxes_3d[0].get_local_mouse_position()
		var from: Vector3 = cameras[0].project_ray_origin(mouse)
		var direction: Vector3 = cameras[0].project_ray_normal(mouse)
		if direction.y < -0.01:
			var hit: Vector3 = from + direction * ((0.6 - from.y) / direction.y)
			return Vector2(hit.x, hit.z) * tile
	return null

func _unhandled_input(event: InputEvent) -> void:
	if menu.visible or links.is_empty():
		return
	if event is InputEventMouseButton and event.pressed and links.size() == 1 and _relative():
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
		return
	if not (event is InputEventKey) or not event.pressed or event.echo:
		return
	var key: Key = event.physical_keycode
	if chat_box.visible:
		if key == KEY_ESCAPE:
			_send_chat("")
		return
	match key:
		KEY_T:
			chat_box.visible = true
			chat_box.grab_focus()
			get_viewport().set_input_as_handled()
		KEY_C:
			camera_mode = (camera_mode + 1) % 3
		KEY_V:
			layout = (layout + 1) % 4
			if layout == 2:
				Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
			_arrange()
		KEY_M:
			map_view.whole_map = not map_view.whole_map
		KEY_F1:
			help_label.visible = not help_label.visible
			help_until = -1
		KEY_F2:
			var high: bool = not scene_3d.high_quality
			scene_3d.set_quality(high)
			for port in ports_3d:
				port.msaa_3d = Viewport.MSAA_2X if high else Viewport.MSAA_DISABLED
				port.scaling_3d_scale = 1.0 if high else 0.7
		KEY_F3:
			metrics_mode = (metrics_mode + 1) % 3
			_update_stats()
		KEY_F4:
			_toggle_log()
		KEY_F10:
			_leave("You left the match")
		KEY_ESCAPE:
			Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		KEY_1:
			_command(1, 3)
		KEY_2:
			_command(1, 0)
		KEY_L:
			_command(2, 0)
		KEY_G:
			_command(6, 0, 0)
		KEY_F:
			_command(3, 0, 0)
		KEY_Q:
			_command(4, 0, 0)
		KEY_R:
			_command(5, 0, 0)
		KEY_SEMICOLON:
			_command(3, 0, 1)
		KEY_PERIOD:
			_command(4, 0, 1)
		KEY_COMMA:
			_command(5, 0, 1)

func _objective() -> String:
	var stage := int(snapshot.stage)
	var text: String = OBJECTIVES[stage]
	if stage == 0:
		text += "   [%d / 3]" % snapshot.cells
	elif stage != 4 and int(snapshot.prog) > 0:
		text += "   %d%%" % snapshot.prog
	return text

func _sector_name(point: Vector2) -> String:
	var at := point / tile
	for s in sectors:
		if Rect2(s[0], s[1], s[2], s[3]).has_point(at):
			return s[4]
	return "CORRIDOR"

func _update_hud() -> void:
	var phase := int(snapshot.ph)
	var hosting: bool = int(snapshot.host) in local_slots
	lobby_buttons.visible = phase == 0 and hosting
	end_button.visible = phase == 2 and hosting
	var lines := PackedStringArray()
	for slot in players:
		var p = players[slot]
		lines.append("%s%s   %s" % [p.label, "  (bot)" if p.bot else "", "DOWN" if p.down else "%d hp" % p.hp])
	squad_label.text = "\n".join(lines)
	var mine := PackedStringArray()
	var warnings := PackedStringArray()
	for i in local_slots.size():
		var p = players.get(local_slots[i])
		if p == null:
			continue
		var gun := "SHOTGUN %d / %d" % [p.clip, p.shells] if p.gun == 1 else "PISTOL %d" % p.clip
		if p.reload:
			gun += " reloading"
		mine.append("P%d  %s   health %d   %s   kills %d%s%s" % [i + 1, _sector_name(p.pos), p.hp, gun, p.kills, "   sneaking" if p.sneak else "", "" if p.torch else "   torch off"])
		if p.down:
			warnings.append("P%d is down. A teammate must stand close" % (i + 1))
		var here := _sector_name(p.pos)
		for s in sectors.size():
			if sectors[s][4] == here:
				if breach[s] > 0:
					warnings.append("Hull breach here! Hold USE at the red valve (top left of the room)  %d%%" % (breach[s] - 1))
				elif water[s] > 45:
					warnings.append("Deep water: you are slower" + (" and drowning" if water[s] > 85 else ""))
	me_label.text = "\n".join(mine)
	if phase == 0:
		top_label.text = ""
		center_label.text = "LOBBY: %d in the squad\nRestore the station, kill the Warden and escape" % players.size()
		if not hosting:
			center_label.text += "\nWaiting for the host"
	else:
		var flooded := PackedStringArray()
		for s in sectors.size():
			if breach[s] > 0:
				flooded.append(sectors[s][4])
		top_label.text = "OBJECTIVE: %s\n%d:%02d   infected in station %d   sonar %s%s" % [_objective(), int(snapshot.time) / 60, int(snapshot.time) % 60,
			snapshot.total, "ready (G)" if int(snapshot.sonarw) == 0 else "%ds" % snapshot.sonarw,
			"" if flooded.is_empty() else "\nBREACH: " + ", ".join(flooded)]
		if phase == 2:
			center_label.text = "YOU ESCAPED THE STATION" if int(snapshot.win) == 1 else "THE SQUAD WAS LOST"
			Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		else:
			center_label.text = "\n".join(warnings)
	help_label.text = HELP_TWO if links.size() > 1 else HELP_ONE
	_pin(help_label, Control.PRESET_CENTER_BOTTOM, Rect2(-290, -300 if links.size() > 1 else -176, 580, 100))
	if phase != 1:
		help_until = 0
		help_label.visible = true
	elif help_until == 0:
		help_until = Time.get_ticks_msec() + 15000
	elif help_until > 0 and Time.get_ticks_msec() > help_until:
		help_until = -1
		help_label.visible = false

func _update_chat() -> void:
	var now := Time.get_ticks_msec()
	chat_lines = chat_lines.filter(func(line): return line.until > now)
	var text := PackedStringArray()
	for line in chat_lines:
		text.append(line.text)
	chat_log.text = "\n".join(text)

func _percentile(values: Array, fraction: float) -> float:
	if values.is_empty():
		return 0.0
	var sorted := values.duplicate()
	sorted.sort()
	return sorted[int((sorted.size() - 1) * fraction)]

func _average(values: Array) -> float:
	if values.is_empty():
		return 0.0
	var total := 0.0
	for v in values:
		total += v
	return total / values.size()

func _update_gap_jitter() -> float:
	var total := 0.0
	for gap in update_gaps:
		total += absf(gap - 50.0)
	return total / maxi(1, update_gaps.size())

func _each_second() -> void:
	var now := [0, 0, 0, 0]
	for link in links:
		now[0] += link.bytes_in
		now[1] += link.bytes_out
		now[2] += link.messages_in
		now[3] += link.messages_out
	rates = {"in": (now[0] - previous[0]) / 1024.0, "out": (now[1] - previous[1]) / 1024.0,
		"min": now[2] - previous[2], "mout": now[3] - previous[3], "updates": update_count}
	previous = now
	update_count = 0
	var slow := _percentile(frame_times, 0.99)
	low_fps = 1000.0 / slow if slow > 0.0 else 0.0
	for link in links:
		link.send({"t": "report", "ping": int(link.ping), "jit": int(link.jitter), "fps": int(Engine.get_frames_per_second())})
	if not links.is_empty():
		graph_list.ping.push(links[0].ping)
		graph_list.frame.push(_average(frame_times.slice(-60)))
	_update_chat()
	_update_stats()
	_write_log()

func _render_ms(port: SubViewport) -> Array:
	if port.render_target_update_mode == SubViewport.UPDATE_DISABLED:
		return [0.0, 0.0]
	var rid := port.get_viewport_rid()
	return [RenderingServer.viewport_get_measured_render_time_cpu(rid), RenderingServer.viewport_get_measured_render_time_gpu(rid)]

func _metrics() -> Dictionary:
	var link = links[0]
	var a := _render_ms(ports_3d[0])
	var b := _render_ms(ports_3d[1])
	var flat := _render_ms(port_2d)
	return {
		"fps": Engine.get_frames_per_second(), "low_fps": low_fps, "frame_ms": _average(frame_times),
		"render3d_cpu_ms": a[0] + b[0], "render3d_gpu_ms": a[1] + b[1], "render2d_cpu_ms": flat[0], "render2d_gpu_ms": flat[1],
		"draw_calls": Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME),
		"video_mb": Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1048576.0,
		"memory_mb": Performance.get_monitor(Performance.MEMORY_STATIC) / 1048576.0,
		"ping_ms": link.ping, "ping_avg_ms": _average(link.pings), "ping_p95_ms": _percentile(link.pings, 0.95), "jitter_ms": link.jitter,
		"relay_ping_ms": link.relay_ping, "server_part_ms": maxf(0.0, link.ping - link.relay_ping), "input_to_update_ms": link.input_latency,
		"updates_per_s": rates.updates, "update_jitter_ms": _update_gap_jitter(), "missed_updates": lost_updates,
		"kb_in_s": rates["in"], "kb_out_s": rates["out"], "msgs_in_s": rates["min"], "msgs_out_s": rates.mout, "snapshot_bytes": snapshot_bytes,
		"visible_infected": zombies.size()}

func _update_stats() -> void:
	graphs.visible = metrics_mode == 2 and not menu.visible
	if server_os == "" or links.is_empty() or metrics_mode == 0:
		stats_label.text = ""
		return
	var m := _metrics()
	var text := "FPS %d  ping %.0f ms  QNX tick jitter %.2f ms  [F3]" % [m.fps, m.ping_ms, float(server.get("jit", 0.0))]
	if metrics_mode == 2:
		text = "%s%s\n" % [server_os, "   RECORDING" if log_file else ""]
		text += "FPS %d   1%% low %.0f   frame %.1f ms\n" % [m.fps, m.low_fps, m.frame_ms]
		text += "render 3D cpu %.1f gpu %.1f ms   2D cpu %.1f gpu %.1f ms\n" % [m.render3d_cpu_ms, m.render3d_gpu_ms, m.render2d_cpu_ms, m.render2d_gpu_ms]
		text += "draw calls %d   video %.0f MB   memory %.0f MB\n" % [m.draw_calls, m.video_mb, m.memory_mb]
		text += "ping %.1f  avg %.1f  p95 %.1f  jitter %.1f ms\n" % [m.ping_ms, m.ping_avg_ms, m.ping_p95_ms, m.jitter_ms]
		text += "relay %.1f + server %.1f ms   input to update %.1f ms\n" % [m.relay_ping_ms, m.server_part_ms, m.input_to_update_ms]
		text += "updates %d/s   interval jitter %.1f ms   missed %d\n" % [m.updates_per_s, m.update_jitter_ms, m.missed_updates]
		text += "in %.1f KB/s %d msg/s   out %.1f KB/s %d msg/s   update %d B\n" % [m.kb_in_s, m.msgs_in_s, m.kb_out_s, m.msgs_out_s, m.snapshot_bytes]
		if not server.is_empty():
			text += "QNX %d Hz   tick jitter %.2f  p99 %.2f  max %.2f ms\n" % [server.hz, server.jit, server.p99, server.jitmax]
			text += "tick work %.2f  max %.2f ms (%.1f%% of budget)   input wait %.1f ms\n" % [server.exec, server.execmax, server.execpct, server.wait]
			text += "late %d   overrun %d   dropped %d   cpu %.1f%%\n" % [server.late, server.over, server.dropped, server.cpu]
			text += "QNX in %d msg/s %.1f KB/s   out %d msg/s %.1f KB/s\n" % [server.rx, server.kbin, server.tx, server.kbout]
			text += "players %d   infected %d (shown %d)" % [server.players, server.zombies, m.visible_infected]
	stats_label.text = text
	if metrics_mode == 2:
		var back := StyleBoxFlat.new()
		back.bg_color = Color(0.0, 0.03, 0.06, 0.82)
		back.set_content_margin_all(5)
		stats_label.add_theme_stylebox_override("normal", back)
		_pin(stats_label, Control.PRESET_TOP_RIGHT, Rect2(-480, 40, 470, 250))
	else:
		stats_label.remove_theme_stylebox_override("normal")
		_pin(stats_label, Control.PRESET_TOP_RIGHT, Rect2(-560, 40, 546, 24))

func _toggle_log() -> void:
	if log_file:
		log_file.close()
		log_file = null
		chat_lines.append({"text": "Metrics recording saved", "until": Time.get_ticks_msec() + 8000})
	elif not links.is_empty():
		var path := "user://metrics_%d.csv" % int(Time.get_unix_time_from_system())
		log_file = FileAccess.open(path, FileAccess.WRITE)
		log_seconds = 0
		if log_file:
			chat_lines.append({"text": "Recording metrics to " + path.get_file(), "until": Time.get_ticks_msec() + 12000})
	_update_chat()

func _write_log() -> void:
	if not log_file or links.is_empty() or server_os == "":
		return
	var row := _metrics()
	row["layout"] = LAYOUT_NAMES[layout]
	row["camera"] = CAMERA_NAMES[camera_mode]
	row["quality"] = "high" if scene_3d.high_quality else "low"
	for key in ["hz", "jit", "p99", "jitmax", "exec", "execmax", "wait", "late", "over", "dropped", "cpu", "zombies"]:
		row["qnx_" + key] = server.get(key, 0)
	if log_seconds == 0:
		log_file.store_csv_line(PackedStringArray(["second"] + row.keys()))
	log_seconds += 1
	var values := PackedStringArray([str(log_seconds)])
	for value in row.values():
		values.append(str(value))
	log_file.store_csv_line(values)
	log_file.flush()

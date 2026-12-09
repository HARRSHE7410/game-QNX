extends Node

const World := preload("res://world.gd")
const Graph := preload("res://graph.gd")
const PHASE_LOBBY := 0
const PHASE_PLAY := 1
const PHASE_MEETING := 2
const PHASE_END := 3
const MODE_NAMES := ["Training", "Co-op", "Saboteur"]
const INTERP_MS := 100.0

var socket: WebSocketPeer
var joined_sent := false
var snap := {}
var server_stats := {}
var history := {}
var predicted := Vector2.ZERO
var has_position := false
var input_seq := 0
var last_input := []
var input_clock := 0.0
var ping_clock := 0.0
var report_clock := 0.0
var rtt := 0.0
var rtt_jitter := 0.0
var snap_gap := 50.0
var snap_jitter := 0.0
var last_snap_ms := 0.0
var snap_count := 0
var snap_rate := 0
var rate_clock := 0.0
var lost := 0
var last_tick := -1
var faces := {}
var meeting_key := ""
var server_os := ""
var relay_rtt := 0.0
var pings: Array[float] = []
var frames: Array[float] = []
var bytes_in := 0
var bytes_out := 0
var kb_in := 0.0
var kb_out := 0.0
var stats_clock := 0.0

var world: Node2D
var camera: Camera2D
var menu: Control
var invite_box: LineEdit
var chat_log: RichTextLabel
var chat_box: LineEdit
var graph: Control
var tasks_label: Label
var actions: HBoxContainer
var kill_button: Button
var report_button: Button
var sonar_button: Button
var url_box: LineEdit
var room_box: LineEdit
var name_box: LineEdit
var menu_status: Label
var hud: Control
var bars := []
var title_label: Label
var hint_label: Label
var alerts_label: Label
var stats_panel: PanelContainer
var stats_label: Label
var start_button: Button
var center_panel: PanelContainer
var center_box: VBoxContainer


func _ready() -> void:
	world = World.new()
	add_child(world)
	camera = Camera2D.new()
	camera.zoom = Vector2(1.25, 1.25)
	camera.position = Vector2(800, 440)
	add_child(camera)
	var layer := CanvasLayer.new()
	add_child(layer)
	_build_menu(layer)
	_build_hud(layer)
	_show_menu("")


func _full(control: Control, parent: Node) -> void:
	parent.add_child(control)
	control.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	control.mouse_filter = Control.MOUSE_FILTER_IGNORE


func _label(parent: Node, text: String, size: int) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", size)
	label.add_theme_color_override("font_outline_color", Color.BLACK)
	label.add_theme_constant_override("outline_size", 4)
	parent.add_child(label)
	return label


func _build_menu(layer: CanvasLayer) -> void:
	menu = CenterContainer.new()
	_full(menu, layer)
	var panel := PanelContainer.new()
	menu.add_child(panel)
	var box := VBoxContainer.new()
	box.custom_minimum_size = Vector2(460, 0)
	box.add_theme_constant_override("separation", 10)
	panel.add_child(box)
	_label(box, "DEEP SEA SABOTEUR", 34).horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_label(box, "Invite (paste address#code), or fill the two boxes below", 14)
	invite_box = LineEdit.new()
	invite_box.placeholder_text = "wss://name.trycloudflare.com#roomcode"
	box.add_child(invite_box)
	_label(box, "Server address", 14)
	url_box = LineEdit.new()
	url_box.text = "ws://127.0.0.1:8080"
	box.add_child(url_box)
	_label(box, "Room code", 14)
	room_box = LineEdit.new()
	box.add_child(room_box)
	_label(box, "Diver name", 14)
	name_box = LineEdit.new()
	name_box.max_length = 12
	name_box.text = "Diver%d" % (randi() % 90 + 10)
	box.add_child(name_box)
	var join := Button.new()
	join.text = "Dive in"
	join.pressed.connect(_connect_server)
	box.add_child(join)
	menu_status = _label(box, "", 14)
	menu_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART


func _build_hud(layer: CanvasLayer) -> void:
	hud = Control.new()
	_full(hud, layer)
	var left := VBoxContainer.new()
	left.position = Vector2(16, 12)
	hud.add_child(left)
	for i in 3:
		var row := HBoxContainer.new()
		left.add_child(row)
		var tag := _label(row, ["Hull", "Oxygen", "Power"][i], 15)
		tag.custom_minimum_size = Vector2(70, 0)
		var bar := ProgressBar.new()
		bar.custom_minimum_size = Vector2(200, 20)
		bar.modulate = World.RES_COLORS[i]
		row.add_child(bar)
		bars.append(bar)
	title_label = _label(left, "", 18)
	tasks_label = _label(left, "", 14)
	tasks_label.modulate = Color("ffe29a")
	alerts_label = _label(left, "", 14)

	stats_panel = PanelContainer.new()
	hud.add_child(stats_panel)
	stats_panel.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	stats_panel.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	stats_panel.offset_top = 12
	stats_panel.offset_right = -12
	var stats_column := VBoxContainer.new()
	stats_panel.add_child(stats_column)
	stats_label = _label(stats_column, "", 12)
	graph = Graph.new()
	stats_column.add_child(graph)

	var chat := VBoxContainer.new()
	hud.add_child(chat)
	chat.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT)
	chat.grow_vertical = Control.GROW_DIRECTION_BEGIN
	chat.offset_left = 12
	chat.offset_bottom = -46
	chat_log = RichTextLabel.new()
	chat_log.custom_minimum_size = Vector2(350, 150)
	chat_log.scroll_following = true
	chat_log.mouse_filter = Control.MOUSE_FILTER_IGNORE
	chat_log.add_theme_font_size_override("normal_font_size", 14)
	chat_log.add_theme_color_override("font_outline_color", Color.BLACK)
	chat_log.add_theme_constant_override("outline_size", 4)
	chat.add_child(chat_log)
	chat_box = LineEdit.new()
	chat_box.placeholder_text = "T to chat, Enter to send, Esc to close"
	chat_box.max_length = 100
	chat_box.text_submitted.connect(_send_chat)
	chat_box.gui_input.connect(func(e):
		if e is InputEventKey and e.pressed and e.keycode == KEY_ESCAPE:
			chat_box.release_focus())
	chat.add_child(chat_box)

	actions = HBoxContainer.new()
	hud.add_child(actions)
	actions.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_RIGHT)
	actions.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	actions.grow_vertical = Control.GROW_DIRECTION_BEGIN
	actions.offset_right = -14
	actions.offset_bottom = -46
	kill_button = _action_button("Eliminate [F]", 4)
	report_button = _action_button("Report / Alarm [R]", 2)
	sonar_button = _action_button("Sonar ping [G]", 5)

	hint_label = _label(hud, "", 18)
	hint_label.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_WIDE)
	hint_label.grow_vertical = Control.GROW_DIRECTION_BEGIN
	hint_label.offset_bottom = -14
	hint_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER

	start_button = Button.new()
	start_button.text = "Start mission (Enter)"
	start_button.focus_mode = Control.FOCUS_NONE
	start_button.pressed.connect(func(): _command(1, -1))
	hud.add_child(start_button)
	start_button.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM)
	start_button.grow_horizontal = Control.GROW_DIRECTION_BOTH
	start_button.grow_vertical = Control.GROW_DIRECTION_BEGIN
	start_button.offset_bottom = -56

	var center := CenterContainer.new()
	_full(center, hud)
	center_panel = PanelContainer.new()
	var solid := StyleBoxFlat.new()
	solid.bg_color = Color(0.04, 0.09, 0.14, 0.97)
	solid.border_color = Color("6d93ad")
	solid.set_border_width_all(2)
	solid.set_content_margin_all(16)
	center_panel.add_theme_stylebox_override("panel", solid)
	center.add_child(center_panel)
	center_box = VBoxContainer.new()
	center_box.custom_minimum_size = Vector2(380, 0)
	center_panel.add_child(center_box)


func _action_button(text: String, code: int) -> Button:
	var button := Button.new()
	button.text = text
	button.custom_minimum_size = Vector2(0, 44)
	button.focus_mode = Control.FOCUS_NONE
	button.pressed.connect(func(): _command(code, -1))
	actions.add_child(button)
	return button


func _send_chat(text: String) -> void:
	if text.strip_edges() != "":
		_send({"t": "chat", "m": text.strip_edges()})
	chat_box.clear()
	chat_box.release_focus()


func _typing() -> bool:
	return chat_box.has_focus()


func _show_menu(message: String) -> void:
	menu.visible = true
	hud.visible = false
	world.visible = false
	menu_status.text = message


func _connect_server() -> void:
	if socket:
		socket.close()
	socket = WebSocketPeer.new()
	socket.inbound_buffer_size = 1 << 18
	joined_sent = false
	snap = {}
	server_stats = {}
	history = {}
	has_position = false
	last_tick = -1
	lost = 0
	input_seq = 0
	last_input = []
	meeting_key = ""
	chat_log.clear()
	server_stats = {}
	server_os = ""
	relay_rtt = 0.0
	rtt = 0.0
	rtt_jitter = 0.0
	pings.clear()
	var invite := invite_box.text.strip_edges()
	if invite.contains("#"):
		url_box.text = invite.get_slice("#", 0)
		room_box.text = invite.get_slice("#", 1)
	var url := url_box.text.strip_edges()
	if url.begins_with("https://"):
		url = "wss://" + url.substr(8)
	elif not url.contains("://"):
		url = "wss://" + url
	if socket.connect_to_url(url) != OK:
		socket = null
		menu_status.text = "That address is not valid."
	else:
		menu_status.text = "Connecting..."


func _send(data: Dictionary) -> void:
	if socket and socket.get_ready_state() == WebSocketPeer.STATE_OPEN:
		var text := JSON.stringify(data)
		bytes_out += text.length()
		socket.send_text(text)


func _command(code: int, value: int) -> void:
	_send({"t": "cmd", "c": code, "v": value})


func _process(delta: float) -> void:
	if not socket:
		return
	frames.append(delta * 1000.0)
	if frames.size() > 600:
		frames.pop_front()
	socket.poll()
	var state := socket.get_ready_state()
	if state == WebSocketPeer.STATE_OPEN:
		if not joined_sent:
			_send({"room": room_box.text.strip_edges(), "name": name_box.text})
			joined_sent = true
		while socket.get_available_packet_count() > 0:
			var packet := socket.get_packet()
			bytes_in += packet.size()
			var data = JSON.parse_string(packet.get_string_from_utf8())
			if data is Dictionary:
				_receive(data)
				if not socket:
					return
		if not snap.is_empty():
			_send_input(delta)
			_move_world(delta)
			_update_hud()
		_send_timers(delta)
	elif state == WebSocketPeer.STATE_CLOSED:
		var reason := socket.get_close_reason()
		socket = null
		_show_menu("Disconnected: " + (reason if reason != "" else "connection lost"))


func _receive(data: Dictionary) -> void:
	match data.get("t", ""):
		"map":
			server_os = str(data.get("os", ""))
			if not server_os.begins_with("QNX"):
				socket.close()
				socket = null
				_show_menu("This game only works with the QNX server.")
				return
			world.map = data
			menu.visible = false
			hud.visible = true
			world.visible = true
			get_viewport().gui_release_focus()
		"full":
			socket.close()
			socket = null
			_show_menu("The room is full.")
		"pong":
			var sample: float = (Time.get_ticks_usec() - float(data.n)) / 1000.0
			if rtt > 0:
				rtt_jitter += (absf(sample - rtt) - rtt_jitter) / 8.0
			rtt = sample
			pings.append(sample)
			if pings.size() > 120:
				pings.pop_front()
		"rpong":
			relay_rtt = (Time.get_ticks_usec() - float(data.n)) / 1000.0
		"chat":
			chat_log.push_color(Color("9aa7b2") if int(data.ghost) == 1 else World.COLORS[int(data.from) % 8])
			chat_log.add_text("%s%s: " % ["(ghost) " if int(data.ghost) == 1 else "", data.name])
			chat_log.pop()
			chat_log.add_text(str(data.m) + "\n")
		"srv":
			server_stats = data
		"s":
			_apply_snapshot(data)


func _apply_snapshot(data: Dictionary) -> void:
	var now := Time.get_ticks_usec() / 1000.0
	if last_tick >= 0:
		var gap := now - last_snap_ms
		snap_jitter += (absf(gap - 50.0) - snap_jitter) / 16.0
		snap_gap = gap
		lost += maxi(0, int(data.k) - last_tick - 1)
	last_snap_ms = now
	last_tick = int(data.k)
	snap_count += 1
	var phase_changed: bool = snap.is_empty() or snap.ph != data.ph
	snap = data
	var present := {}
	for entry in data.pl:
		var slot := int(entry[0])
		present[slot] = true
		var pos := Vector2(entry[2], entry[3])
		if int(entry[7]) == 0:
			history.erase(slot)
			continue
		if not history.has(slot) or phase_changed:
			history[slot] = []
		history[slot].append([now, pos])
		if history[slot].size() > 20:
			history[slot].pop_front()
	for slot in history.keys():
		if not present.has(slot):
			history.erase(slot)


func _interpolated(slot: int, at: float) -> Vector2:
	var points: Array = history[slot]
	for i in range(points.size() - 1, 0, -1):
		var a: Array = points[i - 1]
		var b: Array = points[i]
		if at >= a[0]:
			var t := clampf((at - a[0]) / maxf(b[0] - a[0], 1.0), 0.0, 1.0)
			return a[1].lerp(b[1], t)
	return points[0][1]


func _direction() -> Vector2i:
	var d := Vector2i.ZERO
	if _typing():
		return d
	if Input.is_physical_key_pressed(KEY_A) or Input.is_physical_key_pressed(KEY_LEFT):
		d.x -= 1
	if Input.is_physical_key_pressed(KEY_D) or Input.is_physical_key_pressed(KEY_RIGHT):
		d.x += 1
	if Input.is_physical_key_pressed(KEY_W) or Input.is_physical_key_pressed(KEY_UP):
		d.y -= 1
	if Input.is_physical_key_pressed(KEY_S) or Input.is_physical_key_pressed(KEY_DOWN):
		d.y += 1
	return d


func _action() -> int:
	if _typing():
		return 0
	if Input.is_physical_key_pressed(KEY_E):
		return 1
	if Input.is_physical_key_pressed(KEY_Q):
		return 2
	return 0


func _send_input(delta: float) -> void:
	var d := _direction()
	var current := [d.x, d.y, _action()]
	input_clock += delta
	if (current != last_input and input_clock >= 0.025) or input_clock >= 0.1:
		input_seq += 1
		_send({"t": "in", "s": input_seq, "x": current[0], "y": current[1], "a": current[2]})
		last_input = current
		input_clock = 0.0


func _can_stand(p: Vector2) -> bool:
	var tile: float = world.map.tile
	var r: float = world.map.radius
	for corner in [Vector2(-r, -r), Vector2(r, -r), Vector2(-r, r), Vector2(r, r)]:
		var c: Vector2 = p + corner
		var x := int(floor(c.x / tile))
		var y := int(floor(c.y / tile))
		if y < 0 or y >= world.map.grid.size() or x < 0 or x >= world.map.grid[0].length():
			return false
		if world.map.grid[y][x] == "#":
			return false
	return true


func _move_world(delta: float) -> void:
	var now := Time.get_ticks_usec() / 1000.0
	var mine := int(snap.me.slot)
	var divers := {}
	var my_alive := true
	for entry in snap.pl:
		var slot := int(entry[0])
		var server_pos := Vector2(entry[2], entry[3])
		var shown: bool = int(entry[7]) == 1
		var pos := _interpolated(slot, now - INTERP_MS) if shown and history.has(slot) else server_pos
		var old: Vector2 = world.divers[slot].pos if world.divers.has(slot) else pos
		if slot == mine:
			my_alive = int(entry[4]) == 1
			if not has_position or predicted.distance_to(server_pos) > 90.0 or snap.ph == PHASE_MEETING:
				predicted = server_pos
				has_position = true
			var d := _direction()
			if snap.ph != PHASE_MEETING and snap.ph != PHASE_END and _action() == 0:
				var speed: float = (world.map.diag if d.x != 0 and d.y != 0 else world.map.speed) * 20.0
				if int(snap.me.wade) == 1:
					speed = floorf(speed / 20.0 * 2.0 / 3.0) * 20.0
				var next_x := predicted + Vector2(d.x * speed * delta, 0)
				if _can_stand(next_x):
					predicted = next_x
				var next_y := predicted + Vector2(0, d.y * speed * delta)
				if _can_stand(next_y):
					predicted = next_y
			var pull := 2.0 if d != Vector2i.ZERO else 10.0
			predicted = predicted.lerp(server_pos, minf(1.0, pull * delta))
			pos = predicted
		var moved := pos - old
		if absf(moved.x) > 0.3:
			faces[slot] = signf(moved.x)
		divers[slot] = {"visible": shown, "pos": pos, "name": entry[1], "alive": int(entry[4]) == 1,
			"revealed": int(entry[6]) == 1, "face": faces.get(slot, 1.0),
			"moving": moved.length() > 0.3, "phase_ghost": snap.ph != PHASE_LOBBY}
	world.divers = divers
	world.me = mine
	world.phase = int(snap.ph)
	world.ghost = not my_alive
	world.stations = snap.st
	world.flood = snap.fl
	world.bodies = snap.bodies
	world.blips = snap.blips
	world.my_tasks = int(snap.me.tasks)
	world.done_tasks = int(snap.me.done)
	world.vision = float(snap.vis)
	if divers.has(mine):
		camera.position = camera.position.lerp(divers[mine].pos, minf(1.0, 10.0 * delta))


func _near(point: Vector2) -> bool:
	return predicted.distance_to(point) <= float(world.map.reach)


func _update_hud() -> void:
	var phase := int(snap.ph)
	var mine := int(snap.me.slot)
	var saboteur := int(snap.me.sab) == 1
	for i in 3:
		bars[i].value = snap.res[i]
	var alive: bool = world.divers.has(mine) and world.divers[mine].alive
	if phase == PHASE_LOBBY:
		title_label.text = "Lobby  %d/8 divers" % snap.pl.size()
	else:
		var role := "SABOTEUR" if saboteur else "CREW"
		if not alive:
			role = "SPECTATING"
		title_label.text = "%s  |  %s  |  Surface in %d:%02d" % [MODE_NAMES[int(snap.mode)], role,
			int(snap.time) / 60, int(snap.time) % 60]
	if phase == PHASE_MEETING or phase == PHASE_END:
		title_label.text = title_label.text.get_slice("  |  Surface", 0)
	title_label.modulate = Color("ff7a7a") if saboteur and phase != PHASE_LOBBY else Color.WHITE

	var damaged := []
	var hint := "WASD move   E repair / do task   T chat   F3 stats"
	var todo := []
	for i in world.map.tasks.size():
		var bit: int = 1 << i
		if int(snap.me.tasks) & bit == 0:
			continue
		var task_pos := Vector2(world.map.tasks[i][0], world.map.tasks[i][1])
		var finished: bool = int(snap.me.done) & bit != 0
		todo.append("%s %s" % ["[done]" if finished else "[  ]", world.map.tasks[i][2]])
		if phase == PHASE_PLAY and not finished and _near(task_pos):
			var work := int(snap.me.work)
			hint = "Hold E: %s  %d%%" % [world.map.tasks[i][2], work]
	tasks_label.text = ""
	if phase == PHASE_PLAY and int(snap.tk[1]) > 0:
		tasks_label.text = "Crew maintenance %d/%d\n%s" % [int(snap.tk[0]), int(snap.tk[1]), "\n".join(todo)]
	var sonar_pos := Vector2(world.map.sonar[0], world.map.sonar[1])
	if phase == PHASE_PLAY and alive and _near(sonar_pos):
		hint = "Press G to ping sonar" if int(snap.me.sonar) == 0 else "Sonar recharging %ds" % int(snap.me.sonar)
	kill_button.visible = phase == PHASE_PLAY and alive and saboteur
	kill_button.disabled = int(snap.me.kill) > 0
	kill_button.text = "Eliminate [F]" if int(snap.me.kill) == 0 else "Eliminate %ds" % int(snap.me.kill)
	report_button.visible = phase == PHASE_PLAY and alive and int(snap.mode) == 2
	sonar_button.visible = phase == PHASE_PLAY and alive
	sonar_button.disabled = int(snap.me.sonar) > 0 or not _near(sonar_pos)
	for body in snap.bodies:
		if phase == PHASE_PLAY and alive and _near(Vector2(body[1], body[2])):
			hint = "Press R to report the fallen diver"
	if int(snap.vis) < 300 and phase == PHASE_PLAY:
		damaged.append("Low power: lights and radio range reduced")
	for i in world.map.stations.size():
		var info: Array = world.map.stations[i]
		var pos := Vector2(info[0], info[1])
		var broken := int(snap.st[i][0]) == 1
		if broken:
			for room in world.map.rooms:
				var area := Rect2(Vector2(room[0], room[1]) * float(world.map.tile),
					Vector2(room[2], room[3]) * float(world.map.tile))
				if area.has_point(pos):
					damaged.append("! %s damage in %s" % [["Hull", "Oxygen", "Power"][int(info[2])], room[4]])
		if phase == PHASE_PLAY and alive and _near(pos):
			if broken:
				hint = "Hold E to repair"
			elif saboteur:
				var cd := int(snap.me.cd)
				hint = "Sabotage ready in %ds" % cd if cd > 0 else "Hold Q to sabotage  %d%%" % int(snap.me.sabp)
	if phase == PHASE_PLAY and alive and int(snap.mode) == 2 and int(snap.me.calls) > 0 \
			and _near(Vector2(world.map.button[0], world.map.button[1])):
		hint = "Press R to sound the alarm and call a meeting"
	if phase == PHASE_LOBBY:
		hint = "Press Enter to start" if int(snap.host) == mine else "Waiting for the captain to start"
	alerts_label.text = "\n".join(damaged) if phase == PHASE_PLAY else ""
	hint_label.text = hint
	start_button.visible = phase == PHASE_LOBBY and int(snap.host) == mine
	_update_center(phase, alive)
	_update_stats()


func _update_center(phase: int, alive: bool) -> void:
	if phase != PHASE_MEETING and phase != PHASE_END:
		center_panel.visible = false
		meeting_key = ""
		return
	center_panel.visible = true
	var key := "%d:%s:%d" % [phase, str(snap.pl.map(func(e): return [e[0], e[4], e[5]])), int(snap.me.vote)]
	if key != meeting_key:
		meeting_key = key
		for child in center_box.get_children():
			center_box.remove_child(child)
			child.queue_free()
		_label(center_box, "", 22).horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		if phase == PHASE_MEETING:
			var can_vote := alive and int(snap.me.vote) == -2
			for entry in snap.pl:
				if int(entry[4]) != 1:
					continue
				var slot := int(entry[0])
				var button := Button.new()
				button.text = "%s%s%s" % [entry[1], "  (voted)" if int(entry[5]) == 1 else "",
					"  < your vote" if int(snap.me.vote) == slot else ""]
				button.add_theme_color_override("font_color", World.COLORS[slot])
				button.disabled = not can_vote
				button.focus_mode = Control.FOCUS_NONE
				button.pressed.connect(func(): _command(3, slot))
				center_box.add_child(button)
			var skip := Button.new()
			skip.text = "Skip vote"
			skip.disabled = not can_vote
			skip.focus_mode = Control.FOCUS_NONE
			skip.pressed.connect(func(): _command(3, -1))
			center_box.add_child(skip)
	var title: Label = center_box.get_child(0)
	if phase == PHASE_MEETING:
		var reason := "EMERGENCY MEETING"
		for entry in snap.pl:
			if int(entry[0]) == int(snap.found):
				reason = "%s WAS FOUND DOWN" % str(entry[1]).to_upper()
		title.text = "%s  %ds\nDiscuss in chat (T), then vote" % [reason, int(snap.time)]
	else:
		var text := "THE CREW SURVIVED" if int(snap.win) == 1 else "THE SUBMARINE IS LOST"
		for entry in snap.pl:
			if int(entry[6]) == 1:
				text += "\nSaboteur: %s" % entry[1]
		title.text = text


func _send_timers(delta: float) -> void:
	ping_clock += delta
	report_clock += delta
	rate_clock += delta
	if snap.is_empty():
		return
	if ping_clock >= 0.5:
		ping_clock = 0.0
		_send({"t": "ping", "n": Time.get_ticks_usec()})
		_send({"t": "rping", "n": Time.get_ticks_usec()})
	if report_clock >= 1.0:
		report_clock = 0.0
		_send({"t": "report", "ping": int(rtt), "jit": int(rtt_jitter), "fps": Engine.get_frames_per_second()})
	if rate_clock >= 1.0:
		rate_clock -= 1.0
		snap_rate = snap_count
		snap_count = 0
		kb_in = bytes_in / 1024.0
		kb_out = bytes_out / 1024.0
		bytes_in = 0
		bytes_out = 0


func _percentile(values: Array[float], fraction: float) -> float:
	if values.is_empty():
		return 0.0
	var sorted := values.duplicate()
	sorted.sort()
	return sorted[int((sorted.size() - 1) * fraction)]


func _update_stats() -> void:
	stats_clock += get_process_delta_time()
	if stats_clock < 0.25:
		return
	stats_clock = 0.0
	var total := 0.0
	for value in pings:
		total += value
	var average := total / maxf(pings.size(), 1)
	var slow := _percentile(frames, 0.99)
	var text := "GAME\nFPS %d   1%% low %d\nFrame %.1f ms   draw calls %d\nPing %.1f ms   jitter %.1f ms\nmin %.1f  avg %.1f  p95 %.1f\nto relay %.1f ms   relay-QNX %.1f ms\nUpdates %d/s   gap %.0f ms\nUpdate jitter %.1f ms   lost %d\nInputs unconfirmed %d\nIn %.1f KB/s   out %.1f KB/s" % [
		Engine.get_frames_per_second(), int(1000.0 / maxf(slow, 0.1)), _percentile(frames, 0.5),
		int(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)), rtt, rtt_jitter,
		_percentile(pings, 0.0), average, _percentile(pings, 0.95), relay_rtt,
		maxf(rtt - relay_rtt, 0.0), snap_rate, snap_gap, snap_jitter, lost,
		maxi(0, input_seq - int(snap.get("ack", 0))), kb_in, kb_out]
	if not server_stats.is_empty():
		var s := server_stats
		text += "\n\nSERVER: %s\nTick %d Hz   #%d   players %d\nTick jitter %.3f ms\np99 %.3f  max %.3f ms\nTick work %.3f ms (max %.3f)\nInput wait %.1f ms\nLate %d   overruns %d   CPU %.1f%%\nIn %d msg/s %.1f KB/s\nOut %d msg/s %.1f KB/s" % [
			server_os, int(s.hz), int(snap.k), int(s.players), s.jit, s.p99, s.jitmax, s.exec,
			s.execmax, s.wait, int(s.late), int(s.over), s.cpu, int(s.rx), s.kbin, int(s.tx), s.kbout]
	stats_label.text = text
	graph.ping.assign(pings)
	graph.frame.assign(frames.slice(maxi(0, frames.size() - 120)))
	graph.queue_redraw()


func _unhandled_key_input(event: InputEvent) -> void:
	if not event.pressed or event.echo or snap.is_empty() or _typing():
		return
	match event.keycode:
		KEY_T:
			chat_box.grab_focus()
			get_viewport().set_input_as_handled()
		KEY_ENTER:
			_command(1, -1)
		KEY_R:
			_command(2, -1)
		KEY_F:
			_command(4, -1)
		KEY_G:
			_command(5, -1)
		KEY_F3:
			stats_panel.visible = not stats_panel.visible

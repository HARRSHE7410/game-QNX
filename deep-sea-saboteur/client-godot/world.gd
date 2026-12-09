extends Node2D

const COLORS := [Color("e5484d"), Color("3e8ef7"), Color("30a46c"), Color("f5d90a"),
	Color("f76b15"), Color("8e4ec6"), Color("12a594"), Color("e93d82")]
const RES_COLORS := [Color("f2a65a"), Color("6fd3ff"), Color("ffe066")]
const RES_TAGS := ["HULL", "O2", "POWER"]

var map := {}
var stations := []
var divers := {}
var me := -1
var phase := 0
var ghost := false
var flood := []
var bodies := []
var blips := []
var my_tasks := 0
var done_tasks := 0
var vision := 340.0
var clock := 0.0


func _process(delta: float) -> void:
	clock += delta
	queue_redraw()


func _text(pos: Vector2, text: String, size: int, color: Color) -> void:
	var font := ThemeDB.fallback_font
	var width := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x
	draw_string(font, pos - Vector2(width / 2.0, 0), text, HORIZONTAL_ALIGNMENT_LEFT, -1, size, color)


func _draw() -> void:
	if map.is_empty():
		return
	var tile: float = map.tile
	var grid: Array = map.grid
	for y in grid.size():
		var row: String = grid[y]
		for x in row.length():
			var rect := Rect2(x * tile, y * tile, tile, tile)
			if row[x] == ".":
				draw_rect(rect, Color("1d3447") if (x + y) % 2 == 0 else Color("1f384c"))
				for side in [[0, -1, rect.position, Vector2(rect.end.x, rect.position.y)],
						[0, 1, Vector2(rect.position.x, rect.end.y), rect.end],
						[-1, 0, rect.position, Vector2(rect.position.x, rect.end.y)],
						[1, 0, Vector2(rect.end.x, rect.position.y), rect.end]]:
					var nx: int = x + side[0]
					var ny: int = y + side[1]
					if ny < 0 or ny >= grid.size() or nx < 0 or nx >= row.length() or grid[ny][nx] == "#":
						draw_line(side[2], side[3], Color("6d93ad"), 5.0)
	for room in map.rooms:
		_decorate(room[4], Rect2(room[0] * tile, room[1] * tile, room[2] * tile, room[3] * tile))
	_draw_sonar_console()
	_draw_tasks()
	for room in map.rooms:
		_text(Vector2((room[0] + room[2] / 2.0) * tile, (room[1] + room[3] / 2.0) * tile - 6),
			room[4], 18, Color(0.75, 0.87, 0.95, 0.45))

	var button := Vector2(map.button[0], map.button[1])
	draw_circle(button, 18, Color("8b1e24"))
	draw_circle(button, 11, Color("ff5a5f"))
	_text(button + Vector2(0, 34), "ALARM", 12, Color.WHITE)

	for i in map.stations.size():
		var info: Array = map.stations[i]
		var pos := Vector2(info[0], info[1])
		var kind := int(info[2])
		var broken: bool = i < stations.size() and int(stations[i][0]) == 1
		draw_rect(Rect2(pos - Vector2(15, 15), Vector2(30, 30)), Color("0d1b26"))
		draw_rect(Rect2(pos - Vector2(15, 15), Vector2(30, 30)), RES_COLORS[kind], false, 2.0)
		_text(pos + Vector2(0, 28), RES_TAGS[kind], 11, RES_COLORS[kind])
		if broken:
			var pulse := 0.5 + 0.5 * sin(clock * 7.0)
			draw_arc(pos, 24 + pulse * 6, 0, TAU, 32, Color(1, 0.25, 0.2, 0.9 - pulse * 0.4), 4.0)
			_text(pos + Vector2(0, 8), "!", 26, Color("ff5a4a"))
			var progress := float(stations[i][1]) / 100.0
			if progress > 0:
				draw_arc(pos, 20, -PI / 2, -PI / 2 + TAU * progress, 32, Color("5dff8a"), 5.0)
		else:
			draw_circle(pos, 6, Color("2fbf71"))

	for body in bodies:
		_draw_body(Vector2(body[1], body[2]), COLORS[int(body[0])])
	for slot in divers:
		var d: Dictionary = divers[slot]
		if not d.visible or (not d.alive and not ghost and phase != 0):
			continue
		_draw_diver(d.pos, COLORS[slot], d, slot == me)
	_draw_water(tile)
	if divers.has(me):
		_draw_darkness(divers[me].pos)
		_draw_guides(divers[me].pos)
	for blip in blips:
		var at := Vector2(blip[0], blip[1])
		var grow := fmod(clock * 1.5, 1.0)
		draw_circle(at, 5, Color("7dffea"))
		draw_arc(at, 8 + grow * 22, 0, TAU, 32, Color(0.49, 1.0, 0.92, 1.0 - grow), 2.0)


func _draw_diver(pos: Vector2, color: Color, d: Dictionary, mine: bool) -> void:
	if not d.alive and d.phase_ghost:
		color.a = 0.35
	var bob: float = sin(clock * 12.0) * 2.0 if d.moving else 0.0
	var p := pos + Vector2(0, bob)
	var face: float = d.face
	draw_circle(pos + Vector2(0, 16), 10, Color(0, 0, 0, 0.25))
	draw_rect(Rect2(p + Vector2(-face * 15 - 4, -4), Vector2(8, 18)), Color(0.55, 0.62, 0.68, color.a))
	draw_rect(Rect2(p + Vector2(-9, 4), Vector2(18, 13)), color.darkened(0.25))
	draw_circle(p + Vector2(0, -4), 13, color)
	draw_circle(p + Vector2(face * 4, -5), 7, Color(0.85, 0.72, 0.35, color.a))
	draw_circle(p + Vector2(face * 4, -5), 5, Color(0.65, 0.92, 1.0, color.a))
	draw_circle(p + Vector2(face * 4 - 2, -7), 1.6, Color(1, 1, 1, color.a))
	if mine:
		draw_arc(pos + Vector2(0, 2), 21, 0, TAU, 32, Color(1, 1, 1, 0.5), 1.5)
	_text(p + Vector2(0, -23), d.name, 13, Color("ff6b6b") if d.revealed else Color.WHITE)


func _decorate(room: String, area: Rect2) -> void:
	var a := area.position
	var c := area.get_center()
	var e := area.end
	draw_line(a + Vector2(6, 8), Vector2(e.x - 6, a.y + 8), Color("3f5f74"), 5.0)
	for i in range(1, int(area.size.x / 80.0)):
		draw_rect(Rect2(a.x + i * 80, a.y + 4, 8, 9), Color("55798f"))
	match room:
		"Torpedo Bay":
			for i in 3:
				var y := e.y - 28 - i * 26
				draw_rect(Rect2(e.x - 118, y, 78, 16), Color("66727c"))
				draw_circle(Vector2(e.x - 40, y + 8), 8, Color("b5443c"))
				draw_rect(Rect2(e.x - 128, y + 2, 10, 12), Color("38444d"))
		"Sonar":
			var s := Vector2(e.x - 60, c.y + 46)
			draw_circle(s, 40, Color("06241f"))
			for r in [14, 27, 40]:
				draw_arc(s, r, 0, TAU, 40, Color("1f8f74"), 1.5)
			draw_line(s, s + Vector2.from_angle(clock * 2.0) * 40, Color("5dffcb"), 2.0)
		"Oxygen Bay":
			for i in 4:
				var x := a.x + 150 + i * 34
				draw_rect(Rect2(x, e.y - 74, 24, 58), Color("3f93ad"))
				draw_circle(Vector2(x + 12, e.y - 74), 12, Color("62bdd6"))
				var rise := fmod(clock * 22.0 + i * 13.0, 46.0)
				draw_circle(Vector2(x + 12, e.y - 24 - rise), 3, Color(0.85, 1, 1, 0.8))
		"Control Room":
			for i in 5:
				var x := a.x + 36 + i * 70
				draw_rect(Rect2(x, e.y - 26, 52, 18), Color("34495a"))
				var on := int(clock * 2.0 + i) % 3 == 0
				draw_rect(Rect2(x + 6, e.y - 22, 16, 9), Color("7ee8ff") if on else Color("2a7f99"))
				draw_circle(Vector2(x + 38, e.y - 17), 3, Color("ffd166"))
			var wheel := Vector2(a.x + 56, a.y + 50)
			draw_arc(wheel, 24, 0, TAU, 32, Color("b08d57"), 5.0)
			for i in 6:
				var tip := Vector2.from_angle(i * TAU / 6.0 + sin(clock) * 0.3) * 30
				draw_line(wheel, wheel + tip, Color("b08d57"), 3.0)
		"Engine Room":
			for i in 3:
				var x := a.x + 140 + i * 56
				var drop := (sin(clock * 5.0 + i * 2.0) + 1.0) * 9.0
				draw_rect(Rect2(x, a.y + 24, 34, 62), Color("4a5157"))
				draw_rect(Rect2(x + 12, a.y + 30 + drop, 10, 34), Color("aab4bc"))
				draw_rect(Rect2(x + 4, a.y + 62 + drop, 26, 10), Color("d9944a"))
		"Crew Quarters":
			for i in 3:
				var x := a.x + 44 + i * 66
				draw_rect(Rect2(x, e.y - 50, 46, 34), Color("5a4636"))
				draw_rect(Rect2(x + 3, e.y - 47, 40, 28), Color("7c8fb5"))
				draw_rect(Rect2(x + 6, e.y - 44, 11, 22), Color("e8ecf4"))
		"Reactor":
			var core := Vector2(a.x + 150, c.y)
			var glow := 0.5 + 0.5 * sin(clock * 3.0)
			draw_circle(core, 44, Color(0.2, 1.0, 0.55, 0.10 + glow * 0.10))
			draw_circle(core, 26, Color("1d5c43"))
			draw_circle(core, 14 + glow * 4, Color("7dffb0"))
			for i in 3:
				var start := clock + i * TAU / 3.0
				draw_arc(core, 35, start, start + 1.2, 16, Color("9fb3bf"), 5.0)
	var port := Vector2(c.x, a.y + 28)
	draw_circle(port, 17, Color("8a6f45"))
	draw_circle(port, 12, Color("0a3c5c"))
	var swim := fmod(clock * 7.0 + a.x, 30.0) - 15.0
	if absf(swim) < 8:
		draw_circle(port + Vector2(swim, 2), 3, Color("ffb25a"))


func _draw_sonar_console() -> void:
	var at := Vector2(map.sonar[0], map.sonar[1])
	draw_rect(Rect2(at - Vector2(17, 13), Vector2(34, 26)), Color("123a36"))
	draw_arc(at, 9, 0, TAU, 24, Color("7dffea"), 2.0)
	draw_circle(at, 3, Color("7dffea"))
	_text(at + Vector2(0, 28), "PING [G]", 11, Color("7dffea"))


func _draw_tasks() -> void:
	for i in map.tasks.size():
		var mine: bool = my_tasks & (1 << i) != 0 and done_tasks & (1 << i) == 0
		var at := Vector2(map.tasks[i][0], map.tasks[i][1])
		draw_rect(Rect2(at - Vector2(11, 9), Vector2(22, 18)), Color("26333d"))
		draw_rect(Rect2(at - Vector2(7, 5), Vector2(14, 7)), Color("ffd166") if mine else Color("4b6475"))
		if mine:
			draw_arc(at, 17 + sin(clock * 4.0) * 2.0, 0, TAU, 24, Color("ffd166"), 2.0)
			_text(at + Vector2(0, 30), map.tasks[i][2], 11, Color("ffd166"))


func _draw_body(at: Vector2, color: Color) -> void:
	draw_circle(at + Vector2(0, 8), 17, Color(0, 0, 0, 0.3))
	draw_rect(Rect2(at + Vector2(-2, -2), Vector2(24, 15)), color.darkened(0.45))
	draw_circle(at + Vector2(-6, 6), 12, color.darkened(0.2))
	draw_circle(at + Vector2(-8, 5), 6, Color("36454f"))
	draw_polyline(PackedVector2Array([at + Vector2(-13, 1), at + Vector2(-8, 6), at + Vector2(-10, 8), at + Vector2(-4, 11)]), Color.WHITE, 1.5)


func _draw_water(tile: float) -> void:
	for i in mini(flood.size(), map.rooms.size()):
		var level := float(flood[i]) / 100.0
		if level <= 0.02:
			continue
		var room: Array = map.rooms[i]
		var area := Rect2(room[0] * tile, room[1] * tile, room[2] * tile, room[3] * tile)
		draw_rect(area, Color(0.1, 0.55, 0.85, 0.08 + 0.34 * level))
		var y := area.position.y + 20.0
		while y < area.end.y:
			var points := PackedVector2Array()
			var x := area.position.x
			while x <= area.end.x:
				points.append(Vector2(x, y + sin(x / 24.0 + clock * 3.0 + y) * 3.0))
				x += 12.0
			draw_polyline(points, Color(0.7, 0.93, 1.0, 0.45 * level), 1.5)
			y += 34.0
		if level >= 0.5:
			_text(area.get_center() + Vector2(0, 20), "FLOODED", 16, Color("bfeaff"))


# the server never sends divers outside this radius, so this only shows what is true
func _draw_darkness(at: Vector2) -> void:
	if phase != 1 or ghost:
		return
	draw_arc(at, vision + 900.0, 0, TAU, 128, Color(0.0, 0.015, 0.04, 0.82), 1800.0, true)
	draw_arc(at, vision - 8.0, 0, TAU, 128, Color(0.0, 0.015, 0.04, 0.35), 18.0, true)


func _draw_guides(at: Vector2) -> void:
	if phase != 1:
		return
	for i in mini(stations.size(), map.stations.size()):
		if int(stations[i][0]) != 1:
			continue
		var target := Vector2(map.stations[i][0], map.stations[i][1])
		if at.distance_to(target) < 150:
			continue
		var aim := (target - at).normalized()
		var tip := at + aim * 96
		draw_colored_polygon(PackedVector2Array([tip + aim * 12, tip + aim.orthogonal() * 7,
			tip - aim.orthogonal() * 7]), RES_COLORS[int(map.stations[i][2])])

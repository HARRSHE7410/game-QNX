extends Node2D

var world
var whole_map := false
var mini := false
var camera_at := Vector2(430, 800)

func zoom_and_offset() -> Array:
	var area: Vector2 = get_viewport_rect().size
	var map_size: Vector2 = Vector2(world.grid[0].length(), world.grid.size()) * world.tile
	if mini or whole_map:
		var fit: float = minf(area.x / map_size.x, area.y / map_size.y)
		return [fit, (area - map_size * fit) / 2.0]
	var zoom: float = clampf(area.x / 1150.0, 0.55, 1.2)
	return [zoom, area / 2.0 - camera_at * zoom]

func mouse_world() -> Vector2:
	return get_local_mouse_position()

func _process(delta: float) -> void:
	if world == null or world.grid.is_empty():
		return
	var me = world.players.get(world.local_slots[0] if not world.local_slots.is_empty() else -1)
	if me != null:
		camera_at = camera_at.lerp(me.pos, minf(1.0, delta * 8.0))
	var placing := zoom_and_offset()
	scale = Vector2.ONE * placing[0]
	position = placing[1]
	queue_redraw()

func _draw() -> void:
	if world == null or world.grid.is_empty():
		return
	var t: float = world.tile
	var now := Time.get_ticks_msec() / 1000.0
	var font := ThemeDB.fallback_font
	var map_size: Vector2 = Vector2(world.grid[0].length(), world.grid.size()) * t
	draw_rect(Rect2(Vector2.ZERO, map_size), Color("030811"))
	for y in world.grid.size():
		var row: String = world.grid[y]
		var start := -1
		for x in row.length() + 1:
			var open: bool = x < row.length() and row[x] == "."
			if open and start < 0:
				start = x
			elif not open and start >= 0:
				draw_rect(Rect2(start * t, y * t, (x - start) * t, t), Color("102538"))
				start = -1
	for i in world.sectors.size():
		var s = world.sectors[i]
		var rect := Rect2(s[0] * t, s[1] * t, s[2] * t, s[3] * t)
		draw_rect(rect, world.SECTOR_COLORS[i] * Color(1, 1, 1, 0.07))
		draw_rect(rect, world.SECTOR_COLORS[i] * Color(1, 1, 1, 0.55), false, 3.0)
		var water: float = world.water[i] / 100.0
		if water > 0.02:
			draw_rect(rect, Color(0.1, 0.55, 1.0, 0.12 + water * 0.4))
		draw_string(font, rect.position + Vector2(0, -8), s[4], HORIZONTAL_ALIGNMENT_CENTER, rect.size.x,
			44 if mini else 20, Color(0.8, 0.92, 1.0, 0.8))
		if world.breach[i] > 0:
			var valve := rect.position + Vector2(t * 1.5, t * 1.5)
			draw_circle(valve, 22.0 + 8.0 * sin(now * 8.0), Color(0.3, 0.75, 1.0, 0.8))
			draw_string(font, valve + Vector2(-60, 52), "BREACH", HORIZONTAL_ALIGNMENT_CENTER, 120, 40 if mini else 18, Color("7fd4ff"))
	for y in world.grid.size():
		if mini:
			break
		for x in world.grid[y].length():
			if world.grid[y][x] == "#" and _near_floor(x, y):
				draw_rect(Rect2(x * t + 1, y * t + 1, t - 2, t - 2), Color("1d4160"))
	for i in world.door_defs.size():
		var d = world.door_defs[i]
		var size := Vector2(t * 0.35, t * 2) if d[2] == 1 else Vector2(t * 2, t * 0.35)
		var centre := Vector2(d[0] + (0.5 if d[2] == 1 else 1.0), d[1] + (1.0 if d[2] == 1 else 0.5)) * t
		var hp: int = world.door_state[i]
		draw_rect(Rect2(centre - size / 2, size), Color(1.0, 0.45 + hp / 250.0, 0.2) if hp > 0 else Color(0.3, 0.9, 0.6, 0.25))
	for c in world.consoles:
		draw_rect(Rect2(Vector2(c[0], c[1]) - Vector2(18, 12), Vector2(36, 24)), Color("2fd1b2"))
	for item in world.items:
		var at := Vector2(item[0], item[1])
		if item[2] == 1:
			draw_rect(Rect2(at - Vector2(9, 3), Vector2(18, 6)), Color("ff5c6c"))
			draw_rect(Rect2(at - Vector2(3, 9), Vector2(6, 18)), Color("ff5c6c"))
		else:
			draw_rect(Rect2(at - Vector2(7, 7), Vector2(14, 14)), Color("ffc04d"))
	for goal in world.goals:
		var at := Vector2(goal[0], goal[1])
		draw_arc(at, (60.0 if mini else 28.0) + 8.0 * sin(now * 5.0), 0, TAU, 32, Color("ffe45c"), 14.0 if mini else 4.0)
		draw_circle(at, 18.0 if mini else 8.0, Color("ffe45c"))
	for shot in world.shots:
		draw_line(shot.a, shot.b, Color(1.0, 0.8, 0.3, 0.4), 12.0 if shot.gun == 1 else 6.0)
		draw_line(shot.a, shot.b, Color(1, 0.97, 0.85), 2.0)
	for z in world.zombies.values():
		var colour: Color = world.ZOMBIE_COLORS[z.type]
		var radius: float = [12.0, 9.0, 18.0, 12.0, 30.0][z.type]
		if mini:
			radius *= 1.8
		draw_circle(z.pos, radius, colour)
		draw_line(z.pos, z.pos + Vector2.from_angle(z.face) * (radius + 6), colour.lightened(0.4), 4.0)
		if z.state == 1:
			draw_arc(z.pos, radius + 4, 0, TAU, 20, Color("ff3b3b"), 2.0)
		elif z.state == 2:
			draw_string(font, z.pos + Vector2(-6, -radius - 6), "?", HORIZONTAL_ALIGNMENT_LEFT, -1, 22, Color("ffd24a"))
		if z.type >= 2 and z.hp < 100:
			draw_rect(Rect2(z.pos + Vector2(-radius, -radius - 12), Vector2(radius * 2 * z.hp / 100.0, 5)), Color("ff5c5c"))
	for slot in world.players:
		var p = world.players[slot]
		var colour: Color = world.PLAYER_COLORS[slot]
		var radius := 28.0 if mini else 13.0
		if p.down:
			draw_circle(p.pos, radius, colour.darkened(0.6))
			draw_arc(p.pos, radius + 6, 0, TAU * maxf(0.05, p.revive / 100.0), 24, Color.WHITE, 4.0)
		else:
			if p.torch and not mini:
				var cone := PackedVector2Array([p.pos])
				for i in 9:
					cone.append(p.pos + Vector2.from_angle(p.angle - 0.45 + i * 0.1125) * 230.0)
				draw_colored_polygon(cone, Color(0.85, 0.95, 1.0, 0.08))
			draw_line(p.pos, p.pos + Vector2.from_angle(p.angle) * radius * 1.7, Color("e6f4ff"), radius * 0.4)
			draw_circle(p.pos, radius, colour)
		if not mini:
			draw_rect(Rect2(p.pos + Vector2(-18, -26), Vector2(36 * p.hp / 100.0, 5)), Color("5dff9b"))
			draw_string(font, p.pos + Vector2(-60, -31), p.label, HORIZONTAL_ALIGNMENT_CENTER, 120, 13, colour.lightened(0.4))

func _near_floor(x: int, y: int) -> bool:
	for dy in [-1, 0, 1]:
		for dx in [-1, 0, 1]:
			var nx: int = x + dx
			var ny: int = y + dy
			if ny >= 0 and ny < world.grid.size() and nx >= 0 and nx < world.grid[ny].length() and world.grid[ny][nx] == ".":
				return true
	return false

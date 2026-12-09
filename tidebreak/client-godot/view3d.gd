extends Node3D

const Models := preload("res://models.gd")
const HEIGHT := 1.5
const WALL_SHADER := """
shader_type spatial;
uniform vec3 base : source_color;
uniform vec3 stripe : source_color;
varying vec3 at;
void vertex() { at = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz; }
void fragment() {
	float along = at.x + at.z;
	float seam = max(step(0.95, fract(along)), step(0.96, fract(at.y * 1.6)));
	float rivet = step(0.86, fract(along * 4.0)) * step(0.86, fract(at.y * 6.4));
	ALBEDO = base * (1.0 - seam * 0.55) + vec3(rivet * 0.1);
	float band = step(abs(at.y - 1.18), 0.035);
	EMISSION = stripe * band * 0.9;
	ROUGHNESS = 0.8;
}
"""
const FLOOR_SHADER := """
shader_type spatial;
uniform vec3 base : source_color;
varying vec3 at;
void vertex() { at = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz; }
void fragment() {
	vec2 cell = fract(at.xz);
	float line = max(step(0.95, cell.x), step(0.95, cell.y));
	float grate = step(0.5, fract((at.x - at.z) * 5.0)) * step(0.75, fract(floor(at.x) * 0.37 + floor(at.z) * 0.61));
	ALBEDO = base * (1.0 - line * 0.6 - grate * 0.25);
	ROUGHNESS = 0.55;
}
"""
const WATER_SHADER := """
shader_type spatial;
render_mode blend_mix, cull_disabled;
varying vec3 at;
void vertex() { at = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz; }
void fragment() {
	float wave = sin(at.x * 3.1 + TIME * 2.0) * sin(at.z * 2.7 - TIME * 1.6);
	ALBEDO = vec3(0.04, 0.28, 0.42) + vec3(0.12, 0.3, 0.35) * max(wave, 0.0);
	EMISSION = vec3(0.0, 0.08, 0.12) * (1.0 + wave);
	ALPHA = 0.55;
	ROUGHNESS = 0.15;
}
"""
const OCEAN_SHADER := """
shader_type spatial;
render_mode unshaded;
varying vec3 at;
void vertex() { at = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz; }
void fragment() {
	float along = at.x + at.z;
	vec3 sea = mix(vec3(0.0, 0.03, 0.09), vec3(0.02, 0.17, 0.3), clamp(at.y, 0.0, 1.2));
	float swim = along * 0.8 - TIME * 0.35;
	vec2 fish = vec2(fract(swim) - 0.5, at.y - 0.65 - 0.2 * sin(floor(swim) * 7.0));
	sea += vec3(0.3, 0.9, 0.8) * smoothstep(0.1, 0.0, length(fish * vec2(1.0, 2.6)));
	vec2 speck = fract(vec2(along * 3.0, at.y * 5.0 - TIME * 0.4)) - 0.5;
	sea += vec3(0.25, 0.5, 0.7) * smoothstep(0.07, 0.0, length(speck));
	ALBEDO = sea;
}
"""

var world
var built := false
var detail := Node3D.new()
var environment := Environment.new()
var actors := {}
var monsters := {}
var waters: Array = []
var door_nodes: Array = []
var breach_nodes: Array = []
var shot_nodes: Array = []
var item_nodes := {}
var goal_nodes: Array = []
var spinners: Array = []
var torches := {}
var high_quality := true

func _ready() -> void:
	environment.background_mode = Environment.BG_COLOR
	environment.background_color = Color("01050a")
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.ambient_light_color = Color("5c7fa8")
	environment.ambient_light_energy = 0.6
	environment.fog_enabled = true
	environment.fog_light_color = Color("04121f")
	environment.fog_density = 0.035
	var holder := WorldEnvironment.new()
	holder.environment = environment
	add_child(holder)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-58, 32, 0)
	sun.light_energy = 0.35
	sun.light_color = Color("9cc4ff")
	add_child(sun)
	add_child(detail)

func set_quality(high: bool) -> void:
	high_quality = high
	detail.visible = high
	environment.fog_enabled = high
	environment.ambient_light_energy = 0.6 if high else 1.2

func flat(point: Vector2) -> Vector3:
	return Vector3(point.x / world.tile, 0.0, point.y / world.tile)

func _shader(code: String, params := {}) -> ShaderMaterial:
	var shader := Shader.new()
	shader.code = code
	var material := ShaderMaterial.new()
	material.shader = shader
	for key in params:
		material.set_shader_parameter(key, params[key])
	return material

func _open(x: int, y: int) -> bool:
	return y >= 0 and y < world.grid.size() and x >= 0 and x < world.grid[y].length() and world.grid[y][x] == "."

func _sector_of(x: int, y: int) -> int:
	var best := 0
	var distance := 1e9
	for i in world.sectors.size():
		var s = world.sectors[i]
		var d := Vector2(x, y).distance_to(Vector2(s[0] + s[2] / 2.0, s[1] + s[3] / 2.0))
		if d < distance:
			distance = d
			best = i
	return best

func _label(parent: Node3D, text: String, at: Vector3, color: Color, size := 0.009) -> Label3D:
	var label := Label3D.new()
	label.text = text
	label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	label.pixel_size = size
	label.outline_size = 10
	label.modulate = color
	label.position = at
	parent.add_child(label)
	return label

func _light(parent: Node3D, at: Vector3, color: Color, reach: float, energy: float) -> OmniLight3D:
	var light := OmniLight3D.new()
	light.position = at
	light.light_color = color
	light.omni_range = reach
	light.light_energy = energy
	parent.add_child(light)
	return light

func _build() -> void:
	built = true
	var groups := {}
	var windows: Array[Vector3] = []
	var height: int = world.grid.size()
	var width: int = world.grid[0].length()
	for y in height:
		for x in width:
			if _open(x, y):
				continue
			var edge := false
			for step in [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1), Vector2i(1, 1), Vector2i(-1, -1), Vector2i(1, -1), Vector2i(-1, 1)]:
				edge = edge or _open(x + step.x, y + step.y)
			if not edge:
				continue
			var s := _sector_of(x, y)
			if not groups.has(s):
				groups[s] = []
			groups[s].append(Vector3(x + 0.5, HEIGHT / 2.0, y + 0.5))
			var outer := x <= 1 or y <= 1 or x >= width - 2 or y >= height - 2
			if outer and (x + y) % 3 != 0:
				if _open(x, y + 1): windows.append(Vector3(x + 0.5, 0.72, y + 1.005))
				elif _open(x, y - 1): windows.append(Vector3(x + 0.5, 0.72, y - 0.005))
				elif _open(x + 1, y): windows.append(Vector3(x + 1.005, 0.72, y + 0.5))
				elif _open(x - 1, y): windows.append(Vector3(x - 0.005, 0.72, y + 0.5))
	for s in groups:
		var multi := MultiMesh.new()
		multi.transform_format = MultiMesh.TRANSFORM_3D
		multi.mesh = Models.box(1.0, HEIGHT, 1.0)
		multi.instance_count = groups[s].size()
		for i in groups[s].size():
			multi.set_instance_transform(i, Transform3D(Basis.IDENTITY, groups[s][i]))
		var node := MultiMeshInstance3D.new()
		node.multimesh = multi
		node.material_override = _shader(WALL_SHADER, {"base": Color("27455f").lerp(world.SECTOR_COLORS[s], 0.18), "stripe": world.SECTOR_COLORS[s]})
		add_child(node)
	var hull := PlaneMesh.new()
	hull.size = Vector2(width, height)
	Models.part(self, hull, _shader(FLOOR_SHADER, {"base": Color("182a3a")}), Vector3(width / 2.0, -0.01, height / 2.0))
	var ocean := _shader(OCEAN_SHADER)
	for at in windows:
		var across: bool = absf(at.x - floor(at.x) - 0.5) < 0.01
		Models.part(detail, Models.box(0.78 if across else 0.02, 0.7, 0.02 if across else 0.78), ocean, at)
	for i in world.sectors.size():
		var s = world.sectors[i]
		var colour: Color = world.SECTOR_COLORS[i]
		var middle := Vector3(s[0] + s[2] / 2.0, 0.0, s[1] + s[3] / 2.0)
		var plate := PlaneMesh.new()
		plate.size = Vector2(s[2], s[3])
		Models.part(self, plate, _shader(FLOOR_SHADER, {"base": Color("223649").lerp(colour, 0.2)}), middle)
		for dx in [-s[2] / 4.0, s[2] / 4.0]:
			_light(self, middle + Vector3(dx, 2.3, 0), colour.lerp(Color.WHITE, 0.35), 8.5, 0.9)
		_label(self, s[4], Vector3(middle.x, 2.0, s[1] + 0.2), colour.lightened(0.4), 0.007)
		var sea := PlaneMesh.new()
		sea.size = Vector2(s[2], s[3])
		var water := Models.part(self, sea, _shader(WATER_SHADER), middle)
		water.visible = false
		waters.append(water)
		var valve := Vector3(s[0] + 1.5, 0, s[1] + 1.5)
		Models.part(detail, Models.tube(0.28, 0.28, 0.12), Models.material(Color("c6502f")), valve + Vector3(0, 0.5, 0), Vector3(PI / 2, 0, 0))
		var spray := Node3D.new()
		spray.position = valve
		Models.part(spray, Models.tube(0.06, 0.45, 1.6), Models.material(Color(0.45, 0.8, 1.0, 0.45), 0.8), Vector3(0, 0.8, 0))
		_label(spray, "BREACH", Vector3(0, 1.9, 0), Color("8fdcff"))
		spray.visible = false
		add_child(spray)
		breach_nodes.append(spray)
		_decorate(i, s, colour)
	for d in world.door_defs:
		var door := Node3D.new()
		door.position = Vector3(d[0] + (0.5 if d[2] == 1 else 1.0), 0, d[1] + (1.0 if d[2] == 1 else 0.5))
		var panel := Models.part(door, Models.box(0.3 if d[2] == 1 else 2.0, 1.3, 2.0 if d[2] == 1 else 0.3), Models.material(Color("c98a2b"), 0.25), Vector3(0, 0.65, 0))
		panel.name = "Panel"
		Models.part(door, Models.box(0.34 if d[2] == 1 else 2.02, 0.1, 2.02 if d[2] == 1 else 0.34), Models.material(Color("49e6a0"), 1.4), Vector3(0, 1.42, 0))
		add_child(door)
		door_nodes.append(door)
	var titles := ["COMMAND CONSOLE", "PUMP CONTROL", "REACTOR CONTROL"]
	for i in world.consoles.size():
		var at := flat(Vector2(world.consoles[i][0], world.consoles[i][1]))
		Models.part(self, Models.box(0.9, 0.45, 0.45), Models.material(Color("33505e")), at + Vector3(0, 0.23, -0.25))
		Models.part(self, Models.box(0.74, 0.4, 0.05), Models.material(Color("2fe6c2"), 1.3), at + Vector3(0, 0.68, -0.4), Vector3(-0.25, 0, 0))
		_label(self, titles[i], at + Vector3(0, 1.3, -0.3), Color("a6fff0"), 0.006)
	for i in 4:
		var tracer := Models.part(self, Models.box(1, 1, 1), Models.material(Color("ffdc6b"), 3.0), Vector3.ZERO)
		tracer.visible = false
		shot_nodes.append(tracer)
	for i in 3:
		var beacon := Node3D.new()
		Models.part(beacon, Models.tube(0.28, 0.28, 3.0), Models.material(Color(1.0, 0.86, 0.2, 0.18), 1.0), Vector3(0, 1.5, 0))
		var cell := Models.part(beacon, Models.tube(0.14, 0.14, 0.45), Models.material(Color("63f7ff"), 2.2), Vector3(0, 0.6, 0))
		cell.name = "Cell"
		beacon.visible = false
		add_child(beacon)
		goal_nodes.append(beacon)

func _decorate(index: int, s: Array, colour: Color) -> void:
	var pipe := Models.material(Color("6c7f8c"))
	for k in 2:
		Models.part(detail, Models.tube(0.07, 0.07, s[2] - 0.4), pipe, Vector3(s[0] + s[2] / 2.0, 1.38 - k * 0.22, s[1] + 0.12 + k * 0.05), Vector3(0, 0, PI / 2))
	var random := RandomNumberGenerator.new()
	random.seed = 100 + index
	var placed := 0
	var tries := 0
	while placed < 9 and tries < 80:
		tries += 1
		var x: int = random.randi_range(s[0], s[0] + s[2] - 1)
		var y: int = random.randi_range(s[1], s[1] + s[3] - 1)
		if not _open(x, y) or (_open(x - 1, y) and _open(x + 1, y) and _open(x, y - 1) and _open(x, y + 1)):
			continue
		placed += 1
		var corner := Vector3(x + 0.5, 0, y + 0.5)
		if not _open(x, y - 1): corner.z -= 0.3
		elif not _open(x, y + 1): corner.z += 0.3
		elif not _open(x - 1, y): corner.x -= 0.3
		else: corner.x += 0.3
		if index == 4 or placed % 3 == 0:
			for blade in 4:
				var tall := random.randf_range(0.35, 0.8)
				Models.part(detail, Models.tube(0.0, 0.05, tall), Models.material(Color("38f0a8") if blade % 2 == 0 else Color("b86bff"), 1.1),
					corner + Vector3(random.randf_range(-0.14, 0.14), tall / 2.0, random.randf_range(-0.14, 0.14)),
					Vector3(random.randf_range(-0.25, 0.25), 0, random.randf_range(-0.25, 0.25)))
		elif placed % 2 == 0:
			Models.part(detail, Models.tube(0.2, 0.2, 0.5), Models.material(Color("4f6b52")), corner + Vector3(0, 0.25, 0))
			Models.part(detail, Models.tube(0.21, 0.21, 0.07), Models.material(colour, 0.7), corner + Vector3(0, 0.34, 0))
		else:
			Models.part(detail, Models.box(0.36, 0.36, 0.36), Models.material(Color("8a6a43")), corner + Vector3(0, 0.18, 0), Vector3(0, random.randf() * 1.5, 0))

func _layers(node: Node, bits: int) -> void:
	if node is VisualInstance3D:
		node.layers = bits
	for child in node.get_children():
		_layers(child, bits)

func _make_actor(slot: int, label: String) -> Dictionary:
	var model := Models.diver(world.PLAYER_COLORS[slot])
	var root := Node3D.new()
	root.add_child(model)
	var tag := _label(root, label, Vector3(0, 1.45, 0), world.PLAYER_COLORS[slot].lightened(0.45), 0.006)
	tag.no_depth_test = true
	_layers(root, 1 << (1 + slot))
	var torch := SpotLight3D.new()
	torch.position = Vector3(0, 0.9, -0.3)
	torch.spot_range = 11.0
	torch.spot_angle = 30.0
	torch.light_energy = 3.2
	torch.light_color = Color("fff4d6")
	root.add_child(torch)
	add_child(root)
	return {"root": root, "model": model, "tag": tag, "torch": torch, "label": label, "last": Vector3.ZERO, "phase": 0.0}

func _process(delta: float) -> void:
	if world == null or world.grid.is_empty():
		return
	if not built:
		_build()
		set_quality(high_quality)
	var now := Time.get_ticks_msec() / 1000.0
	for slot in world.players:
		var p = world.players[slot]
		if not actors.has(slot) or actors[slot].label != p.label:
			if actors.has(slot):
				actors[slot].root.queue_free()
			actors[slot] = _make_actor(slot, p.label)
		var a = actors[slot]
		var at := flat(p.pos)
		var moving: bool = at.distance_to(a.last) > delta * 0.4
		a.last = at
		a.phase += delta * 11.0
		a.root.position = at
		a.root.rotation.y = -p.angle - PI / 2
		a.model.rotation.x = -PI / 2 if p.down else 0.0
		a.model.position.y = 0.18 if p.down else 0.0
		a.tag.text = p.label + ("  DOWN" if p.down else "")
		a.torch.visible = p.torch and not p.down and high_quality
		Models.animate(a.model, a.phase, moving and not p.down)
	for slot in actors.keys():
		if not world.players.has(slot):
			actors[slot].root.queue_free()
			actors.erase(slot)
	for id in world.zombies:
		var z = world.zombies[id]
		if not monsters.has(id) or monsters[id].type != z.type:
			if monsters.has(id):
				monsters[id].root.queue_free()
			var root := Node3D.new()
			var model := Models.zombie(z.type)
			root.add_child(model)
			if z.type == 4:
				_light(root, Vector3(0, 2.0, 0), Color("ff49c8"), 5.0, 2.0)
				_label(root, "THE WARDEN", Vector3(0, 3.0, 0), Color("ff8ae0"))
			add_child(root)
			monsters[id] = {"root": root, "model": model, "type": z.type, "last": flat(z.pos), "phase": id * 1.7}
		var m = monsters[id]
		var at := flat(z.pos)
		var moving: bool = at.distance_to(m.last) > delta * 0.2
		m.last = at
		m.phase += delta * (15.0 if z.type == 1 else 7.0)
		m.root.position = at + Vector3(0, absf(sin(m.phase)) * 0.04, 0)
		m.root.rotation.y = lerp_angle(m.root.rotation.y, -z.face - PI / 2, minf(1.0, delta * 12.0))
		m.root.rotation.z = sin(m.phase * 0.5) * 0.07
		Models.animate(m.model, m.phase, moving)
	for id in monsters.keys():
		if not world.zombies.has(id):
			monsters[id].root.queue_free()
			monsters.erase(id)
	for i in waters.size():
		var level: float = world.water[i] / 100.0
		waters[i].visible = level > 0.02
		waters[i].position.y = 0.02 + level * 0.55
		breach_nodes[i].visible = world.breach[i] > 0
		breach_nodes[i].rotation.y = now * 6.0
	for i in door_nodes.size():
		var panel: Node3D = door_nodes[i].get_node("Panel")
		var goal_y: float = 0.65 if world.door_state[i] > 0 else -0.68
		panel.position.y = lerpf(panel.position.y, goal_y, minf(1.0, delta * 9.0))
	for i in shot_nodes.size():
		var node: MeshInstance3D = shot_nodes[i]
		node.visible = false
		if i < world.shots.size():
			var shot = world.shots[i]
			var a: Vector3 = flat(shot.a) + Vector3(0, 0.62, 0)
			var b: Vector3 = flat(shot.b) + Vector3(0, 0.62, 0)
			var length := a.distance_to(b)
			if length > 0.8:
				a = a.move_toward(b, 0.65)
				var thick := 0.09 if shot.gun == 1 else 0.025
				node.visible = true
				node.basis = Basis.looking_at(b - a, Vector3.UP) * Basis.from_scale(Vector3(thick, thick, a.distance_to(b)))
				node.position = (a + b) / 2.0
	_update_items(now)
	for i in goal_nodes.size():
		var beacon: Node3D = goal_nodes[i]
		beacon.visible = i < world.goals.size()
		if beacon.visible:
			beacon.position = flat(Vector2(world.goals[i][0], world.goals[i][1]))
			var cell: Node3D = beacon.get_node("Cell")
			cell.visible = world.goals[i][2] == 1
			cell.rotation.y = now * 2.5
			cell.position.y = 0.65 + 0.12 * sin(now * 3.0)

func _update_items(now: float) -> void:
	var seen := {}
	for item in world.items:
		var key := "%d_%d_%d" % [item[0], item[1], item[2]]
		seen[key] = true
		if not item_nodes.has(key):
			var node := Node3D.new()
			node.position = flat(Vector2(item[0], item[1]))
			if item[2] == 1:
				Models.part(node, Models.box(0.32, 0.22, 0.22), Models.material(Color("eef4f8"), 0.3), Vector3(0, 0.3, 0))
				Models.part(node, Models.box(0.18, 0.06, 0.24), Models.material(Color("ff3347"), 1.5), Vector3(0, 0.3, 0))
				Models.part(node, Models.box(0.06, 0.18, 0.24), Models.material(Color("ff3347"), 1.5), Vector3(0, 0.3, 0))
			else:
				for k in 3:
					Models.part(node, Models.tube(0.05, 0.05, 0.22), Models.material(Color("ffb22e"), 0.9), Vector3(-0.12 + k * 0.12, 0.3, 0))
			add_child(node)
			item_nodes[key] = node
		item_nodes[key].rotation.y = now * 1.6
	for key in item_nodes.keys():
		if not seen.has(key):
			item_nodes[key].queue_free()
			item_nodes.erase(key)

func _wall_between(from: Vector3, to: Vector3) -> float:
	for step in range(1, 21):
		var at := from.lerp(to, step / 20.0)
		if not _open(int(at.x), int(at.z)):
			return maxf(0.12, (step - 1) / 20.0)
	return 1.0

func place_camera(camera: Camera3D, slot: int, mode: int, yaw: float, delta: float) -> void:
	var p = world.players.get(slot)
	if p == null:
		return
	var at := flat(p.pos)
	var forward := Vector3(cos(yaw), 0, sin(yaw))
	var everything := 0xFFFFF
	camera.fov = 78.0 if mode == 0 else 60.0
	if mode == 0:
		var eye := 0.28 if p.down else 1.0
		camera.cull_mask = everything & ~(1 << (1 + slot))
		camera.position = at + Vector3(0, eye, 0) - forward * 0.05
		camera.look_at(camera.position + forward + Vector3(0, -0.04, 0), Vector3.UP)
	elif mode == 1:
		camera.cull_mask = everything
		var head := at + Vector3(0, 1.1, 0)
		var wanted := head - forward * 2.7 + Vector3(0, 1.35, 0)
		var free := _wall_between(Vector3(head.x, 0, head.z), Vector3(wanted.x, 0, wanted.z))
		var target := head.lerp(wanted, free)
		target.y = wanted.y + (1.0 - free) * 0.9
		camera.position = camera.position.lerp(target, minf(1.0, delta * 14.0))
		camera.look_at(at + forward * 1.8 + Vector3(0, 0.5, 0), Vector3.UP)
	else:
		camera.cull_mask = everything
		camera.position = camera.position.lerp(at + Vector3(0, 11.5, 5.0), minf(1.0, delta * 9.0))
		camera.look_at(camera.position - Vector3(0, 11.5, 5.0), Vector3.UP)

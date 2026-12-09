extends RefCounted

static var _materials := {}

static func material(color: Color, glow := 0.0) -> StandardMaterial3D:
	var key := "%s/%.2f" % [color.to_html(), glow]
	if not _materials.has(key):
		var m := StandardMaterial3D.new()
		m.albedo_color = color
		m.roughness = 0.75
		if color.a < 1.0:
			m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		if glow > 0.0:
			m.emission_enabled = true
			m.emission = color
			m.emission_energy_multiplier = glow
		_materials[key] = m
	return _materials[key]

static func part(parent: Node3D, mesh: Mesh, mat: Material, at: Vector3, turn := Vector3.ZERO) -> MeshInstance3D:
	var node := MeshInstance3D.new()
	node.mesh = mesh
	node.material_override = mat
	node.position = at
	node.rotation = turn
	parent.add_child(node)
	return node

static func box(x: float, y: float, z: float) -> BoxMesh:
	var mesh := BoxMesh.new()
	mesh.size = Vector3(x, y, z)
	return mesh

static func ball(radius: float) -> SphereMesh:
	var mesh := SphereMesh.new()
	mesh.radius = radius
	mesh.height = radius * 2.0
	mesh.radial_segments = 12
	mesh.rings = 6
	return mesh

static func tube(top: float, bottom: float, height: float) -> CylinderMesh:
	var mesh := CylinderMesh.new()
	mesh.top_radius = top
	mesh.bottom_radius = bottom
	mesh.height = height
	mesh.radial_segments = 12
	mesh.rings = 1
	return mesh

static func capsule(radius: float, height: float) -> CapsuleMesh:
	var mesh := CapsuleMesh.new()
	mesh.radius = radius
	mesh.height = height
	mesh.radial_segments = 10
	mesh.rings = 3
	return mesh

static func limb(parent: Node3D, label: String, at: Vector3, length: float, thickness: float, mat: Material) -> Node3D:
	var joint := Node3D.new()
	joint.name = label
	joint.position = at
	parent.add_child(joint)
	part(joint, capsule(thickness, length), mat, Vector3(0, -length / 2.0, 0))
	return joint

# models face the negative Z axis
static func diver(color: Color) -> Node3D:
	var root := Node3D.new()
	var suit := material(color.darkened(0.25))
	var trim := material(color, 0.35)
	var dark := material(Color("1b2530"))
	limb(root, "LegL", Vector3(-0.1, 0.38, 0), 0.38, 0.075, dark)
	limb(root, "LegR", Vector3(0.1, 0.38, 0), 0.38, 0.075, dark)
	part(root, capsule(0.19, 0.48), suit, Vector3(0, 0.6, 0))
	part(root, box(0.3, 0.07, 0.26), trim, Vector3(0, 0.52, 0))
	part(root, ball(0.17), material(color), Vector3(0, 0.94, 0))
	part(root, box(0.22, 0.1, 0.08), material(Color("bdf7ff"), 1.6), Vector3(0, 0.95, -0.13))
	for side in [-1.0, 1.0]:
		part(root, tube(0.07, 0.07, 0.4), material(Color("8c9aa8")), Vector3(0.09 * side, 0.64, 0.22))
		part(root, capsule(0.055, 0.34), suit, Vector3(0.17 * side, 0.66, -0.13), Vector3(PI / 2.3, 0, 0.25 * side))
	part(root, box(0.09, 0.11, 0.5), material(Color("39434e")), Vector3(0.06, 0.62, -0.34))
	part(root, box(0.05, 0.05, 0.08), material(Color("fff2b0"), 2.0), Vector3(0.06, 0.64, -0.6))
	return root

static func zombie(type: int) -> Node3D:
	var root := Node3D.new()
	var eye := material(Color("ff3b2f"), 3.0)
	if type == 1:
		var hide := material(Color("8a5b3a"))
		part(root, capsule(0.15, 0.62), hide, Vector3(0, 0.26, 0.02), Vector3(PI / 2, 0, 0))
		part(root, ball(0.14), material(Color("a8714a")), Vector3(0, 0.3, -0.36))
		for side in [-1.0, 1.0]:
			part(root, ball(0.035), eye, Vector3(0.06 * side, 0.34, -0.48))
			limb(root, "LegL" if side < 0 else "LegR", Vector3(0.2 * side, 0.26, -0.18), 0.3, 0.045, hide).rotation.z = 0.7 * side
			limb(root, "ArmL" if side < 0 else "ArmR", Vector3(0.2 * side, 0.26, 0.24), 0.3, 0.045, hide).rotation.z = 0.7 * side
		for i in 3:
			part(root, tube(0.0, 0.05, 0.16), material(Color("d9c8a0")), Vector3(0, 0.44, -0.15 + i * 0.18))
		return root
	var skin: StandardMaterial3D = material([Color("5f9a46"), Color("5f9a46"), Color("55663f"), Color("c9cfc0"), Color("6d3a7a")][type])
	var cloth := material([Color("33482f"), Color("33482f"), Color("2c3238"), Color("4a4f66"), Color("2b1634")][type])
	var wide := 1.0
	if type == 2:
		wide = 1.5
	if type == 3:
		wide = 0.75
	limb(root, "LegL", Vector3(-0.11 * wide, 0.4, 0), 0.4, 0.08 * wide, cloth)
	limb(root, "LegR", Vector3(0.11 * wide, 0.4, 0), 0.4, 0.08 * wide, cloth)
	part(root, capsule(0.19 * wide, 0.52), cloth, Vector3(0, 0.64, -0.04), Vector3(-0.3, 0, 0))
	for side in [-1.0, 1.0]:
		var arm := limb(root, "ArmL" if side < 0 else "ArmR", Vector3(0.23 * side * wide, 0.82, -0.1), 0.46, 0.058 * wide, skin)
		arm.rotation.x = 1.35
	if type == 3:
		part(root, capsule(0.13, 0.42), skin, Vector3(0, 1.08, -0.16))
		for side in [-1.0, 1.0]:
			part(root, tube(0.17, 0.0, 0.06), material(Color("e0a9a0")), Vector3(0.18 * side, 1.12, -0.14), Vector3(0, 0, PI / 2 * side))
		part(root, box(0.2, 0.05, 0.03), material(Color("20141c")), Vector3(0, 1.1, -0.29))
	else:
		part(root, box(0.27 * wide, 0.25, 0.25), skin, Vector3(0, 1.0, -0.17))
		for side in [-1.0, 1.0]:
			part(root, ball(0.035), eye, Vector3(0.07 * side, 1.03, -0.3))
		part(root, box(0.16, 0.04, 0.03), material(Color("2a0d0d")), Vector3(0, 0.93, -0.3))
	if type == 2:
		var armour := material(Color("77828d"))
		part(root, box(0.56, 0.3, 0.14), armour, Vector3(0, 0.72, -0.28), Vector3(-0.3, 0, 0))
		for side in [-1.0, 1.0]:
			part(root, ball(0.17), armour, Vector3(0.32 * side, 0.86, -0.08))
	if type == 4:
		part(root, ball(0.16), material(Color("ff49c8"), 3.0), Vector3(0, 0.7, -0.24))
		for side in [-1.0, 1.0]:
			part(root, tube(0.0, 0.08, 0.45), material(Color("e8d7b0")), Vector3(0.17 * side, 1.28, -0.14), Vector3(0, 0, -0.5 * side))
			for i in 3:
				part(root, tube(0.0, 0.07, 0.3), material(Color("c23bd6"), 0.8), Vector3(0.18 * side, 0.9 - i * 0.18, 0.16), Vector3(1.1, 0, -0.6 * side))
		root.scale = Vector3.ONE * 2.0
	if type == 2:
		root.scale = Vector3.ONE * 1.2
	return root

static func animate(model: Node3D, phase: float, moving: bool) -> void:
	var swing := sin(phase) * (0.65 if moving else 0.0)
	for pair in [["LegL", 1.0], ["LegR", -1.0]]:
		var leg := model.get_node_or_null(NodePath(pair[0]))
		if leg:
			leg.rotation.x = swing * pair[1]

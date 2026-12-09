extends Control

var ping: Array[float] = []
var frame: Array[float] = []


func _ready() -> void:
	custom_minimum_size = Vector2(250, 56)


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), Color(0, 0, 0, 0.45))
	_plot(ping, Color("5dff8a"))
	_plot(frame, Color("ffd166"))
	draw_string(ThemeDB.fallback_font, Vector2(5, 13), "ping (green)  frame time (yellow)  0-100 ms",
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Color.WHITE)


func _plot(values: Array[float], color: Color) -> void:
	if values.size() < 2:
		return
	var points := PackedVector2Array()
	for i in values.size():
		points.append(Vector2(size.x * i / 119.0, size.y - minf(values[i], 100.0) / 100.0 * (size.y - 16) - 1))
	draw_polyline(points, color, 1.5)

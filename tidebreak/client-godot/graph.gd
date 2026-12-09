extends Control

var title := ""
var unit := "ms"
var color := Color("5ee6ff")
var values: Array[float] = []

func push(value: float) -> void:
	values.append(value)
	if values.size() > 150:
		values.remove_at(0)
	queue_redraw()

func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.0, 0.03, 0.06, 0.75))
	var top := 1.0
	for v in values:
		top = maxf(top, v)
	if values.size() > 1:
		var points := PackedVector2Array()
		for i in values.size():
			points.append(Vector2(i * size.x / 149.0, size.y - 3.0 - values[i] / top * (size.y - 22.0)))
		draw_polyline(points, color, 1.5)
	var last: float = values.back() if not values.is_empty() else 0.0
	draw_string(ThemeDB.fallback_font, Vector2(6, 14), "%s  %.1f %s  (max %.1f)" % [title, last, unit, top],
		HORIZONTAL_ALIGNMENT_LEFT, size.x - 8, 12, Color.WHITE)

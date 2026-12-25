extends Control
## Draws the per-frame cost breakdown fed by FrameProfiler and EngineFrameMetrics: the
## wall frame split into engine buckets, then the script share by named section. One
## _draw() pass keeps the diagnostic itself off the profile.

const ROW_HEIGHT: float = 15.0
const HEADER_HEIGHT: float = 44.0
const BAR_HEIGHT: float = 14.0
const NAME_WIDTH: float = 208.0
const VALUE_WIDTH: float = 52.0
const PADDING: float = 6.0
const MIN_VISIBLE_MS: float = 0.005

const BACKGROUND := Color("1d1712ee")
const BORDER := Color("87633d")
const TEXT := Color("e8dcc6")
const DIM := Color("a4937a")
## They add up to one measured frame.
const BUCKET_KEYS: Array[String] = ["script_ms", "render_cpu_ms", "other_ms"]
const BUCKET_COLORS: Dictionary = {
	"script_ms": Color("8fbf7f"),
	"render_cpu_ms": Color("dfb86e"),
	"other_ms": Color("5c5148"),
}
const BUCKET_LABELS: Dictionary = {
	"script_ms": "script",
	"render_cpu_ms": "render",
	"other_ms": "idle+engine",
}

## When false only sections costing at least MIN_VISIBLE_MS are listed.
var show_all_sections: bool = false
## Draws the counter and engine-monitor footer.
var show_details: bool = false

var _budget: Dictionary = {}
var _sections: Array[Dictionary] = []
var _counters: Dictionary = {}
var _counter_names: Array[StringName] = []
var _sample: Dictionary = {}
var _physics_ticks: int = 0
var _unbalanced: int = 0
var _font: Font
var _font_size: int = 11
var _rows: Array[Dictionary] = []
var _footer: Array[String] = []


func _ready() -> void:
	name = "FrameBreakdownView"
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_font = ThemeDB.fallback_font


func update_frame(budget: Dictionary, sections: Array[Dictionary], counters: Dictionary, counter_names: Array[StringName], sample: Dictionary, physics_ticks: int, unbalanced: int) -> void:
	_budget = budget
	_sections = sections
	_counters = counters
	_counter_names = counter_names
	_sample = sample
	_physics_ticks = physics_ticks
	_unbalanced = unbalanced
	_rebuild_rows()
	custom_minimum_size = Vector2(NAME_WIDTH + VALUE_WIDTH * 2.0 + 84.0, _content_height())
	size = custom_minimum_size
	queue_redraw()


## Parent before child; an ancestor below the threshold is kept when a listed
## descendant needs somewhere to hang.
func _rebuild_rows() -> void:
	_rows.clear()
	var by_name: Dictionary = {}
	var children: Dictionary = {}
	var roots: Array[StringName] = []
	for section: Dictionary in _sections:
		var section_name: StringName = section["name"]
		by_name[section_name] = section
		var parent: StringName = section.get("parent", &"")
		if parent == &"":
			roots.append(section_name)
		else:
			if not children.has(parent):
				children[parent] = [] as Array[StringName]
			(children[parent] as Array[StringName]).append(section_name)
	var keep: Dictionary = {}
	for section: Dictionary in _sections:
		if show_all_sections or float(section["avg_self_ms"]) >= MIN_VISIBLE_MS or float(section["self_ms"]) >= MIN_VISIBLE_MS:
			var walk: StringName = section["name"]
			while walk != &"" and not keep.has(walk):
				keep[walk] = true
				walk = (by_name[walk] as Dictionary).get("parent", &"") if by_name.has(walk) else &""
	# A section whose parent was never recorded is unreachable from a root: emit it last.
	var emitted: Dictionary = {}
	for root: StringName in roots:
		_emit_row(root, 0, by_name, children, keep, emitted)
	for section: Dictionary in _sections:
		var orphan: StringName = section["name"]
		if not emitted.has(orphan) and keep.has(orphan):
			_emit_row(orphan, 0, by_name, children, keep, emitted)
	_footer.clear()
	if not show_details:
		return
	_build_footer()


func _emit_row(section_name: StringName, depth: int, by_name: Dictionary, children: Dictionary, keep: Dictionary, emitted: Dictionary) -> void:
	if emitted.has(section_name) or not keep.has(section_name) or not by_name.has(section_name):
		return
	emitted[section_name] = true
	var row: Dictionary = (by_name[section_name] as Dictionary).duplicate()
	row["depth"] = depth
	_rows.append(row)
	for child: StringName in children.get(section_name, [] as Array[StringName]):
		_emit_row(child, depth + 1, by_name, children, keep, emitted)


func _build_footer() -> void:
	_footer.append("draws %d · objects %d · prims %s · nodes %d" % [
		int(_sample.get("draw_calls", 0)), int(_sample.get("objects_drawn", 0)),
		_compact(float(_sample.get("primitives", 0.0))), int(_sample.get("nodes", 0)),
	])
	_footer.append("phys bodies %d · pairs %d · islands %d · ticks/frame %d" % [
		int(_sample.get("physics_active", 0)), int(_sample.get("physics_pairs", 0)),
		int(_sample.get("physics_islands", 0)), _physics_ticks,
	])
	# Engine monitors report the worst step of the last second, not a steady cost.
	_footer.append("worst in last 1s: frame %.2f ms · physics step %.2f ms" % [
		float(_budget.get("worst_frame_ms", 0.0)), float(_budget.get("worst_physics_step_ms", 0.0)),
	])
	_footer.append("vram %.0f MiB · static %.0f MiB · orphans %d" % [
		float(_sample.get("video_mem", 0.0)) / 1048576.0,
		float(_sample.get("static_mem", 0.0)) / 1048576.0,
		int(_sample.get("orphan_nodes", 0)),
	])
	for counter_name: StringName in _counter_names:
		if _counters.has(counter_name):
			_footer.append("%s %s" % [str(counter_name), str(_counters[counter_name])])


func _content_height() -> float:
	var height: float = HEADER_HEIGHT + float(_rows.size()) * ROW_HEIGHT + PADDING * 2.0
	if not _footer.is_empty():
		height += PADDING + float(_footer.size()) * ROW_HEIGHT
	if _unbalanced > 0:
		height += ROW_HEIGHT
	return height


func _draw() -> void:
	if _font == null:
		_font = ThemeDB.fallback_font
	var bounds := Rect2(Vector2.ZERO, size)
	draw_rect(bounds, BACKGROUND, true)
	draw_rect(bounds, BORDER, false, 1.0)
	var wall: float = maxf(float(_budget.get("wall_ms", 0.0)), 0.0001)
	var y: float = PADDING

	var bar_width: float = size.x - PADDING * 2.0
	var x: float = PADDING
	for key: String in BUCKET_KEYS:
		var value: float = maxf(float(_budget.get(key, 0.0)), 0.0)
		var width: float = clampf(value / wall, 0.0, 1.0) * bar_width
		if width > 0.0:
			draw_rect(Rect2(x, y, width, BAR_HEIGHT), BUCKET_COLORS[key], true)
		x += width
	draw_rect(Rect2(PADDING, y, bar_width, BAR_HEIGHT), BORDER, false, 1.0)
	y += BAR_HEIGHT + 3.0

	var legend: Array[String] = ["frame %.1f" % wall]
	for key: String in BUCKET_KEYS:
		legend.append("%s %.1f" % [BUCKET_LABELS[key], maxf(float(_budget.get(key, 0.0)), 0.0)])
	var gpu: float = float(_budget.get("render_gpu_ms", -1.0))
	legend.append("gpu %s" % ("%.1f" % gpu if gpu > 0.0 else "n/a"))
	draw_string(_font, Vector2(PADDING, y + 10.0), " · ".join(legend), HORIZONTAL_ALIGNMENT_LEFT, -1.0, _font_size, DIM)
	y += ROW_HEIGHT

	draw_string(_font, Vector2(PADDING, y + 10.0), "section", HORIZONTAL_ALIGNMENT_LEFT, -1.0, _font_size, DIM)
	draw_string(_font, Vector2(PADDING + NAME_WIDTH, y + 10.0), "self", HORIZONTAL_ALIGNMENT_RIGHT, VALUE_WIDTH, _font_size, DIM)
	draw_string(_font, Vector2(PADDING + NAME_WIDTH + VALUE_WIDTH, y + 10.0), "peak", HORIZONTAL_ALIGNMENT_RIGHT, VALUE_WIDTH, _font_size, DIM)
	y += ROW_HEIGHT

	# Scaled to the heaviest section, not the frame, so a small outlier still shows.
	var heaviest: float = MIN_VISIBLE_MS
	for row: Dictionary in _rows:
		heaviest = maxf(heaviest, float(row["avg_self_ms"]))
	var bar_x: float = PADDING + NAME_WIDTH + VALUE_WIDTH * 2.0 + 6.0
	var bar_span: float = maxf(0.0, size.x - PADDING - bar_x)
	for row: Dictionary in _rows:
		var average: float = float(row["avg_self_ms"])
		var indent: float = float(int(row["depth"])) * 8.0
		var label: String = str(row["name"])
		if int(row["calls"]) > 1:
			label += " ×%d" % int(row["calls"])
		draw_string(_font, Vector2(PADDING + indent, y + 10.0), label, HORIZONTAL_ALIGNMENT_LEFT, NAME_WIDTH - indent, _font_size, TEXT if int(row["depth"]) == 0 else DIM)
		draw_string(_font, Vector2(PADDING + NAME_WIDTH, y + 10.0), "%.2f" % average, HORIZONTAL_ALIGNMENT_RIGHT, VALUE_WIDTH, _font_size, TEXT)
		draw_string(_font, Vector2(PADDING + NAME_WIDTH + VALUE_WIDTH, y + 10.0), "%.2f" % float(row["peak_self_ms"]), HORIZONTAL_ALIGNMENT_RIGHT, VALUE_WIDTH, _font_size, DIM)
		if bar_span > 0.0:
			var width: float = clampf(average / heaviest, 0.0, 1.0) * bar_span
			draw_rect(Rect2(bar_x, y + 3.0, maxf(1.0, width), ROW_HEIGHT - 7.0), _row_color(average), true)
		y += ROW_HEIGHT

	if _unbalanced > 0:
		draw_string(_font, Vector2(PADDING, y + 10.0), "%d unbalanced scopes — split is approximate" % _unbalanced, HORIZONTAL_ALIGNMENT_LEFT, -1.0, _font_size, Color("e26d55"))
		y += ROW_HEIGHT
	if _footer.is_empty():
		return
	y += PADDING
	for line: String in _footer:
		draw_string(_font, Vector2(PADDING, y + 10.0), line, HORIZONTAL_ALIGNMENT_LEFT, size.x - PADDING * 2.0, _font_size, DIM)
		y += ROW_HEIGHT


func _row_color(milliseconds: float) -> Color:
	if milliseconds >= 4.0:
		return Color("e26d55")
	if milliseconds >= 1.0:
		return Color("dfb86e")
	return Color("8fbf7f")


func _compact(value: float) -> String:
	if value >= 1_000_000.0:
		return "%.1fM" % (value / 1_000_000.0)
	if value >= 1000.0:
		return "%.0fk" % (value / 1000.0)
	return "%d" % int(value)

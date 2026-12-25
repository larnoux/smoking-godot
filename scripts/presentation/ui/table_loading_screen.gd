# SPDX-License-Identifier: GPL-2.0-or-later
extends "res://scripts/presentation/ui/loading_screen.gd"
## Quiet wood and the original map photograph for the refreshed menu host.
## The parent still owns the source image, progress, fallbacks and window policy.

const Assets = preload("res://scripts/presentation/ui/table_menu_assets.gd")
const Style = preload("res://scripts/presentation/ui/table_menu_theme.gd")
const INK := Color("fff2dc")
const WHEAT := Color("ffce7f")
const STOCK := {
	"wood.jpg": "207c1d507430998162ad6b5025f2fc269553576522b4665384ced6095506ef78",
	"paper.webp": "2ba720e971c84f96a08d5b66043cd244f923fffaf5c67507f0f6ec2924b238cd",
}

var refreshed := false
var map_author := ""
var _display: Font
var _body: Font
var _print_layer: SmoothPrint


class SmoothPrint extends "res://scripts/presentation/ui/loading_screen.gd":
	var extent := Vector2.ZERO

	func _ready() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		var edge := Shader.new()
		edge.code = """
			shader_type canvas_item;
			void fragment() {
				vec2 distance_px = min(UV, vec2(1.0) - UV) / max(fwidth(UV), vec2(0.000001));
				COLOR.a *= smoothstep(0.0, 1.6, min(distance_px.x, distance_px.y));
			}
		"""
		var ink := ShaderMaterial.new()
		ink.shader = edge
		material = ink

	func _draw() -> void:
		if _levelshot != null:
			_draw_emulsion(extent, 0.35)


func _table_art_path() -> String:
	if not refreshed:
		return super._table_art_path()
	var paper := Assets.verified_path("paper.webp", STOCK["paper.webp"])
	if not paper.is_empty() and FileAccess.file_exists(paper.get_base_dir().path_join("wood.avif")):
		return paper.get_base_dir() + "/"
	var folder := ""
	for file: String in STOCK:
		var path := Assets.verified_path(file, STOCK[file])
		if path.is_empty() or (not folder.is_empty() and path.get_base_dir() != folder):
			return ""
		folder = path.get_base_dir()
	return folder + "/"


func _wood_image(art: String) -> Image:
	if refreshed and FileAccess.file_exists(art + "wood.avif"):
		return Assets.AVIF.plate("wood", art + "wood.avif")
	return super._wood_image(art)


func _sync_art() -> void:
	super._sync_art()
	if refreshed and _wood != null and _print_layer == null:
		_body = Style._face("oswald", ThemeDB.fallback_font)
		_display = Style._face("anton", _body)
		_print_layer = SmoothPrint.new()
		add_child(_print_layer)
		resized.connect(_layout_print)
		_layout_print()


func _release_art() -> void:
	if _print_layer != null:
		resized.disconnect(_layout_print)
		_print_layer.hide()
		_print_layer.queue_free()
		_print_layer = null
		_body = null
		_display = null
	super._release_art()


func set_progress(stage_name: String, done: float) -> void:
	super.set_progress(stage_name, done)
	# configure() may replace the levelshot while already visible.
	if _print_layer != null and _print_layer._levelshot != _levelshot:
		_layout_print()


func _photo_rect(unit: float) -> Rect2:
	var dims := size / unit
	var source := _levelshot.get_size()
	var shot := source * minf(630.0 / source.x, 472.5 / source.y) * 0.92
	shot *= minf(1.0, dims.y / 790.0)
	var origin := Vector2(dims.x / 2 - 231, dims.y * 0.505)
	return Rect2(origin - shot / 2, shot)


func _layout_print() -> void:
	queue_redraw()
	_print_layer._levelshot = _levelshot
	_print_layer.visible = _levelshot != null and size.x > 0 and size.y > 0
	if not _print_layer.visible:
		return
	var unit := minf(size.x / 1280.0, size.y / 720.0)
	var rect := _photo_rect(unit)
	_print_layer.position = rect.get_center() * unit
	_print_layer.rotation = -0.0698
	_print_layer.scale = Vector2.ONE * unit
	# close.py fills 1420 x 1070 for a 1400 x 1050 image. Cover the fill
	# plus a few texels for filtering. Scale both axes equally and retain all UVs.
	_print_layer.extent = rect.size * 1.026
	_print_layer.queue_redraw()


func _draw_table(screen: Vector2) -> void:
	if not refreshed:
		super._draw_table(screen)
		return
	var natural := _wood.get_size()
	var scaled := natural * maxf(screen.x / natural.x, screen.y / natural.y)
	draw_texture_rect(_wood, Rect2((screen - scaled) * 0.5, scaled), false)
	var unit := minf(screen.x / 1280.0, screen.y / 720.0)
	if _levelshot != null:
		var rect := _photo_rect(unit)
		draw_set_transform(rect.get_center() * unit, -0.0698, Vector2.ONE * unit)
		var stock := rect.size * Vector2(1760.0 / 1400.0, 1410.0 / 1050.0)
		draw_texture_rect(_paper, Rect2(-stock / 2, stock), false)
	draw_set_transform(Vector2.ZERO, 0, Vector2.ONE * unit)
	_draw_bands(screen / unit)
	_draw_status(screen / unit)
	draw_set_transform(Vector2.ZERO)


func _draw_bands(dims: Vector2) -> void:
	Style.draw_bands(self, dims)
	var middle := dims / 2
	var x := middle.x + (345 if _levelshot != null else 0)
	var mode := lines[0] if not lines.is_empty() else ""
	var name_text := title.replace("_", " ").to_upper()
	_words(name_text, _display, 32, Vector2(dims.x * 0.04, dims.y * 0.081), dims.x * 0.6, INK)
	if not map_author.is_empty():
		_words("by " + map_author, _body, 17, Vector2(dims.x * 0.66, dims.y * 0.081), dims.x * 0.30, INK, HORIZONTAL_ALIGNMENT_RIGHT)
	var panel := Rect2(x - 197, middle.y - 58 - (lines.size() - 1) * 23, 394, 116 + (lines.size() - 1) * 46)
	draw_rect(panel, Color("090603a8"))
	_words(mode.to_upper(), _display, 30, panel.position + Vector2(28, 42), 338, WHEAT)
	_limits(panel.position + Vector2(28, 100), 338)


func _draw_status(dims: Vector2) -> void:
	var row := dims.y * 0.9275
	var gutter := dims.x * 0.04
	var status := "Loading " + stage if not stage.is_empty() else "Awaiting snapshot"
	_words(status, _body, 18, Vector2(gutter, row), 185, INK)
	var rail := Rect2(gutter + 200, row - 3, dims.x - 2 * gutter - 284, 6)
	_draw_track(rail)
	rail.size.x *= fraction
	draw_rect(rail, WHEAT)
	_words("%d%%" % roundi(fraction * 100), _body, 20, Vector2(dims.x - gutter - 80, row), 80, INK, HORIZONTAL_ALIGNMENT_RIGHT)


func _draw_track(rail: Rect2) -> void:
	draw_rect(rail, Color("311a0766"))


func _limits(at: Vector2, width: float) -> void:
	for i in range(1, lines.size()):
		var value := lines[i].get_slice(" ", 1)
		var key := lines[i].get_slice(" ", 0).to_lower()
		var label: String = {"timelimit":"Time limit", "fraglimit":"Frag limit",
				"scorelimit":"Score limit", "duellimit":"Duel limit"}.get(key, "")
		if key == "timelimit":
			value += " min"
		if label.is_empty():
			_words(lines[i], _body, 17, at, width, INK)
		else:
			_words(label, _body, 19, at, width * 0.62, INK)
			_words(value, _body, 21, at, width, INK, HORIZONTAL_ALIGNMENT_RIGHT)
		at.y += 46


func _words(value: String, face: Font, points: int, pos: Vector2, width: float, color: Color,
		align := HORIZONTAL_ALIGNMENT_LEFT) -> void:
	var px := points
	while px > 12 and face.get_string_size(value, align, -1, px).x > width:
		px -= 1
	var baseline := pos + Vector2(0, (face.get_ascent(px) - face.get_descent(px)) / 2)
	draw_string(face, baseline + Vector2(1, 2), value, align, width, px, Color("0b0604d9"))
	draw_string(face, baseline, value, align, width, px, color)

# SPDX-License-Identifier: GPL-2.0-or-later
extends Control
## Described from CG_DrawInformation and Spoon's CG_DrawLoadingStage (code/cgame/cg_info.c,
## 633725a6). The port centres the 4:3 picture and text over a full-width bar.

const ContentAliases := preload("res://scripts/domain/content/content_aliases.gd")
const ContentImage := preload("res://scripts/adapters/content/content_image.gd")
const ContentServices := preload("res://scripts/adapters/content/content_services.gd")

const PAK_ROOT := "res://assets/_restricted_upstream/sg_pak0/"
const VIRTUAL := Vector2(640.0, 480.0)
## CG_DrawLoadingStage geometry, in virtual pixels.
const BAR_HEIGHT := 10.0
const BAR_LINE := 3.0
const BAR_DISTANCE := 10.0
const BAR_COLOR := Color(0.6, 0.4, 0.0, 0.6)
const PHOTO_RECT := Rect2(80.0, 75.0, 480.0, 360.0)
const LEVELSHOT_RECT := Rect2(100.0, 90.0, 440.0, 330.0)
## UI_SMALLFONT line pitch, PROP_HEIGHT in the source.
const LINE_PITCH := 27.0
const FONT_SIZE := 18.0
const FALLBACK_BACKGROUND := Color("201b16")

var stage: String = ""
var fraction: float = 0.0
var title: String = ""
var lines: Array[String] = []

var _background: Texture2D
var _photo: Texture2D
var _levelshot: Texture2D

const ART := "res://assets/_restricted_derivatives/loading-hd01/"
const CLOSE_ART := "res://assets/_restricted_derivatives/loading-hd02/"
var tabletop_enabled := false
## The earlier flat and close compositions remain selectable by the capture tool.
var print_study := "gentle"
var _wood: Texture2D
var _paper: Texture2D
var _serif: SystemFont
var _previous_aspect := Window.CONTENT_SCALE_ASPECT_KEEP


func _ready() -> void:
	name = "LoadingScreen"
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	if _background == null:
		_background = _texture("ui/bg/main.tga", true)
	if _photo == null:
		_photo = _texture("ui/bg/photo.tga", true)
	resized.connect(queue_redraw)
	visibility_changed.connect(_sync_art)


## `map_title` is the long name from the map's worldspawn message; `rule_lines` are already
## worded. `levelshot_path` is the catalogue's picture; empty searches sg_pak0's `levelshots/`.
func configure(map_name: String, map_title: String, rule_lines: Array[String], levelshot_path: String = "") -> void:
	title = map_title
	if is_visible_in_tree():
		_sync_art()
	lines = rule_lines
	_levelshot = null
	if not levelshot_path.is_empty():
		_levelshot = load_texture(levelshot_path)
		set_progress("", 0.0)
		return
	var candidates := PackedStringArray()
	for extension: String in [".jpg", ".tga", ".png"]:
		candidates.append(PAK_ROOT + "levelshots/" + map_name + extension)
	var found := ContentImage.first_existing(candidates)
	if not found.is_empty():
		_levelshot = load_texture(found)
	elif ContentServices.mode() != ContentServices.MODE_INSTALLED:
		# Nothing the resolver carries: a build that kept only the import cache still has it.
		for candidate: String in candidates:
			_levelshot = _imported(candidate)
			if _levelshot != null:
				break
	set_progress("", 0.0)


func set_progress(stage_name: String, done: float) -> void:
	stage = stage_name
	fraction = clampf(done, 0.0, 1.0)
	queue_redraw()


func has_levelshot() -> bool:
	return _levelshot != null


func _draw() -> void:
	var screen: Vector2 = size
	if screen.x <= 0.0 or screen.y <= 0.0:
		return
	if _wood != null:
		_draw_table(screen)
		return
	# Background, stretched to the whole window as the original did.
	if _background != null:
		draw_texture_rect(_background, Rect2(Vector2.ZERO, screen), false)
	else:
		draw_rect(Rect2(Vector2.ZERO, screen), FALLBACK_BACKGROUND)
	# 4:3 content, uniformly scaled and centred.
	var scale_factor: float = minf(screen.x / VIRTUAL.x, screen.y / VIRTUAL.y)
	var origin := Vector2((screen.x - VIRTUAL.x * scale_factor) * 0.5, (screen.y - VIRTUAL.y * scale_factor) * 0.5)
	if _levelshot != null:
		if _photo != null:
			draw_texture_rect(_photo, _content_rect(PHOTO_RECT, origin, scale_factor), false)
		draw_texture_rect(_levelshot, _content_rect(LEVELSHOT_RECT, origin, scale_factor), false)
	var y: float = 120.0 if _levelshot != null else 200.0
	var text_lines: Array[String] = []
	if not title.is_empty():
		text_lines.append(title)
	text_lines.append_array(lines)
	for line: String in text_lines:
		_draw_centered(line, y, origin, scale_factor)
		y += LINE_PITCH
	_draw_centered("Loading... %s" % stage if not stage.is_empty() else "Awaiting snapshot...", 454.0, origin, scale_factor)
	_draw_bar(screen)


## CG_DrawLoadingStage: the fill and a four-line frame, stretched across the full width.
func _draw_bar(screen: Vector2) -> void:
	var sx: float = screen.x / VIRTUAL.x
	var sy: float = screen.y / VIRTUAL.y
	var full: float = VIRTUAL.x - 2.0 * BAR_DISTANCE - 4.0 * BAR_LINE
	var bar_y: float = VIRTUAL.y - BAR_DISTANCE - 2.0 * BAR_LINE - BAR_HEIGHT
	var rects: Array[Rect2] = [
		Rect2(BAR_DISTANCE + 2.0 * BAR_LINE, bar_y, full * fraction, BAR_HEIGHT),
		Rect2(BAR_DISTANCE, VIRTUAL.y - BAR_DISTANCE - BAR_LINE, VIRTUAL.x - 2.0 * BAR_DISTANCE, BAR_LINE),
		Rect2(BAR_DISTANCE, VIRTUAL.y - BAR_DISTANCE - 4.0 * BAR_LINE - BAR_HEIGHT, VIRTUAL.x - 2.0 * BAR_DISTANCE, BAR_LINE),
		Rect2(BAR_DISTANCE, VIRTUAL.y - BAR_DISTANCE - 3.0 * BAR_LINE - BAR_HEIGHT, BAR_LINE, BAR_HEIGHT + 2.0 * BAR_LINE),
		Rect2(VIRTUAL.x - BAR_DISTANCE - BAR_LINE, VIRTUAL.y - BAR_DISTANCE - 3.0 * BAR_LINE - BAR_HEIGHT, BAR_LINE, BAR_HEIGHT + 2.0 * BAR_LINE),
	]
	for rect: Rect2 in rects:
		if rect.size.x <= 0.0:
			continue
		draw_rect(Rect2(rect.position.x * sx, rect.position.y * sy, rect.size.x * sx, rect.size.y * sy), BAR_COLOR)


func _draw_centered(text: String, virtual_y: float, origin: Vector2, scale_factor: float) -> void:
	var font: Font = ThemeDB.fallback_font
	var font_size: int = maxi(10, int(FONT_SIZE * scale_factor))
	var width: float = VIRTUAL.x * scale_factor
	var baseline := Vector2(origin.x, origin.y + virtual_y * scale_factor + font.get_ascent(font_size))
	# UI_DROPSHADOW: the same string, black, offset down and right.
	draw_string(font, baseline + Vector2(2.0, 2.0) * scale_factor, text, HORIZONTAL_ALIGNMENT_CENTER, width, font_size, Color.BLACK)
	draw_string(font, baseline, text, HORIZONTAL_ALIGNMENT_CENTER, width, font_size, Color.WHITE)


func _content_rect(virtual_rect: Rect2, origin: Vector2, scale_factor: float) -> Rect2:
	return Rect2(origin + virtual_rect.position * scale_factor, virtual_rect.size * scale_factor)


## `required` marks the two backgrounds: in installed mode their absence is reported once.
func _texture(relative_path: String, required: bool = false) -> Texture2D:
	return load_texture(PAK_ROOT + relative_path, required)


## The picture at `path`, or null. Only `required` pictures are cached; a levelshot is a new
## texture each call so it leaves the GPU when dropped. The import-cache fallback is live code.
static func load_texture(path: String, required: bool = false) -> Texture2D:
	if path.is_empty():
		return null
	var alias: Dictionary = ContentAliases.asset_id_for_legacy_path(path)
	if not (bool(alias["ok"]) or alias["reason"] != ContentAliases.NO_LANE):
		return _read_directly(path)
	if required:
		var chrome := ContentImage.load_texture(path, true, true)
		if chrome != null:
			return chrome
	elif ContentImage.has_image(path):
		var image := ContentImage.load_image(path, true, false)
		if image != null:
			return ImageTexture.create_from_image(image)
	if ContentServices.mode() == ContentServices.MODE_INSTALLED:
		return null
	return _imported(path)


static func _imported(path: String) -> Texture2D:
	if ResourceLoader.exists(path):
		return ResourceLoader.load(path) as Texture2D
	return null


## The import cache first, then the file's own bytes.
static func _read_directly(path: String) -> Texture2D:
	var imported := _imported(path)
	if imported != null:
		return imported
	if not FileAccess.file_exists(path):
		return null
	var image := Image.load_from_file(path)
	if image == null or image.is_empty():
		return null
	return ImageTexture.create_from_image(image)


func _table_art_path() -> String:
	if not tabletop_enabled:
		return ""
	var art := ART
	if print_study == "close":
		art = CLOSE_ART
	elif print_study == "gentle":
		art = "res://assets/_restricted_derivatives/loading-hd03/"
	return art


# The app creates this control at startup and hides it immediately. Decode only
# on show, and give both the memory and the window policy back before play.
func _sync_art() -> void:
	if not is_visible_in_tree():
		_release_art()
		return
	if _wood != null:
		return
	var art := _table_art_path()
	if art.is_empty() or not FileAccess.file_exists(art + "paper.webp"):
		return
	var wood := _wood_image(art)
	var paper := Image.new()
	if wood == null:
		return
	if paper.load_webp_from_buffer(FileAccess.get_file_as_bytes(art + "paper.webp")) != OK:
		return
	_wood = ImageTexture.create_from_image(wood)
	_paper = ImageTexture.create_from_image(paper)
	if tabletop_enabled:
		_serif = SystemFont.new()
		_serif.font_names = PackedStringArray(["Georgia", "DejaVu Serif", "Times New Roman"])
	_previous_aspect = get_window().content_scale_aspect
	get_window().content_scale_aspect = Window.CONTENT_SCALE_ASPECT_EXPAND
	queue_redraw()


func _exit_tree() -> void:
	_release_art()


func _wood_image(art: String) -> Image:
	var wood := Image.new()
	if not FileAccess.file_exists(art + "wood.jpg"):
		return null
	if wood.load_jpg_from_buffer(FileAccess.get_file_as_bytes(art + "wood.jpg")) != OK:
		return null
	return wood


func _release_art() -> void:
	if _wood != null:
		_wood = null
		_paper = null
		_serif = null
		get_window().content_scale_aspect = _previous_aspect


func _draw_table(screen: Vector2) -> void:
	var wood_size := _wood.get_size()
	var cover := maxf(screen.x / wood_size.x, screen.y / wood_size.y)
	draw_texture_rect(_wood, Rect2((screen - wood_size * cover) / 2, wood_size * cover), false)
	var unit := minf(screen.x / 1280.0, screen.y / 720.0)
	var center := screen * 0.5
	var ink := Color("ffe9bc")
	var gold := Color("edb86b")
	if print_study == "close" and _levelshot != null:
		_draw_close_print(center, unit, ink, gold)
		_draw_footer(screen, unit, ink, gold)
		return
	var column := center.x
	if _levelshot != null:
		var source := _levelshot.get_size()
		var shot := source * minf(630.0 / source.x, 472.5 / source.y)
		if print_study == "gentle":
			shot *= 0.92
		var at := center + Vector2(-231, -39) * unit
		draw_set_transform(at, -0.0698, Vector2.ONE * unit)
		# The mounted02 aperture is 1400 x 1050 in a 1760 x 1410 shadow layer.
		var stock := shot * Vector2(1760.0 / 1400.0, 1410.0 / 1050.0)
		draw_texture_rect(_paper, Rect2(-stock / 2, stock), false)
		if print_study == "gentle":
			_draw_emulsion(shot, 0.35)
		else:
			draw_texture_rect(_levelshot, Rect2(-shot / 2, shot), false, Color("ffe9cb"))
		draw_set_transform(Vector2.ZERO)
		column += 354 * unit
	var mid := Vector2(column, center.y - 26 * unit)
	var count := maxi(0, lines.size() - 1)
	var top := mid - Vector2(0, (64 + count * 17) * unit)
	_caption(title, top, 64, 460, unit, ink)
	var divider := top + Vector2(0, 57 * unit)
	for sign_x: float in [-1.0, 1.0]:
		draw_line(divider + Vector2(sign_x * 14, 0) * unit, divider + Vector2(sign_x * 138, 0) * unit, gold, unit)
	draw_set_transform(divider, PI / 4, Vector2.ONE * unit)
	draw_rect(Rect2(-4, -4, 8, 8), gold)
	draw_set_transform(Vector2.ZERO)
	for i in lines.size():
		var y := 99 if i == 0 else 113 + i * 34
		_caption(lines[i], top + Vector2(0, y * unit), 33 if i == 0 else 24, 452, unit, gold if i == 0 else ink)
	_draw_footer(screen, unit, ink, gold)


func _draw_footer(screen: Vector2, unit: float, ink: Color, gold: Color) -> void:
	var foot := Vector2(screen.x * 0.5, screen.y - 38 * unit)
	var label := "Awaiting snapshot..." if stage.is_empty() else "Loading... %s" % stage
	_caption(label, foot - Vector2(0, 28 * unit), 22, 1000, unit, ink)
	var rail := Rect2(foot - Vector2(558, 0) * unit, Vector2(1116, 4) * unit)
	draw_rect(rail.grow(unit), Color("1d100bd9"))
	draw_rect(rail, Color("ffe6bb45"))
	if fraction > 0:
		rail.size.x *= fraction
		draw_rect(rail, gold)


func _caption(value: String, at: Vector2, points: int, span: float, unit: float, color: Color) -> void:
	if value.is_empty():
		return
	var width := span * unit
	var px := maxi(1, roundi(points * unit))
	var measured := _serif.get_string_size(value, HORIZONTAL_ALIGNMENT_LEFT, -1, px).x
	if measured > width:
		px = maxi(1, floori(px * width / measured))
	var pos := at + Vector2(-width / 2, (_serif.get_ascent(px) - _serif.get_descent(px)) / 2)
	draw_string_outline(_serif, pos, value, HORIZONTAL_ALIGNMENT_CENTER, width, px, maxi(2, roundi(3 * unit)), Color("170c06aa"))
	draw_string(_serif, pos, value, HORIZONTAL_ALIGNMENT_CENTER, width, px, color)


func _draw_close_print(center: Vector2, unit: float, ink: Color, gold: Color) -> void:
	_caption(title, center - Vector2(0, 300 * unit), 48, 940, unit, ink)
	_caption("   ·   ".join(lines), center - Vector2(0, 252 * unit), 23, 1100, unit, gold)
	var source := _levelshot.get_size()
	var shot := source * minf(526.0 / source.x, 394.5 / source.y)
	draw_set_transform(center + Vector2(0, 21 * unit), -0.041, Vector2.ONE * unit)
	var stock := shot * Vector2(1760.0 / 1400.0, 1410.0 / 1050.0)
	draw_texture_rect(_paper, Rect2(-stock / 2, stock), false)
	_draw_emulsion(shot, 1.0)
	draw_set_transform(Vector2.ZERO)


func _draw_emulsion(shot: Vector2, curl: float) -> void:
	# The same projected edge curves as tools/loading_hd/close.py. Each strip
	# keeps its complete UV range. No offscreen viewport, 3D scene or animation.
	var prev := Vector2.ZERO
	var last_tone := Color.WHITE
	for i in 33:
		var u := i / 32.0
		var x := u * 2.0 - 1.0
		var left := pow(maxf(-x, 0.0), 4)
		var right := pow(maxf(x, 0.0), 4)
		var edges := Vector2(-26 * left - 9 * right, -8 * left - 42 * right)
		edges += Vector2.ONE * 3 * sin(3 * x)
		edges = (edges * curl / 1050.0 + Vector2(-0.5, 0.5)) * shot.y
		var gain := 1.0 - 0.13 * right + 0.05 * left + 0.055 * exp(-pow((x - 0.78) / 0.12, 2))
		gain = lerpf(1.0, gain, curl)
		var tone := Color(gain, gain * 0.914, gain * 0.796)
		if i > 0:
			var v := (i - 1) / 32.0
			var a := (v - 0.5) * shot.x
			var b := (u - 0.5) * shot.x
			draw_polygon(PackedVector2Array([Vector2(a, prev.x), Vector2(b, edges.x),
					Vector2(b, edges.y), Vector2(a, prev.y)]),
					PackedColorArray([last_tone, tone, tone, last_tone]),
					PackedVector2Array([Vector2(v, 0), Vector2(u, 0), Vector2(u, 1), Vector2(v, 1)]), _levelshot)
		prev = edges
		last_tone = tone

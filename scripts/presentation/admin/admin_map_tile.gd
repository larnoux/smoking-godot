extends Button
## Pool map cards so a click cannot free its own button. Draw details in one overlay
## per card to avoid building a label tree for each map. Show a placeholder when the
## build lacks levelshots.

signal map_chosen(map_id: String)

const UiScale = preload("res://scripts/presentation/ui/ui_scale.gd")
const MenuLook = preload("res://scripts/presentation/ui/menu_look.gd")
const Write = preload("res://scripts/presentation/ui/admin_write.gd")


class Card extends Control:
	var tile: Button

	func _init() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func _draw() -> void:
		if tile != null:
			tile.call("paint", self)


var map_id: String = ""
var pool_index: int = 0

var _w: Write
var _card: Card
var _preview_height: float = 0.0
var _fields: Dictionary = {}
var _state: String = ""
var _playable: bool = false


func build(index: int, writer: Write, preview_size: Vector2) -> void:
	pool_index = index
	_w = writer
	_preview_height = preview_size.y
	name = "MapTile_pool_%02d" % index
	theme_type_variation = MenuLook.TILE
	focus_mode = Control.FOCUS_ALL
	clip_contents = true
	visible = false
	text = ""
	# A Button's minimum size ignores its children: the picture, three lines and gaps.
	custom_minimum_size = Vector2(0.0, preview_size.y + UiScale.space(112.0))
	_card = Card.new()
	_card.name = "Card"
	_card.tile = self
	_card.set_anchors_preset(Control.PRESET_FULL_RECT)
	var inset: float = UiScale.space(MenuLook.TILE_PAD)
	_card.offset_left = inset
	_card.offset_top = inset
	_card.offset_right = -inset
	_card.offset_bottom = -inset
	add_child(_card)
	pressed.connect(func() -> void: map_chosen.emit(map_id))


func hide_tile() -> void:
	_w.shown(self, false)


## `texture` is null when the map has no picture.
func show_map(row: Dictionary, is_current: bool, is_staged: bool, texture: Texture2D) -> void:
	var id: String = str(row.get("id", ""))
	if map_id != id:
		map_id = id
		_w.writes += 1
	var wanted: String = "MapTile_" + id
	if String(name) != wanted:
		name = wanted
	_w.shown(self, true)
	_playable = bool(row.get("playable", false))

	var state_text: String = ""
	var variation: StringName = MenuLook.TILE
	if is_current:
		state_text = "Playing now"
		variation = MenuLook.TILE_CURRENT
	elif is_staged:
		state_text = "Chosen for the next match"
		variation = MenuLook.TILE_CHOSEN
	if not _playable:
		var reason: String = str(row.get("reason", ""))
		state_text = reason if not reason.is_empty() else "Cannot be played"
	_w.property(self, "theme_type_variation", variation)
	_state = "current" if is_current else ("next" if is_staged else "")

	var missing: Array = row.get("missing_for", [])
	var note: String = ""
	if missing.size() == 1:
		note = "1 player does not have this map"
	elif missing.size() > 1:
		note = "%d players do not have this map" % missing.size()
	_w.tooltip(self, "" if missing.is_empty() else "Missing for: " + ", ".join(PackedStringArray(missing)))

	var status_tone: StringName = MenuLook.tile_status_tone(variation) if _playable else MenuLook.WARNING_LABEL
	var fields: Dictionary = {
		"title": str(row.get("label", id)),
		"title_colour": MenuLook.TEXT if _playable else MenuLook.disabled_text(),
		"status": state_text, "status_tone": status_tone, "note": note,
		"dim": not _playable, "texture": texture,
		"fill": Color.from_hsv(float(id.hash() % 360) / 360.0, 0.22, 0.26),
	}
	if fields != _fields:
		_fields = fields
		_w.writes += 1
		_card.queue_redraw()


## Called by the overlay during its own draw.
func paint(canvas: Control) -> void:
	if _fields.is_empty():
		return
	var width: float = canvas.size.x
	var picture := Rect2(0.0, 0.0, width, _preview_height)
	var fade: Color = Color(1, 1, 1, 0.38 if bool(_fields["dim"]) else 1.0)
	var texture: Texture2D = _fields["texture"] as Texture2D
	if texture != null:
		canvas.draw_texture_rect_region(texture, picture, _cover(texture, picture), fade)
	else:
		canvas.draw_rect(picture, (_fields["fill"] as Color) * fade, true)
	var font: Font = canvas.get_theme_default_font()
	if texture == null:
		var small: int = UiScale.font(17)
		var message: String = "No picture"
		var at: Vector2 = Vector2((width - font.get_string_size(message, HORIZONTAL_ALIGNMENT_LEFT, -1, small).x) * 0.5,
			(_preview_height + font.get_ascent(small)) * 0.5)
		canvas.draw_string(font, at, message, HORIZONTAL_ALIGNMENT_LEFT, -1, small, MenuLook.muted() * fade)
	var gap: float = UiScale.space(4.0)
	var y: float = _preview_height + gap
	var lines: Array = [
		["title", UiScale.font(22), _fields["title_colour"] as Color],
		["status", UiScale.font(17), canvas.get_theme_color(&"font_color", _fields["status_tone"] as StringName)],
		["note", UiScale.font(17), canvas.get_theme_color(&"font_color", MenuLook.WARNING_LABEL)],
	]
	for line: Array in lines:
		var point_size: int = int(line[1])
		var text: String = _fitted(font, str(_fields[line[0]]), point_size, width)
		var colour: Color = line[2] as Color
		canvas.draw_string(font, Vector2(0.0, y + font.get_ascent(point_size)), text, HORIZONTAL_ALIGNMENT_LEFT, -1, point_size, colour)
		y += font.get_height(point_size) + gap


## Centred crop: covers `target` without stretching.
static func _cover(texture: Texture2D, target: Rect2) -> Rect2:
	var whole: Vector2 = texture.get_size()
	var wanted: float = target.size.x / maxf(1.0, target.size.y)
	var have: float = whole.x / maxf(1.0, whole.y)
	if have > wanted:
		var narrow: float = whole.y * wanted
		return Rect2((whole.x - narrow) * 0.5, 0.0, narrow, whole.y)
	var short: float = whole.x / wanted
	return Rect2(0.0, (whole.y - short) * 0.5, whole.x, short)


static func _fitted(font: Font, text: String, size: int, width: float) -> String:
	if text.is_empty() or font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x <= width:
		return text
	var cut: String = text
	while cut.length() > 1 and font.get_string_size(cut + "...", HORIZONTAL_ALIGNMENT_LEFT, -1, size).x > width:
		cut = cut.substr(0, cut.length() - 1)
	return cut + "..."


func read_back() -> Dictionary:
	return {
		"id": map_id, "name": String(name), "label": str(_fields.get("title", "")),
		"status": str(_fields.get("status", "")), "note": str(_fields.get("note", "")),
		"status_tone": String(_fields.get("status_tone", MenuLook.PLAIN_LABEL)),
		"current": _state == "current", "next": _state == "next",
		"playable": _playable,
		"has_picture": _fields.get("texture") != null,
		"variation": String(theme_type_variation),
	}

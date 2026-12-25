# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Use tone for separation, fill and text for focus, and one accent action per screen.
## Express padding in UiScale base units and preload the theme locally.

const UiScale := preload("res://scripts/presentation/ui/ui_scale.gd")

## The shared menu theme's own colours. A panel of this look is opaque.
const TEXT := Color("eedfc5")
const ACCENT := Color("e4bc7a")
const PANEL := Color("29221b")
const RAISED := Color("493724")
const HOVER := Color("745231")
## The only hues besides the browns. A hue is never the only sign of a side.
const TEAM_RED := Color(1.0, 0.55, 0.45)
const TEAM_BLUE := Color(0.55, 0.72, 1.0)

## Corner radii: panel, button and card; field; bar.
const CORNER := 6
const FIELD_CORNER := 4
const BAR_CORNER := 3
## The same in every state, so a button never changes size (G6).
const BUTTON_PAD_X := 26.0
const BUTTON_PAD_Y := 13.0
const FIELD_PAD_X := 12.0
const FIELD_PAD_Y := 7.0
## The current tab's accent strip height, in base units.
const STRIP_HEIGHT := 4.0

const PRIMARY_BUTTON := &"PrimaryButton"
const DISCLOSURE_TOGGLE := &"DisclosureToggle"
## Label tones (G8), applied only with `set_tone`. `PLAIN_LABEL` is no variation.
const PLAIN_LABEL := &""
const MUTED_LABEL := &"MutedLabel"
const ACCENT_LABEL := &"AccentLabel"
## The one tone for a fault the player has to act on; the words always say it too (G8).
const WARNING := Color("ffb49b")
const WARNING_LABEL := &"WarningLabel"

const MENU_PANEL := &"MenuPanel"
const MENU_BACKDROP := &"MenuBackdrop"
const PANEL_PAD_X := 40.0
const PANEL_PAD_Y := 34.0
## A ScrollContainer variation; the band is a PanelContainer variation.
const PAGE_SURFACE := &"PageSurface"
const FOOTER_BAND := &"FooterBand"
## How far the band reaches above its bar, in base units, so the buttons sit mid-band.
const FOOTER_PAD_Y := 22.0
## Pixels the band reaches past the bar on the other sides. That passes any window edge, and the frame clips it.
const FOOTER_REACH := 8192.0
const PAGE_TAB := &"PageTab"
const SUB_PAGE_TAB := &"SubPageTab"
const ROW_BUTTON := &"RowButton"
const WAITING_BUTTON := &"WaitingButton"

const OVERLAY_PANEL := &"OverlayPanel"
const OVERLAY_OPACITY := 221.0 / 255.0
const OVERLAY_PAD_X := 22.0
const OVERLAY_PAD_Y := 18.0
const SECTION := &"Section"
const SECTION_OPACITY := 0.62
const SECTION_PAD_X := 14.0
const SECTION_PAD_Y := 8.0
const TEAM_COLUMN_RED := &"TeamColumnRed"
const TEAM_COLUMN_BLUE := &"TeamColumnBlue"
const TEAM_COLUMN_FREE := &"TeamColumnFree"
const TEAM_COLUMN_PAD_Y := 10.0
const PENDING_BAR := &"PendingBar"
const PENDING_PAD_Y := 9.0
## A theme type whose `normal` and `marked` boxes `draw_seat_row` reads.
const SEAT_ROW := &"SeatRow"
const ROW_GAP := 3.0
const ICON_BUTTON := &"IconButton"
const ICON_PAD_X := 9.0
const ICON_PAD_Y := 5.0
const PICKER_BUTTON := &"PickerButton"
const PICKER_PAD_LEFT := 10.0
const PICKER_PAD_RIGHT := 8.0
const PICKER_PAD_Y := 4.0
const TILE := &"Tile"
const TILE_CHOSEN := &"TileChosen"
const TILE_CURRENT := &"TileCurrent"
const TILE_PAD := 6.0

## Padded tight so a developer tool's many rows fit a 1280x720 screen.
const TOOL_BUTTON := &"ToolButton"
const TOOL_PAD_X := 8.0
const TOOL_PAD_Y := 5.0
const READOUT_PANEL := &"ReadoutPanel"
const READOUT_OPACITY := 0.7
const READOUT_PAD_X := 12.0
const READOUT_PAD_Y := 10.0
const DIALOG := &"Dialog"
const DIALOG_PAD := 12.0

## Scrim opacity over a running match, and where nothing behind is to be seen.
const MATCH_SCRIM_OPACITY := 0.88
const SOLID_SCRIM_OPACITY := 1.0

static var _theme: Theme = null
static var _tones: Dictionary = {}


static func muted() -> Color:
	return TEXT.lerp(PANEL, 0.38)


static func on_accent() -> Color:
	return PANEL.darkened(0.45)


## The surfaces below, each a step darker than the panel (G2).
static func backdrop() -> Color:
	return PANEL.darkened(0.55)


static func rail() -> Color:
	return PANEL.darkened(0.28)


static func footer() -> Color:
	return PANEL.darkened(0.18)


static func field() -> Color:
	return PANEL.darkened(0.35)


static func card() -> Color:
	return PANEL.darkened(0.16)


static func selection() -> Color:
	return Color(HOVER, 0.85)


static func focus_text() -> Color:
	return ACCENT.lightened(0.25)


static func pressed_fill() -> Color:
	return HOVER.darkened(0.15)


static func disabled_fill() -> Color:
	return RAISED.darkened(0.35)


static func disabled_text() -> Color:
	return TEXT.darkened(0.5)


## Text colour of a row's small button that has nothing to do and sits on no fill.
static func spent_text() -> Color:
	return muted().darkened(0.3)


## The colour the theme gives a label tone, for code that draws words itself.
static func tone_color(tone: StringName) -> Color:
	if tone == MUTED_LABEL:
		return muted()
	if tone == ACCENT_LABEL:
		return ACCENT
	if tone == WARNING_LABEL:
		return WARNING
	assert(tone == PLAIN_LABEL, "not a label tone of the look: %s" % tone)
	return TEXT


static func scrim(opacity: float = MATCH_SCRIM_OPACITY) -> Color:
	return Color(backdrop(), opacity)


## The only kind of box this look draws: no border.
static func flat(color: Color, corner: int) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = color
	style.set_corner_radius_all(corner)
	return style


## In base units, the same on both sides of each axis.
static func pad(style: StyleBox, horizontal: float, vertical: float) -> void:
	style.content_margin_left = UiScale.space(horizontal)
	style.content_margin_right = UiScale.space(horizontal)
	style.content_margin_top = UiScale.space(vertical)
	style.content_margin_bottom = UiScale.space(vertical)


static func button_box(color: Color) -> StyleBoxFlat:
	var style := flat(color, CORNER)
	pad(style, BUTTON_PAD_X, BUTTON_PAD_Y)
	return style


## Also shows a value that cannot be edited (G11).
static func field_box() -> StyleBoxFlat:
	var style := flat(field(), FIELD_CORNER)
	pad(style, FIELD_PAD_X, FIELD_PAD_Y)
	return style


## A strip on no fill. A wash would lift the well to the panel's tone, and the words would
## seem to sit on nothing.
static func field_focus_box() -> MarkedBox:
	return marked_box(Color(ACCENT, 0.0), FIELD_PAD_X, FIELD_PAD_Y)


## `fill` with a strip along `side`, inset by that side's padding so it runs under the words
## and not into the corners. It is a `MarkedBox` because a flat box draws a strip only as a border.
static func marked_box(fill: Color, pad_x: float, pad_y: float, strip_color: Color = ACCENT,
		side: Side = SIDE_BOTTOM) -> MarkedBox:
	var box := MarkedBox.new()
	box.fill = flat(fill, CORNER)
	box.strip = flat(strip_color, BAR_CORNER)
	box.strip_height = UiScale.space(STRIP_HEIGHT)
	box.strip_side = side
	var along := pad_x if side == SIDE_TOP or side == SIDE_BOTTOM else pad_y
	# `UiScale.space` floors at a pixel, so zero padding along the side is handled here as zero inset.
	box.strip_inset = UiScale.space(along) if along > 0.0 else 0.0
	pad(box, pad_x, pad_y)
	return box


## Two fills drawn in order, neither an outline, so the borderless guard finds nothing in it.
class MarkedBox:
	extends StyleBox
	var fill: StyleBoxFlat = null
	var strip: StyleBoxFlat = null
	## Measured across the side the strip runs along.
	var strip_height: float = 0.0
	## How far short of each end of its side the strip stops.
	var strip_inset: float = 0.0
	var strip_side: Side = SIDE_BOTTOM

	func _draw(to_canvas_item: RID, rect: Rect2) -> void:
		fill.draw(to_canvas_item, rect)
		if strip_side == SIDE_LEFT or strip_side == SIDE_RIGHT:
			var height := maxf(0.0, rect.size.y - 2.0 * strip_inset)
			var x := rect.position.x if strip_side == SIDE_LEFT else rect.end.x - strip_height
			strip.draw(to_canvas_item, Rect2(x, rect.position.y + (rect.size.y - height) * 0.5, strip_height, height))
			return
		var width := maxf(0.0, rect.size.x - 2.0 * strip_inset)
		var y := rect.position.y if strip_side == SIDE_TOP else rect.end.y - strip_height
		strip.draw(to_canvas_item, Rect2(rect.position.x + (rect.size.x - width) * 0.5, y, width, strip_height))


## Sets the variation alone, so the button keeps no overrides.
static func set_primary(button: Button, primary: bool) -> void:
	button.theme_type_variation = PRIMARY_BUTTON if primary else &""


## A row of a small menu: left-aligned words, the accent if it is the panel's one primary action (G5).
static func menu_row(button: Button, primary: bool) -> void:
	button.alignment = HORIZONTAL_ALIGNMENT_LEFT
	set_primary(button, primary)


## The only way a label changes tone. Never use a `font_color` override, or a `modulate`, which
## multiplies the text tone. The label must be under the look's theme.
static func set_tone(label: Label, tone: StringName) -> void:
	assert(tone == PLAIN_LABEL or tone == MUTED_LABEL or tone == ACCENT_LABEL or tone == WARNING_LABEL,
		"not a label tone of the look: %s" % tone)
	if label.theme_type_variation != tone:
		label.theme_type_variation = tone


## The tone of the tile's strip, so words and strip say the same thing.
static func tile_status_tone(variation: StringName) -> StringName:
	return ACCENT_LABEL if variation == TILE_CHOSEN else MUTED_LABEL


## A side of 0 stays 0, where `UiScale.space` would floor it at a pixel.
static func scaled(base: Vector2) -> Vector2:
	return Vector2(UiScale.space(base.x) if base.x > 0.0 else 0.0, UiScale.space(base.y) if base.y > 0.0 else 0.0)


static func popup_dialog(dialog: AcceptDialog, base_size: Vector2) -> void:
	dialog.popup_centered(Vector2i(scaled(base_size)))


## The theme goes on `panel` itself, so nothing outside it changes.
static func dress(panel: Control, variation: StringName) -> void:
	panel.theme = theme()
	panel.theme_type_variation = variation


## Text inside that names something by colour keeps that colour, because there it is data.
static func dress_readout(panel: PanelContainer) -> void:
	dress(panel, READOUT_PANEL)


## OK is the one accent (G5) and Cancel stays quiet. A window is not a Control, so `dress` cannot take it.
static func dress_dialog(dialog: AcceptDialog) -> void:
	dialog.theme = theme()
	dialog.theme_type_variation = DIALOG
	set_primary(dialog.get_ok_button(), true)


## Call from `canvas`'s own `_draw`. Rows are told apart by tone and a gap, not a rule (G1).
static func draw_seat_row(canvas: Control, marked: bool) -> void:
	var gap := UiScale.space(ROW_GAP)
	canvas.draw_style_box(canvas.get_theme_stylebox(&"marked" if marked else &"normal", SEAT_ROW),
		Rect2(0.0, gap * 0.5, canvas.size.x, maxf(0.0, canvas.size.y - gap)))


## A table's header, and every other body row.
static func plain_tone() -> StyleBox:
	if not _tones.has(&"plain"):
		_tones[&"plain"] = StyleBoxEmpty.new()
	return _tones[&"plain"] as StyleBox


static func alternate_tone() -> StyleBox:
	return _tone(&"alternate", card())


static func own_tone() -> StyleBox:
	return _tone(&"own", RAISED)


static func body_tone(index: int, own: int) -> StyleBox:
	if index == own:
		return own_tone()
	return alternate_tone() if index % 2 == 1 else plain_tone()


static func _tone(key: StringName, color: Color) -> StyleBox:
	if not _tones.has(key):
		_tones[key] = flat(color, FIELD_CORNER)
	return _tones[key] as StyleBox


# Marks are drawn in code because the repository tracks no image resources for them.
static func grabber_icon(color: Color) -> ImageTexture:
	var size := int(UiScale.space(22.0))
	var image := Image.create(size, size, false, Image.FORMAT_RGBA8)
	image.fill(Color(0.0, 0.0, 0.0, 0.0))
	var half := float(size) * 0.5
	for y: int in size:
		for x: int in size:
			var cover := clampf(half - Vector2(float(x) + 0.5, float(y) + 0.5).distance_to(Vector2(half, half)), 0.0, 1.0)
			if cover > 0.0:
				image.set_pixel(x, y, Color(color, cover))
	return ImageTexture.create_from_image(image)


## A rounded square that fills, never an outline. On, it carries a tick, so the state is
## never told by colour alone (G8).
static func check_icon(on: bool, enabled: bool) -> ImageTexture:
	var size := int(UiScale.space(24.0))
	var image := Image.create(size, size, false, Image.FORMAT_RGBA8)
	image.fill(Color(0.0, 0.0, 0.0, 0.0))
	var box := ACCENT if on else RAISED.lerp(HOVER, 0.5)
	var tick := on_accent()
	if not enabled:
		box = box.darkened(0.45)
		tick = tick.lerp(box, 0.4)
	var half := float(size) * 0.5
	var inset := float(size) * 0.12
	var radius := float(size) * 0.2
	var corner := half - inset - radius
	var stroke := float(size) * 0.075
	var a := Vector2(0.31, 0.52) * float(size)
	var b := Vector2(0.45, 0.66) * float(size)
	var c := Vector2(0.71, 0.37) * float(size)
	for y: int in size:
		for x: int in size:
			var at := Vector2(float(x) + 0.5, float(y) + 0.5)
			# Signed distance to the rounded square; half a pixel of coverage either side of its edge.
			var q := Vector2(absf(at.x - half) - corner, absf(at.y - half) - corner)
			var outside := Vector2(maxf(q.x, 0.0), maxf(q.y, 0.0)).length() + minf(maxf(q.x, q.y), 0.0) - radius
			var cover := clampf(0.5 - outside, 0.0, 1.0)
			if cover <= 0.0:
				continue
			var color := box
			if on:
				var near := minf(at.distance_to(Geometry2D.get_closest_point_to_segment(at, a, b)),
					at.distance_to(Geometry2D.get_closest_point_to_segment(at, b, c)))
				color = box.lerp(tick, clampf(stroke + 0.5 - near, 0.0, 1.0))
			image.set_pixel(x, y, Color(color, cover))
	return ImageTexture.create_from_image(image)


## Points right when closed, down when open.
static func disclosure_icon(open: bool, color: Color) -> ImageTexture:
	var size := int(UiScale.space(24.0))
	var image := Image.create(size, size, false, Image.FORMAT_RGBA8)
	image.fill(Color(0.0, 0.0, 0.0, 0.0))
	var inset := float(size) * 0.2
	var span := float(size) - 2.0 * inset
	for y: int in size:
		for x: int in size:
			# Along the point's axis `along` runs 0..1; the triangle narrows to the point.
			var across := (float(y) + 0.5 - inset) / span if not open else (float(x) + 0.5 - inset) / span
			var along := (float(x) + 0.5 - inset) / span if not open else (float(y) + 0.5 - inset) / span
			along = along * 1.15 - 0.05
			if along >= 0.0 and along <= 1.0 and absf(across - 0.5) <= 0.5 * (1.0 - along):
				image.set_pixel(x, y, color)
	return ImageTexture.create_from_image(image)


## Built once on `UiScale.menu_theme()`. The theme is shared, so never edit what it returns.
static func theme() -> Theme:
	if _theme != null:
		return _theme
	var themed := UiScale.menu_theme().duplicate() as Theme
	_add_panel(themed)
	_add_buttons(themed)
	_add_primary(themed)
	_add_pickers(themed)
	_add_toggles(themed)
	_add_fields(themed)
	_add_lists(themed)
	_add_bars(themed)
	_add_scroll_bars(themed)
	_add_frames(themed)
	_add_slider(themed)
	_add_separator(themed)
	_add_tooltip(themed)
	_add_labels(themed)
	_add_small_menu(themed)
	_add_pages(themed)
	_add_tabs(themed)
	_add_row_buttons(themed)
	_add_overlay(themed)
	_add_dense_buttons(themed)
	_add_tiles(themed)
	_add_tools(themed)
	_theme = themed
	return _theme


static func _add_panel(themed: Theme) -> void:
	themed.set_stylebox("panel", "PanelContainer", flat(PANEL, CORNER))


static func _add_buttons(themed: Theme) -> void:
	_add_quiet_button(themed, &"Button", BUTTON_PAD_X, BUTTON_PAD_X, BUTTON_PAD_Y, disabled_fill())
	for item: String in ["font_color", "font_hover_color", "font_pressed_color", "font_hover_pressed_color"]:
		themed.set_color(item, "Button", TEXT)
	themed.set_color("font_focus_color", "Button", focus_text())
	themed.set_color("font_disabled_color", "Button", disabled_text())


## A disabled accent button falls back to the quiet button's look.
static func _add_primary(themed: Theme) -> void:
	themed.set_type_variation(PRIMARY_BUTTON, "Button")
	themed.set_stylebox("normal", PRIMARY_BUTTON, button_box(ACCENT))
	themed.set_stylebox("hover", PRIMARY_BUTTON, button_box(ACCENT.lightened(0.12)))
	themed.set_stylebox("pressed", PRIMARY_BUTTON, button_box(ACCENT.darkened(0.12)))
	themed.set_stylebox("hover_pressed", PRIMARY_BUTTON, button_box(ACCENT.darkened(0.12)))
	themed.set_stylebox("focus", PRIMARY_BUTTON, _focus_wash(0.22, TEXT))
	for item: String in ["font_color", "font_hover_color", "font_pressed_color", "font_hover_pressed_color"]:
		themed.set_color(item, PRIMARY_BUTTON, on_accent())
	themed.set_color("font_focus_color", PRIMARY_BUTTON, on_accent().darkened(0.7))


static func _add_pickers(themed: Theme) -> void:
	for item: String in ["normal", "hover", "pressed", "disabled", "hover_pressed"]:
		themed.set_stylebox(item + "_mirrored", "OptionButton", themed.get_stylebox(item, "Button"))


## No box round a CheckBox; its mark fills, never an outline (G14).
static func _add_toggles(themed: Theme) -> void:
	var toggle_blank := StyleBoxEmpty.new()
	pad(toggle_blank, 6.0, 4.0)
	var toggle_hover := flat(Color(RAISED, 0.7), CORNER)
	pad(toggle_hover, 6.0, 4.0)
	for item: String in ["normal", "pressed", "disabled"]:
		themed.set_stylebox(item, "CheckBox", toggle_blank)
	themed.set_stylebox("hover", "CheckBox", toggle_hover)
	themed.set_stylebox("hover_pressed", "CheckBox", toggle_hover)
	themed.set_stylebox("focus", "CheckBox", _focus_wash(0.22))
	for item: String in ["font_color", "font_hover_color", "font_pressed_color", "font_hover_pressed_color"]:
		themed.set_color(item, "CheckBox", TEXT)
	themed.set_color("font_focus_color", "CheckBox", focus_text())
	# The marks are drawn in their own colours: nothing tints them.
	themed.set_color("checkbox_unchecked_color", "CheckBox", Color.WHITE)
	themed.set_color("checkbox_checked_color", "CheckBox", Color.WHITE)
	themed.set_icon("unchecked", "CheckBox", check_icon(false, true))
	themed.set_icon("checked", "CheckBox", check_icon(true, true))
	themed.set_icon("unchecked_disabled", "CheckBox", check_icon(false, false))
	themed.set_icon("checked_disabled", "CheckBox", check_icon(true, false))
	themed.set_type_variation(DISCLOSURE_TOGGLE, "CheckBox")
	for item: String in ["font_color", "font_hover_color", "font_pressed_color", "font_hover_pressed_color"]:
		themed.set_color(item, DISCLOSURE_TOGGLE, muted())
	for item: String in ["unchecked", "unchecked_disabled"]:
		themed.set_icon(item, DISCLOSURE_TOGGLE, disclosure_icon(false, muted()))
	for item: String in ["checked", "checked_disabled"]:
		themed.set_icon(item, DISCLOSURE_TOGGLE, disclosure_icon(true, muted()))


## A read-only many-line field keeps the text tone, because a value to select and copy is text (G11).
static func _add_fields(themed: Theme) -> void:
	for item: String in ["normal", "read_only"]:
		themed.set_stylebox(item, "LineEdit", field_box())
	themed.set_stylebox("focus", "LineEdit", field_focus_box())
	for item: String in ["font_color", "font_selected_color", "caret_color"]:
		themed.set_color(item, "LineEdit", TEXT)
	for item: String in ["font_uneditable_color", "font_placeholder_color"]:
		themed.set_color(item, "LineEdit", muted())
	themed.set_color("selection_color", "LineEdit", selection())
	for item: String in ["font_color", "font_readonly_color", "caret_color"]:
		themed.set_color(item, "TextEdit", TEXT)
	themed.set_color("font_placeholder_color", "TextEdit", muted())
	themed.set_color("selection_color", "TextEdit", selection())


static func _add_lists(themed: Theme) -> void:
	var list := flat(PANEL, CORNER)
	pad(list, 6.0, 6.0)
	themed.set_stylebox("panel", "PopupMenu", list)
	themed.set_stylebox("hover", "PopupMenu", flat(HOVER, FIELD_CORNER))
	for item: String in ["separator", "labeled_separator_left", "labeled_separator_right"]:
		themed.set_stylebox(item, "PopupMenu", StyleBoxEmpty.new())
	for item: String in ["font_color", "font_hover_color"]:
		themed.set_color(item, "PopupMenu", TEXT)
	themed.set_color("font_disabled_color", "PopupMenu", disabled_text())
	themed.set_color("font_separator_color", "PopupMenu", muted())


static func _add_bars(themed: Theme) -> void:
	themed.set_stylebox("background", "ProgressBar", flat(field(), BAR_CORNER))
	themed.set_stylebox("fill", "ProgressBar", flat(ACCENT, BAR_CORNER))


## A thin quiet grabber on no track (G14).
static func _add_scroll_bars(themed: Theme) -> void:
	var track := StyleBoxEmpty.new()
	pad(track, 4.0, 4.0)
	for type: String in ["VScrollBar", "HScrollBar"]:
		themed.set_stylebox("scroll", type, track)
		themed.set_stylebox("scroll_focus", type, track)
		themed.set_stylebox("grabber", type, flat(RAISED, BAR_CORNER))
		themed.set_stylebox("grabber_highlight", type, flat(HOVER, BAR_CORNER))
		themed.set_stylebox("grabber_pressed", type, flat(ACCENT.darkened(0.2), BAR_CORNER))


## Every other focus or frame box: none of them a ring.
static func _add_frames(themed: Theme) -> void:
	for type: String in ["TextEdit", "RichTextLabel", "ScrollContainer", "ProgressBar", "Label",
			"PanelContainer", "VBoxContainer", "HBoxContainer", "GridContainer", "MarginContainer"]:
		themed.set_stylebox("focus", type, StyleBoxEmpty.new())
	themed.set_stylebox("panel", "ScrollContainer", StyleBoxEmpty.new())
	themed.set_stylebox("normal", "RichTextLabel", StyleBoxEmpty.new())
	for item: String in ["normal", "read_only"]:
		themed.set_stylebox(item, "TextEdit", field_box())


## The track is a quiet button's tone so it shows on a panel and on the backdrop alike.
static func _add_slider(themed: Theme) -> void:
	var track := flat(RAISED, BAR_CORNER)
	var filled := flat(ACCENT.darkened(0.2), BAR_CORNER)
	var lit := flat(ACCENT, BAR_CORNER)
	for box: StyleBoxFlat in [track, filled, lit]:
		pad(box, 0.0, 4.0)
	themed.set_stylebox("slider", "HSlider", track)
	themed.set_stylebox("grabber_area", "HSlider", filled)
	themed.set_stylebox("grabber_area_highlight", "HSlider", lit)
	themed.set_stylebox("focus", "HSlider", _focus_wash(0.22))
	# In place of the engine's white circle.
	themed.set_icon("grabber", "HSlider", grabber_icon(ACCENT))
	themed.set_icon("grabber_highlight", "HSlider", grabber_icon(focus_text()))
	themed.set_icon("grabber_disabled", "HSlider", grabber_icon(RAISED.lerp(HOVER, 0.5).darkened(0.45)))


## A separator is a gap and never a rule, because rows are grouped by spacing (G1).
static func _add_separator(themed: Theme) -> void:
	themed.set_stylebox("separator", "HSeparator", StyleBoxEmpty.new())
	themed.set_constant("separation", "HSeparator", UiScale.gap(12))


static func _add_tooltip(themed: Theme) -> void:
	var tip := flat(rail(), FIELD_CORNER)
	pad(tip, FIELD_PAD_X, FIELD_PAD_Y)
	themed.set_stylebox("panel", "TooltipPanel", tip)
	themed.set_color("font_color", "TooltipLabel", TEXT)


static func _add_labels(themed: Theme) -> void:
	for variation: StringName in [MUTED_LABEL, ACCENT_LABEL, WARNING_LABEL]:
		themed.set_type_variation(variation, "Label")
		themed.set_color("font_color", variation, tone_color(variation))


static func _add_small_menu(themed: Theme) -> void:
	themed.set_type_variation(MENU_PANEL, "PanelContainer")
	var panel := flat(PANEL, CORNER)
	pad(panel, PANEL_PAD_X, PANEL_PAD_Y)
	themed.set_stylebox("panel", MENU_PANEL, panel)
	themed.set_type_variation(MENU_BACKDROP, "ScrollContainer")
	themed.set_stylebox("panel", MENU_BACKDROP, flat(backdrop(), 0))


## Neither box pads what it holds, so a page keeps the heights the no-scroll rule measured.
static func _add_pages(themed: Theme) -> void:
	themed.set_type_variation(PAGE_SURFACE, "ScrollContainer")
	themed.set_stylebox("panel", PAGE_SURFACE, flat(PANEL, 0))
	themed.set_type_variation(FOOTER_BAND, "PanelContainer")
	var band := flat(footer(), 0)
	# Zero on every side (`pad` floors a padding at a pixel, which would grow the foot).
	for side: Side in [SIDE_LEFT, SIDE_TOP, SIDE_RIGHT, SIDE_BOTTOM]:
		band.set_content_margin(side, 0.0)
	band.expand_margin_top = UiScale.space(FOOTER_PAD_Y)
	band.expand_margin_left = FOOTER_REACH
	band.expand_margin_right = FOOTER_REACH
	band.expand_margin_bottom = FOOTER_REACH
	themed.set_stylebox("panel", FOOTER_BAND, band)


## Every state of a level has one padding, so a tab never changes size.
static func _add_tabs(themed: Theme) -> void:
	themed.set_type_variation(PAGE_TAB, "Button")
	_add_quiet_button(themed, PAGE_TAB, BUTTON_PAD_X, BUTTON_PAD_X, BUTTON_PAD_Y, disabled_fill())
	_mark_held(themed, PAGE_TAB, BUTTON_PAD_X, BUTTON_PAD_Y)
	for item: String in ["font_color", "font_hover_color", "font_pressed_color", "font_hover_pressed_color"]:
		themed.set_color(item, PAGE_TAB, TEXT)
	themed.set_color("font_focus_color", PAGE_TAB, focus_text())

	var sub_x := BUTTON_PAD_X * 0.7
	var sub_y := BUTTON_PAD_Y * 0.7
	themed.set_type_variation(SUB_PAGE_TAB, "Button")
	var blank := flat(Color(RAISED, 0.0), CORNER)
	pad(blank, sub_x, sub_y)
	var under := flat(Color(RAISED, 0.6), CORNER)
	pad(under, sub_x, sub_y)
	for item: String in ["normal", "disabled"]:
		themed.set_stylebox(item, SUB_PAGE_TAB, blank)
	themed.set_stylebox("hover", SUB_PAGE_TAB, under)
	for item: String in ["pressed", "hover_pressed"]:
		themed.set_stylebox(item, SUB_PAGE_TAB, marked_box(RAISED, sub_x, sub_y))
	themed.set_stylebox("focus", SUB_PAGE_TAB, _focus_wash())
	themed.set_color("font_color", SUB_PAGE_TAB, muted())
	for item: String in ["font_hover_color", "font_pressed_color", "font_hover_pressed_color"]:
		themed.set_color(item, SUB_PAGE_TAB, TEXT)
	themed.set_color("font_focus_color", SUB_PAGE_TAB, focus_text())


static func _add_row_buttons(themed: Theme) -> void:
	var row_x := BUTTON_PAD_X * 0.6
	themed.set_type_variation(ROW_BUTTON, "Button")
	_add_quiet_button(themed, ROW_BUTTON, row_x, row_x, BUTTON_PAD_Y, Color(RAISED, 0.0))
	themed.set_color("font_disabled_color", ROW_BUTTON, spent_text())

	themed.set_type_variation(WAITING_BUTTON, "Button")
	for item: String in ["normal", "hover", "pressed", "hover_pressed"]:
		themed.set_stylebox(item, WAITING_BUTTON, button_box(field()))
	# It has focus while it waits, so its wash is the faintest that still shows and the well stays dark.
	themed.set_stylebox("focus", WAITING_BUTTON, _focus_wash(0.16))
	for item: String in ["font_color", "font_hover_color", "font_pressed_color", "font_hover_pressed_color"]:
		themed.set_color(item, WAITING_BUTTON, ACCENT)
	themed.set_color("font_focus_color", WAITING_BUTTON, focus_text())


static func _add_overlay(themed: Theme) -> void:
	themed.set_type_variation(OVERLAY_PANEL, "PanelContainer")
	var overlay := flat(Color(PANEL, OVERLAY_OPACITY), CORNER)
	pad(overlay, OVERLAY_PAD_X, OVERLAY_PAD_Y)
	themed.set_stylebox("panel", OVERLAY_PANEL, overlay)
	var section_tone := Color(rail(), SECTION_OPACITY)
	themed.set_type_variation(SECTION, "PanelContainer")
	var section := flat(section_tone, CORNER)
	pad(section, SECTION_PAD_X, SECTION_PAD_Y)
	themed.set_stylebox("panel", SECTION, section)
	var teams := {TEAM_COLUMN_RED: TEAM_RED, TEAM_COLUMN_BLUE: TEAM_BLUE}
	for column: StringName in teams:
		themed.set_type_variation(column, "PanelContainer")
		themed.set_stylebox("panel", column,
			marked_box(section_tone, SECTION_PAD_X, TEAM_COLUMN_PAD_Y, teams[column] as Color, SIDE_TOP))
	# The one column of a match without teams has no side to name, so it gets no strip, which would read as a rule.
	themed.set_type_variation(TEAM_COLUMN_FREE, "PanelContainer")
	var free := flat(section_tone, CORNER)
	pad(free, SECTION_PAD_X, TEAM_COLUMN_PAD_Y)
	themed.set_stylebox("panel", TEAM_COLUMN_FREE, free)
	themed.set_type_variation(PENDING_BAR, "PanelContainer")
	themed.set_stylebox("panel", PENDING_BAR,
		marked_box(RAISED.darkened(0.2), SECTION_PAD_X, PENDING_PAD_Y, ACCENT, SIDE_LEFT))
	# A seat row is a box container rather than a panel, so `draw_seat_row` reads these.
	themed.set_stylebox("normal", SEAT_ROW, flat(Color(RAISED, 0.3), FIELD_CORNER))
	themed.set_stylebox("marked", SEAT_ROW, marked_box(Color(ACCENT, 0.14), 0.0, 0.0, ACCENT, SIDE_LEFT))


## A disabled icon button is clear and dim, as it has nothing to do. A disabled picker keeps a darker fill.
static func _add_dense_buttons(themed: Theme) -> void:
	themed.set_type_variation(ICON_BUTTON, "Button")
	_add_quiet_button(themed, ICON_BUTTON, ICON_PAD_X, ICON_PAD_X, ICON_PAD_Y, Color(RAISED, 0.0))
	themed.set_color("font_disabled_color", ICON_BUTTON, spent_text())
	for item: String in ["icon_normal_color", "icon_hover_color", "icon_pressed_color", "icon_hover_pressed_color"]:
		themed.set_color(item, ICON_BUTTON, TEXT)
	themed.set_color("icon_focus_color", ICON_BUTTON, focus_text())
	themed.set_color("icon_disabled_color", ICON_BUTTON, spent_text())

	themed.set_type_variation(PICKER_BUTTON, "Button")
	_add_quiet_button(themed, PICKER_BUTTON, PICKER_PAD_LEFT, PICKER_PAD_RIGHT, PICKER_PAD_Y, disabled_fill())
	themed.set_color("icon_normal_color", PICKER_BUTTON, muted())
	for item: String in ["icon_hover_color", "icon_pressed_color", "icon_hover_pressed_color"]:
		themed.set_color(item, PICKER_BUTTON, TEXT)
	themed.set_color("icon_focus_color", PICKER_BUTTON, focus_text())
	themed.set_color("icon_disabled_color", PICKER_BUTTON, disabled_text())
	themed.set_constant("h_separation", PICKER_BUTTON, UiScale.gap(4))
	themed.set_constant("icon_max_width", PICKER_BUTTON, UiScale.gap(16))


## The strip shows in every state, disabled included, so a locked grid still shows the choice.
static func _add_tiles(themed: Theme) -> void:
	var plain := {"normal": card(), "hover": RAISED.darkened(0.25), "pressed": RAISED,
		"hover_pressed": RAISED, "disabled": card()}
	themed.set_type_variation(TILE, "Button")
	for state: String in plain:
		var tile := flat(plain[state] as Color, CORNER)
		pad(tile, TILE_PAD, TILE_PAD)
		themed.set_stylebox(state, TILE, tile)
	for variation: StringName in [TILE_CHOSEN, TILE_CURRENT]:
		themed.set_type_variation(variation, "Button")
		var strip := tone_color(tile_status_tone(variation))
		for state: String in ["normal", "disabled"]:
			themed.set_stylebox(state, variation, marked_box(RAISED, TILE_PAD, TILE_PAD, strip))
		for state: String in ["hover", "pressed", "hover_pressed"]:
			themed.set_stylebox(state, variation, marked_box(pressed_fill(), TILE_PAD, TILE_PAD, strip))
	for variation: StringName in [TILE, TILE_CHOSEN, TILE_CURRENT]:
		themed.set_stylebox("focus", variation, _focus_wash())


static func _add_tools(themed: Theme) -> void:
	themed.set_type_variation(TOOL_BUTTON, "Button")
	_add_quiet_button(themed, TOOL_BUTTON, TOOL_PAD_X, TOOL_PAD_X, TOOL_PAD_Y, disabled_fill())
	_mark_held(themed, TOOL_BUTTON, TOOL_PAD_X, TOOL_PAD_Y)

	themed.set_type_variation(READOUT_PANEL, "PanelContainer")
	var plate := flat(Color(backdrop(), READOUT_OPACITY), FIELD_CORNER)
	pad(plate, READOUT_PAD_X, READOUT_PAD_Y)
	themed.set_stylebox("panel", READOUT_PANEL, plate)

	# The frame keeps the engine's expand margins, which make room for the title bar.
	themed.set_type_variation(DIALOG, "AcceptDialog")
	var body := flat(PANEL, 0)
	pad(body, DIALOG_PAD, DIALOG_PAD)
	themed.set_stylebox("panel", DIALOG, body)
	var engine_frame := ThemeDB.get_default_theme().get_stylebox("embedded_border", "Window") as StyleBoxFlat
	var frame := flat(PANEL, CORNER)
	if engine_frame != null:
		for side: Side in [SIDE_LEFT, SIDE_TOP, SIDE_RIGHT, SIDE_BOTTOM]:
			frame.set_expand_margin(side, engine_frame.get_expand_margin(side))
	for item: String in ["embedded_border", "embedded_unfocused_border"]:
		themed.set_stylebox(item, DIALOG, frame)
	themed.set_color("title_color", DIALOG, TEXT)


## Every state gets the same padding (G6), in base units.
static func _add_quiet_button(themed: Theme, type: StringName, left: float, right: float, vertical: float,
		disabled: Color) -> void:
	var fills := {"normal": RAISED, "hover": HOVER, "pressed": pressed_fill(), "hover_pressed": pressed_fill(),
		"disabled": disabled}
	for state: String in fills:
		var box := flat(fills[state] as Color, CORNER)
		box.content_margin_left = UiScale.space(left)
		box.content_margin_right = UiScale.space(right)
		box.content_margin_top = UiScale.space(vertical)
		box.content_margin_bottom = UiScale.space(vertical)
		themed.set_stylebox(state, type, box)
	themed.set_stylebox("focus", type, _focus_wash())


## A current-choice button held down shows the current tab's mark instead of the pressed fill.
static func _mark_held(themed: Theme, type: StringName, pad_x: float, pad_y: float) -> void:
	for state: String in ["pressed", "hover_pressed"]:
		themed.set_stylebox(state, type, marked_box(HOVER, pad_x, pad_y))


## No outline (G7). A new box each call.
static func _focus_wash(alpha: float = 0.30, tone: Color = ACCENT) -> StyleBoxFlat:
	return flat(Color(tone, alpha), CORNER)

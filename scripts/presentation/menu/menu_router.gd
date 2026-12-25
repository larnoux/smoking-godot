# SPDX-License-Identifier: GPL-2.0-or-later
extends Control
## Route open: and back by changing existing screens' visibility. Forward every other
## action as an intent.

const MenuManifest = preload("res://scripts/domain/menu/menu_manifest.gd")
const MenuRenderer = preload("res://scripts/presentation/menu/menu_renderer.gd")
const SettingsStore = preload("res://scripts/gameplay/settings/settings_store.gd")
const MenuAudio = preload("res://scripts/presentation/menu/menu_audio.gd")
const Parts = preload("res://scripts/presentation/menu/menu_parts.gd")

## An action the router does not handle. The host acts on it.
signal intent_requested(action: StringName)
signal screen_changed(screen_id: String)
## `back` with nothing to go back to: at the root, or on the first screen of a detour.
## The host decides what that means.
signal exit_requested

## The screen shown by `configure`, and the one `back` can never pop past.
var root_screen: String = ""

var _store: SettingsStore = null
var _skin: RefCounted = null
var _screens: Dictionary = {}
## screen id -> the ScrollContainer holding it.
var _frames: Dictionary = {}
## screen id -> the renderer, or the body a host adopted.
var _bodies: Dictionary = {}
var _panelled: Dictionary = {}
## Pages whose frame draws the page surface.
var _surfaced: Dictionary = {}
## Screen ids, oldest first. The last is what is visible.
var _stack: Array[String] = []
## The stack a detour set aside. Empty when no detour is open.
var _set_aside: Array[String] = []
## Family name -> its screen ids, in tab order.
var _families: Dictionary = {}
## Null until `attach_audio`: the original's sounds are restricted assets the clean skin
## may not name, so menus are silent unless a pack is supplied.
var _audio: MenuAudio = null


## Builds every declared screen and shows `first_screen`. Returns "" or why not.
## `supplied` screens are declared but left for the host to `adopt`. `renderers` maps a
## screen id to a script extending `menu_renderer.gd`; all are checked before any build.
func configure(manifest_by_id: Dictionary, store: SettingsStore, skin: RefCounted,
		first_screen: String, supplied: Array[String] = [], renderers: Dictionary = {}) -> String:
	if not manifest_by_id.has(first_screen):
		return "no such screen: " + first_screen
	if supplied.has(first_screen):
		return "the root screen cannot be supplied by the host: " + first_screen
	var made: Dictionary = {}
	var refused := _instantiate_renderers(manifest_by_id, supplied, renderers, made)
	if not refused.is_empty():
		for instance: Variant in made.values():
			(instance as Node).free()
		return refused
	_store = store
	_skin = skin
	root_screen = first_screen
	mouse_filter = Control.MOUSE_FILTER_PASS

	# Families before building: a screen with a tab strip must be told it fills the window
	# before `build`. Frames last: they ask each built screen whether it fills.
	_families = _families_of(manifest_by_id)
	for id: Variant in manifest_by_id:
		if supplied.has(str(id)):
			continue
		var declared: MenuManifest.Screen = manifest_by_id[id]
		var renderer: MenuRenderer = made.get(str(id), null)
		if renderer == null:
			renderer = MenuRenderer.new()
		if _has_strip(declared.id):
			renderer.set_fills_window(true)
		renderer.build(declared, store, skin)
		renderer.action_requested.connect(_on_action)
		_screens[str(id)] = renderer

	_wire_tabs(manifest_by_id, supplied)
	for id: Variant in _screens:
		_frame(str(id), _screens[id] as MenuRenderer)

	# Every screen refreshes on any change, so a hidden `visible_when` row is right on arrival.
	store.changed.connect(_on_value_changed)

	_stack = [first_screen]
	_show_only(first_screen)
	return ""


## Fills `made` (screen id -> MenuRenderer). On a refusal `made` holds the instances made
## so far, for the caller to free.
func _instantiate_renderers(manifest_by_id: Dictionary, supplied: Array[String],
		renderers: Dictionary, made: Dictionary) -> String:
	for id: Variant in renderers:
		var screen_id := str(id)
		if not manifest_by_id.has(screen_id):
			return "renderer supplied for an unknown screen: " + screen_id
		if supplied.has(screen_id):
			return "renderer supplied for a screen the host supplies: " + screen_id
		var value: Variant = renderers[id]
		var script: Script = value as Script if value is Script else null
		var instance: Object = null if script == null or not script.can_instantiate() else script.new()
		if not (instance is MenuRenderer):
			if instance is Node:
				(instance as Node).free()
			return "renderer for %s is not a menu renderer" % screen_id
		made[screen_id] = instance
	return ""


## Gives every built screen in a family the strip of its siblings. The grouping follows
## the original's `setup_menu` tab bar. An adopted screen gets no strip.
func _wire_tabs(manifest_by_id: Dictionary, supplied: Array[String]) -> void:
	var labels: Dictionary = {}
	for id: Variant in manifest_by_id:
		var declared: MenuManifest.Screen = manifest_by_id[id]
		labels[declared.id] = declared.title
	for group: Variant in _families:
		var tabs: Array[Dictionary] = []
		for member: String in _families[group] as Array[String]:
			tabs.append({"id": member, "label": str(labels[member])})
		for member: String in _families[group] as Array[String]:
			if supplied.has(member) or not _screens.has(member):
				continue
			(_screens[member] as MenuRenderer).set_tabs(tabs, member)


## Family name -> its screen ids in manifest order. Adopted screens are members too.
static func _families_of(manifest_by_id: Dictionary) -> Dictionary:
	var found: Dictionary = {}
	for id: Variant in manifest_by_id:
		var declared: MenuManifest.Screen = manifest_by_id[id]
		if declared.group.is_empty():
			continue
		var family_ids: Array[String] = found.get(declared.group, [] as Array[String])
		family_ids.append(declared.id)
		found[declared.group] = family_ids
	return found


## A screen with a strip fills the window, so the strip stays put whichever tab is open.
func _has_strip(screen_id: String) -> bool:
	var group := _group_of(screen_id)
	return not group.is_empty() and (_families[group] as Array[String]).size() >= 2


## In tab order; empty for a family nothing declares.
func family(group: String) -> Array[String]:
	return (_families.get(group, [] as Array[String]) as Array[String]).duplicate()


func families() -> Array[String]:
	var names: Array[String] = []
	for group: Variant in _families:
		names.append(str(group))
	return names


## Makes a Control the host built into a screen: same frame, scrolling, visibility and Esc.
## The host keeps it: the router never refreshes, focuses or re-emits for it. Returns "" on success.
func adopt(screen_id: String, body: Control) -> String:
	if screen_id.is_empty() or body == null:
		return "adopt needs a screen id and a body"
	if _frames.has(screen_id):
		return "already a screen: " + screen_id
	_frame(screen_id, body)
	return ""


func is_adopted(screen_id: String) -> bool:
	return _frames.has(screen_id) and not _screens.has(screen_id)


## The hidden-by-default frame every screen gets. Its kind (art, fills, page, small menu)
## follows from how the screen was laid out, never from its id.
func _frame(screen_id: String, body: Control) -> void:
	var frame := ScrollContainer.new()
	frame.name = "Scroll_" + screen_id
	frame.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	frame.follow_focus = true
	frame.visible = false
	frame.set_anchors_preset(Control.PRESET_FULL_RECT)
	# Clear space here, not in the renderer, so an adopted screen gets it too.
	var margin := MarginContainer.new()
	margin.name = "Margin_" + screen_id
	var composed: bool = _composes(screen_id)
	# A filling screen scrolls its own body; scrolling the frame would carry the tabs away.
	var fills: bool = not composed and _fills(body)
	var page: bool = not composed and not fills and _lays_out_page(body)
	var panelled: bool = not composed and not fills and not page and _is_small_menu(body)
	if composed or fills or panelled or page:
		margin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		margin.size_flags_vertical = Control.SIZE_EXPAND_FILL
	# So the frame's focus box, scroll bars, panel and an adopted body wear the renderer's look.
	# Art keeps the theme of what is above it.
	if not composed and (panelled or body is MenuRenderer) and _skin != null and _skin.has_method("theme"):
		frame.theme = _skin.theme()
	if panelled:
		Parts.backdrop(frame)
		_panelled[screen_id] = true
	elif fills or page:
		Parts.page_surface(frame)
		_surfaced[screen_id] = true
	if composed or fills:
		frame.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
		frame.follow_focus = false
		# A ScrollContainer gives a non-expanding child its minimum size, which for a canvas
		# that scales to its holder is 0x0: without these the artwork vanishes.
		body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var clear: int = 0
	if not composed and _skin != null and _skin.has_method("screen_margin"):
		clear = _skin.screen_margin()
	elif not composed:
		clear = 16
	for side: String in ["margin_left", "margin_right", "margin_top", "margin_bottom"]:
		margin.add_theme_constant_override(side, clear)
	if fills or page:
		frame.resized.connect(_cap_width.bind(frame, margin, clear))
	margin.add_child(Parts.centred_panel(body) if panelled else body)
	frame.add_child(margin)
	add_child(frame)
	_frames[screen_id] = frame
	_bodies[screen_id] = body


## A renderer drawn as one column, or any adopted body.
static func _is_small_menu(body: Control) -> bool:
	if body is MenuRenderer:
		return (body as MenuRenderer).drawn_as_column()
	return true


func is_panelled(screen_id: String) -> bool:
	return _panelled.has(screen_id)


## Caps a filling page at the skin's `fill_width()`, centred, so a wide window does not put
## the Back button far from the rows. Writes the margins only when they change.
func _cap_width(frame: ScrollContainer, margin: MarginContainer, clear: int) -> void:
	var widest: float = _skin.fill_width() if _skin != null and _skin.has_method("fill_width") else INF
	var side: int = clear
	if widest < frame.size.x:
		side = maxi(clear, int(floor((frame.size.x - widest) / 2.0)))
	for edge: String in ["margin_left", "margin_right"]:
		if margin.get_theme_constant(edge) != side:
			margin.add_theme_constant_override(edge, side)


func _composes(screen_id: String) -> bool:
	return _skin != null and _skin.has_method("composes") and _skin.composes(screen_id)


static func _fills(body: Control) -> bool:
	return body is MenuRenderer and (body as MenuRenderer).fills_window()


static func _lays_out_page(body: Control) -> bool:
	return body is MenuRenderer and (body as MenuRenderer).lays_out_page()


## `pack` is `menu_audio.gd`'s table. Call after `configure`, or never.
func attach_audio(pack: Dictionary) -> MenuAudio:
	if _audio == null:
		_audio = MenuAudio.new()
		add_child(_audio)
	_audio.configure(pack)
	# Only when the pack names one, so the default stays as quiet as the original.
	if not str(pack.get("focus", "")).is_empty():
		for id: Variant in _screens:
			(_screens[id] as MenuRenderer).connect_focus(_audio.play_focus)
	return _audio


func audio() -> MenuAudio:
	return _audio


func current_screen() -> String:
	return "" if _stack.is_empty() else _stack[_stack.size() - 1]


func renderer_for(screen_id: String) -> MenuRenderer:
	return _screens.get(screen_id, null)


## Visibility is toggled on the frame, not the renderer: ask a renderer `is_visible_in_tree()`.
func frame_for(screen_id: String) -> ScrollContainer:
	return _frames.get(screen_id, null)


func stack() -> Array[String]:
	return _stack.duplicate()


## Pushes a screen; re-opening the one showing does nothing. Within one family it replaces
## the top instead, because sideways is not deeper: Back leaves the family, not the tab.
func open(screen_id: String) -> void:
	if not _frames.has(screen_id) or screen_id == current_screen():
		return
	if _sideways(current_screen(), screen_id) and not _stack.is_empty():
		_stack[_stack.size() - 1] = screen_id
	else:
		_stack.append(screen_id)
	_show_only(screen_id)


func _sideways(from_id: String, to_id: String) -> bool:
	var group := _group_of(from_id)
	return not group.is_empty() and group == _group_of(to_id)


## Read from `_families`, the table the strip is drawn from, so the two cannot drift.
func _group_of(screen_id: String) -> String:
	for group: Variant in _families:
		if (_families[group] as Array[String]).has(screen_id):
			return str(group)
	return ""


## Pops one screen, or at the root emits `exit_requested`.
func back() -> void:
	if _stack.size() <= 1:
		exit_requested.emit()
		return
	_stack.resize(_stack.size() - 1)
	_show_only(current_screen())


## Back to the graph's root, dropping any open detour.
func reset() -> void:
	_set_aside = []
	_stack = [root_screen]
	_show_only(root_screen)


## Sets the stack aside and starts a fresh one at `screen_id`. Called while a detour is
## open, it restarts from `screen_id` and keeps the stack first set aside.
func begin_detour(screen_id: String) -> void:
	if not _frames.has(screen_id):
		return
	if not in_detour():
		_set_aside = _stack.duplicate()
	_stack = [screen_id]
	_show_only(screen_id)


func in_detour() -> bool:
	return not _set_aside.is_empty()


## Restores the set-aside stack and its visible frame. Emits no `screen_changed` and focuses
## nothing: the host is about to show something of its own.
func end_detour() -> void:
	if not in_detour():
		return
	_stack = _set_aside
	_set_aside = []
	_show_frame(current_screen())


func _on_action(action: StringName) -> void:
	# Keyed on the screen the action came from, not the one it opens, as in the original.
	if _audio != null:
		_audio.play_click(current_screen())
	var text := String(action)
	if text == "back":
		back()
		return
	if text.begins_with(MenuManifest.OPEN_PREFIX):
		open(text.substr(MenuManifest.OPEN_PREFIX.length()))
		return
	intent_requested.emit(action)


func _on_value_changed(_id: String, _value: Variant) -> void:
	# A refresh writes only what differs, so hidden screens cost a comparison per row.
	for id: Variant in _screens:
		(_screens[id] as MenuRenderer).refresh()


## A bare Control has no size; a CenterContainer would centre a zero-sized node and the
## screens would spill off the corner.
func _get_minimum_size() -> Vector2:
	# A centred child gets exactly what it asks for, so every kind of screen but a plain
	# scrolled one asks for the whole viewport (see the design doc).
	var body := _body(current_screen())
	if _composes(current_screen()) or _fills(body) or _lays_out_page(body) or is_panelled(current_screen()):
		return get_viewport_rect().size
	var frame: ScrollContainer = _frames.get(current_screen(), null)
	var shown: Control = null if frame == null or frame.get_child_count() == 0 else frame.get_child(0) as Control
	if shown == null:
		return Vector2.ZERO
	# The frame's MarginContainer, not the screen, so the clear space is counted.
	var wanted := shown.get_combined_minimum_size()
	# Capped so a tall screen scrolls instead of pushing the menu off the window.
	var cap := get_viewport_rect().size
	if cap.y <= 0.0:
		return wanted
	return Vector2(wanted.x, minf(wanted.y, cap.y))


func _show_only(screen_id: String) -> void:
	_show_frame(screen_id)
	var shown: MenuRenderer = _screens.get(screen_id, null)
	if shown != null:
		shown.refresh()
		_focus_first_row(shown, screen_id)
	screen_changed.emit(screen_id)


## Makes one screen's frame the only visible one. In a detour a page's surface is hidden
## with `self_modulate`, which affects the frame's own drawing and nothing it holds.
func _show_frame(screen_id: String) -> void:
	var surface := Color.TRANSPARENT if in_detour() else Color.WHITE
	for id: Variant in _frames:
		var frame := _frames[id] as Control
		frame.visible = str(id) == screen_id
		if _surfaced.has(id) and frame.self_modulate != surface:
			frame.self_modulate = surface
	# Screens differ in height, so the container holding this router has to be told.
	update_minimum_size()


func _body(screen_id: String) -> Control:
	return _bodies.get(screen_id, null)


func body_for(screen_id: String) -> Control:
	return _body(screen_id)


## Outside a tree this waits for `_ready`. Art is left unfocused: a focused row lights up,
## which the original does not do on open; the first Tab still reaches it.
func _focus_first_row(shown: MenuRenderer, screen_id: String) -> void:
	if not is_inside_tree():
		return
	if _composes(screen_id):
		return
	var focus := shown.first_focusable()
	if focus != null and focus.is_inside_tree():
		focus.grab_focus()


func _ready() -> void:
	var shown: MenuRenderer = _screens.get(current_screen(), null)
	if shown != null:
		_focus_first_row(shown, current_screen())


## Esc goes back, through `ui_cancel` so it stays rebindable. Do not declare `ui_*` in
## `[input]`: that replaces Godot's whole event list, joypad events included.
func _unhandled_input(event: InputEvent) -> void:
	if not visible or _stack.is_empty():
		return
	if event.is_action_pressed("ui_cancel"):
		back()
		get_viewport().set_input_as_handled()

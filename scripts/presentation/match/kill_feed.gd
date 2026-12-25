# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed SG1.1 633725a: cg_event.c CG_Obituary; cg_draw.c:761-847;
# bg_public.h MAX_DEATH_MESSAGES=4. Native UI adaptation, not pixel parity.
extends VBoxContainer
const UiScale = preload("res://scripts/presentation/ui/ui_scale.gd")
const ContentImage = preload("res://scripts/adapters/content/content_image.gd")
const LIFETIME_MS := 5000
const MAX_MESSAGES := 4
## cg_draw.c:768 MESSICON: the icon is this tall and MESSICON * xyrelation wide.
const ICON_HEIGHT := 28.0
const ICON_DIR := "res://assets/_restricted_upstream/sg_pak0/hud/weapons/"
const DeathRecord = preload("res://scripts/domain/death/death_record.gd")
## The death's DeathRecord causes the original never feeds: a suicide, a fall and
## water return before the feed (cg_event.c:417-420, 548-585), and a world death
## has no attacker. Not CAUSE_HURT: the session gives it to a dynamite blast and a
## molotov's fire, which the original feeds as MOD_DYNAMITE / MOD_MOLOTOV; a
## trigger_hurt death carries no killer and no weapon and is refused below anyway.
const NO_ROW_CAUSES := [DeathRecord.CAUSE_SUICIDE, DeathRecord.CAUSE_FALL, DeathRecord.CAUSE_DROWN, DeathRecord.CAUSE_WORLD]
const TEAM_KILL_COLOR := Color(1.0, 0.25, 0.25)
const ItemIcons = preload("res://scripts/presentation/hud/weapon_item_icons.gd")
const WeaponCatalogue = preload("res://scripts/adapters/weapons/weapon_catalogue.gd")
## wp_* -> [bg_itemlist icon (bg_misc.c:1709-1944), xyrelation (the number after
## it)]. The weapon's bg_weaponlist name (bg_misc.c:255-1549) is the registry's
## `display_name` (`weapon_name`).
const WEAPONS: Dictionary = ItemIcons.BY_WEAPON
static var _icons: Dictionary = {}
var _entries: Array[Dictionary] = []

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE

## The icon of a wp_* id, cached with its misses; null when the weapon has none or the content
## does not carry the image (the original then drops the row, cg_draw.c:788-791). Decoded with
## the importer's `fix_alpha_border=true`, so the pixels match the imported texture.
static func icon_for(weapon_id: String) -> Texture2D:
	if not WEAPONS.has(weapon_id):
		return null
	if not _icons.has(weapon_id):
		var path: String = ICON_DIR + str(WEAPONS[weapon_id][0]) + ".tga"
		_icons[weapon_id] = ContentImage.load_texture(path, true)
	return _icons[weapon_id]

## The bg_weaponlist name; "" for a weapon the registry does not declare.
static func weapon_name(weapon_id: String) -> String:
	var entry := WeaponCatalogue.entry_for(weapon_id)
	return "" if entry == null else entry.display_name

## Whether a death event earns a row: a player killing ANOTHER player with a
## weapon (cg_event.c:417-420, 548-585).
static func is_feed_kill(event: Dictionary) -> bool:
	var killer: String = str(event.get("killer_id", event.get("actor_id", "")))
	if killer.is_empty() or killer == str(event.get("victim_id", "")):
		return false
	var cause: Variant = event.get("cause")
	if cause is int and NO_ROW_CAUSES.has(int(cause)):
		return false
	return icon_for(str(event.get("weapon_id", ""))) != null

## A row for the death `event`, with the names as they are read now: the caller
## resolves them when the event arrives, so a later leaver cannot rename it.
## `event.team_kill` marks the attacker red (a deliberate addition; the original
## only prints "teamkilled" to the console, cg_event.c:577).
func add_kill(event: Dictionary, victim_name: String, killer_name: String) -> void:
	if not is_feed_kill(event):
		return
	var weapon_id: String = str(event.weapon_id)
	var team_kill: bool = bool(event.get("team_kill", false))
	var row := HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_END
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var attacker := _text(killer_name)
	if team_kill:
		attacker.add_theme_color_override("font_color", TEAM_KILL_COLOR)
	row.add_child(attacker)
	var picture := TextureRect.new()
	picture.texture = icon_for(weapon_id)
	picture.custom_minimum_size = Vector2(UiScale.space(ICON_HEIGHT * int(WEAPONS[weapon_id][1])), UiScale.space(ICON_HEIGHT))
	picture.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	picture.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	picture.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(picture)
	row.add_child(_text(victim_name))
	_push(row, "%s %s %s with %s." % [killer_name, "teamkilled" if team_kill else "killed", victim_name, weapon_name(weapon_id)])

## A line of text in the feed's place and lifetime, as the original prints
## "entered the game" and "disconnected" among the obituaries.
func add_notice(actor_name: String, what: String) -> void:
	var description: String = "%s %s" % [actor_name, what]
	var row := HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_END
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(_text(description))
	_push(row, description)

func _push(row: HBoxContainer, description: String) -> void:
	add_child(row)
	move_child(row, 0)
	_entries.push_front({"row": row, "remaining_ms": LIFETIME_MS, "text": description})
	while _entries.size() > MAX_MESSAGES:
		_remove(_entries.size() - 1)

## Each row's icon texture and size and its attacker's colour, for tests.
func get_rows() -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	for entry: Dictionary in _entries:
		var row: HBoxContainer = entry.row
		var row_info: Dictionary = {"text": entry.text, "icon": null, "icon_size": Vector2.ZERO, "attacker_color": Color.WHITE}
		for child: Node in row.get_children():
			if child is TextureRect:
				row_info.icon = child.texture
				row_info.icon_size = child.custom_minimum_size
		if row.get_child_count() == 3:
			row_info.attacker_color = (row.get_child(0) as Label).get_theme_color("font_color")
		rows.append(row_info)
	return rows

func advance_visual(elapsed_ms: int) -> void:
	for index: int in range(_entries.size() - 1, -1, -1):
		_entries[index].remaining_ms -= maxi(0, elapsed_ms)
		if _entries[index].remaining_ms <= 0:
			_remove(index)

func reset_feed() -> void:
	while not _entries.is_empty():
		_remove(0)

func get_messages() -> Array[String]:
	var messages: Array[String] = []
	for entry: Dictionary in _entries:
		messages.append(str(entry.text))
	return messages

func _remove(index: int) -> void:
	var row: Node = _entries[index].row
	_entries.remove_at(index)
	remove_child(row)
	row.queue_free()

func _text(value: String) -> Label:
	var label := Label.new()
	label.text = value
	label.add_theme_font_size_override("font_size", UiScale.font(18))
	label.add_theme_color_override("font_shadow_color", Color.BLACK)
	label.add_theme_constant_override("shadow_offset_x", 1)
	label.add_theme_constant_override("shadow_offset_y", 1)
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return label

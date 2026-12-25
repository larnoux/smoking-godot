# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Parse screens and rows using menuDef and itemDef. Reject settings registry
## mismatches at load time so invalid rows cannot appear blank.

const SettingsRegistry = preload("res://scripts/domain/settings/settings_registry.gd")

const PATH := "res://scripts/domain/menu/data/screens.json"
const SCHEMA_VERSION := 1

const KINDS: Array[String] = ["control", "action", "list", "text", "separator"]

## `{"kind": "include", "id", "set", "prefix", "omit"}`. Before any Screen is built, it is replaced
## by the rows of a `row_sets` set, the prefix completing their settings. It is not in `KINDS`
## because no renderer is ever handed one.
const INCLUDE_KIND := "include"

const SOURCES: Array[String] = ["maps", "bots", "demos", "servers", "addresses"]

## The original's `itemDef` types; `auto` takes the setting type's natural widget.
const WIDGETS: Array[String] = ["auto", "checkbox", "slider", "cycle", "dropdown", "editfield", "keybind"]

## A slider on a string is caught as a declaration error before a renderer ever meets it.
const WIDGETS_FOR_TYPE := {
	"bool": ["checkbox", "cycle"],
	"int": ["slider", "editfield", "cycle"],
	"float": ["slider", "editfield"],
	"enum": ["cycle", "dropdown"],
	"string": ["editfield"],
	"bind": ["keybind"],
}

## The first in `WIDGETS_FOR_TYPE`, the one the original uses for that type.
static func default_widget_for(setting_type: String) -> String:
	if not WIDGETS_FOR_TYPE.has(setting_type):
		return ""
	return str((WIDGETS_FOR_TYPE[setting_type] as Array)[0])


## The foot is a fixed-height bar that holds buttons and one line of text, cut at two lines.
const FOOT_KINDS: Array[String] = ["action", "text"]

## Anything else must be `open:<screen id>`.
const BARE_ACTIONS: Array[String] = ["back", "quit", "start_match", "apply", "revert",
	"defaults", "join_server", "host_server", "copy_address", "start_server",
	"stop_server"]
const OPEN_PREFIX := "open:"
## In order of precedence; `Screen.leave_row` takes the first it finds.
const LEAVE_ACTIONS: Array[String] = ["back", "quit"]


## The loader fills only the fields its `kind` uses.
class Row:
	extends RefCounted
	## Unique within its screen; the skin keys per-row art by screen id + row id.
	var id: String = ""
	var kind: String = ""
	## A `control` row without one inherits its setting's label.
	var label: String = ""
	var help: String = ""
	var short_help: String = ""
	var compact_label: String = ""
	## `control`: already checked against the registry.
	var setting: String = ""
	var widget: String = ""
	## The renderer emits it and the router turns it into an intent; the renderer never acts.
	var action: String = ""
	## `open:<screen>` only: already checked to exist.
	var opens: String = ""
	## `list`: one of `SOURCES`.
	var source: String = ""
	## `text`: the row is silent and takes no space until the host's `set_row_text`. It is declared
	## so that a row that merely forgot its words is still reported.
	var starts_empty: bool = false
	## `action` and `list`: the row is drawn disabled with this sentence under it, for what the game
	## does not offer *yet*. Something it offers and refuses goes through `set_row_enabled` instead.
	var unavailable: String = ""
	## `list`: also show the chosen entry's picture and blurb, as the original's list screens do.
	var preview: bool = false
	## The original's `cvarTest` / `hideCvar`, `{"setting", "values"}` each, all must hold.
	var conditions: Array[Dictionary] = []
	## The first condition's, for a reader that knows there is one; "" and empty for none.
	var visible_setting: String = ""
	var visible_values: Array = []

	## A condition on a value nobody supplied holds, because hiding over a missing value would hide forever.
	func visible_for(values: Dictionary) -> bool:
		for condition: Dictionary in conditions:
			var setting: String = condition["setting"]
			if values.has(setting) and not (condition["values"] as Array).has(values[setting]):
				return false
		return true


## `group` is the original's tab grouping: one tab strip over every screen in it.
class Screen:
	extends RefCounted
	var id: String = ""
	var title: String = ""
	var subtitle: String = ""
	var group: String = ""
	var column_titles: Array[String] = []
	var rows: Array[Row] = []
	## The fixed bar's rows in bar order; every other row is the body.
	var foot: Array[String] = []
	## The main action, drawn at the bar's right end opposite `leave_row`; "" for none.
	var primary: String = ""

	func row_ids() -> Array[String]:
		var ids: Array[String] = []
		for row: Row in rows:
			ids.append(row.id)
		return ids

	func in_foot(row_id: String) -> bool:
		return foot.has(row_id)

	## `back`, else `quit` unless quitting is the screen's `primary`; "" for neither. Back
	## leaves even when it is the primary, as the quit confirmation's Stay does.
	func leave_row() -> String:
		for action: String in LEAVE_ACTIONS:
			for row: Row in rows:
				if row.kind == "action" and row.action == action and (row.id != primary or action == "back"):
					return row.id
		return ""


## `{"ok", "screens", "by_id", "errors"}`. `settings_by_id` is `settings_registry.parse()`'s
## `by_id`. It is required, so a caller without one gets every control row rejected by name.
## A bad row costs only that row.
static func parse(text: String, settings_by_id: Dictionary, source: String = PATH) -> Dictionary:
	var errors: Array[String] = []
	var screens: Array[Screen] = []
	var by_id: Dictionary = {}
	var result: Dictionary = {"ok": false, "screens": screens, "by_id": by_id, "errors": errors}

	# Not `JSON.parse_string`, which pushes an engine error of its own on malformed input.
	var json := JSON.new()
	if json.parse(text) != OK:
		errors.append("menu manifest is not JSON: %s line %d: %s"
			% [source, json.get_error_line(), json.get_error_message()])
		return result
	if not (json.data is Dictionary):
		errors.append("menu manifest is not a JSON object: " + source)
		return result
	var document: Dictionary = json.data as Dictionary
	if document.get("schema_version", null) != SCHEMA_VERSION:
		errors.append("unsupported menu manifest schema in %s: expected %d, found %s"
			% [source, SCHEMA_VERSION, str(document.get("schema_version", "nothing"))])
		return result
	if not (document.get("screens", null) is Array):
		errors.append("menu manifest has no `screens` array: " + source)
		return result
	var sets := _row_sets_from(document, source, errors)

	# Two passes: `open:` resolves once every screen id is known, so forward references work.
	var index := -1
	for raw: Variant in document["screens"] as Array:
		index += 1
		var where := "%s screens[%d]" % [source, index]
		if not (raw is Dictionary):
			errors.append(where + " is not an object")
			continue
		var screen := _screen_from(raw as Dictionary, where, settings_by_id, sets, errors)
		if screen == null:
			continue
		if by_id.has(screen.id):
			errors.append("%s repeats the screen id `%s`" % [where, screen.id])
			continue
		screens.append(screen)
		by_id[screen.id] = screen

	_resolve_actions(screens, by_id, source, errors)

	result["ok"] = not screens.is_empty()
	return result


## Drops every `action` row whose `open:` target is not a declared screen.
static func _resolve_actions(screens: Array[Screen], by_id: Dictionary, source: String,
		errors: Array[String]) -> void:
	for screen: Screen in screens:
		var kept: Array[Row] = []
		for row: Row in screen.rows:
			if row.opens.is_empty() or by_id.has(row.opens):
				kept.append(row)
				continue
			errors.append("%s screen `%s` row `%s` opens unknown screen `%s`"
				% [source, screen.id, row.id, row.opens])
			# The error above names the row once; a foot left naming it would name it again.
			screen.foot.erase(row.id)
			if screen.primary == row.id:
				screen.primary = ""
		screen.rows = kept


## `{name: {"rows", "where"}}`. Set rows are checked where a screen includes them, because a set
## row's setting is only half a name until a prefix completes it. Sets do not nest.
static func _row_sets_from(document: Dictionary, source: String, errors: Array[String]) -> Dictionary:
	var sets: Dictionary = {}
	if not document.has("row_sets"):
		return sets
	if not (document["row_sets"] is Dictionary):
		errors.append("menu manifest `row_sets` is not an object: " + source)
		return sets
	var declared: Dictionary = document["row_sets"] as Dictionary
	for key: Variant in declared:
		var set_where := "%s row_sets.%s" % [source, str(key)]
		var raw: Variant = declared[key]
		if not (raw is Dictionary) or not ((raw as Dictionary).get("rows", null) is Array):
			errors.append(set_where + " has no `rows` array")
			continue
		var rows: Array = (raw as Dictionary)["rows"] as Array
		var index := -1
		for entry: Variant in rows:
			index += 1
			if _is_include(entry):
				errors.append("%s rows[%d] is an include inside a set: sets do not nest" % [set_where, index])
		sets[str(key)] = {"rows": rows, "where": set_where}
	return sets


static func _is_include(entry: Variant) -> bool:
	return entry is Dictionary and str((entry as Dictionary).get("kind", "")) == INCLUDE_KIND


static func _screen_from(raw: Dictionary, where: String, settings_by_id: Dictionary,
		sets: Dictionary, errors: Array[String]) -> Screen:
	var screen := Screen.new()
	screen.id = str(raw.get("id", ""))
	if screen.id.is_empty():
		errors.append(where + " has no id")
		return null
	screen.title = str(raw.get("title", ""))
	if screen.title.is_empty():
		errors.append("%s (`%s`) has no title" % [where, screen.id])
		return null
	screen.subtitle = str(raw.get("subtitle", ""))
	screen.group = str(raw.get("group", ""))
	if raw.has("column_titles"):
		var titles: Variant = raw["column_titles"]
		if not titles is Array or titles.size() != 2:
			errors.append(where + " needs two column_titles")
			return null
		for heading: Variant in titles:
			if not heading is String or heading.strip_edges().is_empty():
				errors.append(where + " has an invalid heading in column_titles")
				return null
			screen.column_titles.append(heading)
	if not (raw.get("rows", null) is Array):
		errors.append("%s (`%s`) has no `rows` array" % [where, screen.id])
		return null

	var seen: Dictionary = {}
	var index := -1
	for entry: Variant in raw["rows"] as Array:
		index += 1
		var row_where := "%s (`%s`) rows[%d]" % [where, screen.id, index]
		if not (entry is Dictionary):
			errors.append(row_where + " is not an object")
			continue
		if _is_include(entry):
			var include_id := str((entry as Dictionary).get("id", ""))
			# The include's id is taken too, though it never reaches the Screen.
			if not include_id.is_empty() and seen.has(include_id):
				errors.append("%s repeats the row id `%s`" % [row_where, include_id])
				continue
			seen[include_id] = true
			for included: Row in _expand_include(entry as Dictionary, row_where, screen.id, sets,
					settings_by_id, errors):
				if seen.has(included.id):
					errors.append("%s include `%s` repeats the row id `%s`, which the screen already has"
						% [row_where, include_id, included.id])
					continue
				seen[included.id] = true
				screen.rows.append(included)
			continue
		var row := _row_from(entry as Dictionary, row_where, settings_by_id, errors)
		if row == null:
			continue
		if seen.has(row.id):
			errors.append("%s repeats the row id `%s`" % [row_where, row.id])
			continue
		seen[row.id] = true
		screen.rows.append(row)
	# A screen with no usable rows is reported but kept; it is no reason to discard the file.
	if screen.rows.is_empty():
		errors.append("%s (`%s`) has no usable rows" % [where, screen.id])
	_read_foot(raw, screen, where, errors)
	_read_primary(raw, screen, where, errors)
	return screen


## The primary is an action row. On a screen with a foot it is in the foot and is not the way back,
## which the bar draws at its other end. A bad value leaves the screen without a primary.
static func _read_primary(raw: Dictionary, screen: Screen, where: String, errors: Array[String]) -> void:
	if not raw.has("primary"):
		return
	var named := "%s (`%s`) primary" % [where, screen.id]
	var row_id := str(raw["primary"])
	var found: Row = null
	for row: Row in screen.rows:
		if row.id == row_id:
			found = row
	if not (raw["primary"] is String) or found == null:
		errors.append("%s names `%s`, which is not a row of this screen" % [named, row_id])
		return
	if found.kind != "action":
		errors.append("%s names `%s`, a `%s` row; only an action row can be a screen's primary action"
			% [named, row_id, found.kind])
		return
	if found.action == "back" and not screen.foot.is_empty():
		errors.append("%s names `%s`, the way back; a bar draws that at its other end" % [named, row_id])
		return
	if not screen.foot.is_empty() and not screen.in_foot(row_id):
		errors.append("%s names `%s`, which is not in the screen's foot" % [named, row_id])
		return
	screen.primary = row_id


## Only a screen in a `group` has a foot. Any other screen is one column, and a foot there would
## be a declaration nothing draws. A bad entry leaves that row in the body.
static func _read_foot(raw: Dictionary, screen: Screen, where: String, errors: Array[String]) -> void:
	if not raw.has("foot"):
		return
	var named := "%s (`%s`) foot" % [where, screen.id]
	if not (raw["foot"] is Array):
		errors.append(named + " is not a list of row ids")
		return
	if screen.group.is_empty():
		errors.append("%s: only a screen in a `group` has a foot; this one is drawn as a single column" % named)
		return
	var kinds: Dictionary = {}
	for row: Row in screen.rows:
		kinds[row.id] = row.kind
	for entry: Variant in raw["foot"] as Array:
		var row_id := str(entry)
		if not (entry is String) or not kinds.has(row_id):
			errors.append("%s names `%s`, which is not a row of this screen" % [named, row_id])
			continue
		if not FOOT_KINDS.has(str(kinds[row_id])):
			errors.append("%s names `%s`, a `%s` row; a foot holds only %s rows"
				% [named, row_id, str(kinds[row_id]), " and ".join(FOOT_KINDS)])
			continue
		if screen.foot.has(row_id):
			errors.append("%s names `%s` twice" % [named, row_id])
			continue
		screen.foot.append(row_id)


## The set's rows in order, each read as it would be if written on the screen. A bad set row
## costs only that row.
static func _expand_include(raw: Dictionary, where: String, screen_id: String, sets: Dictionary,
		settings_by_id: Dictionary, errors: Array[String]) -> Array[Row]:
	var rows: Array[Row] = []
	var include_id := str(raw.get("id", ""))
	if include_id.is_empty():
		errors.append(where + " is an include with no id")
		return rows
	var named := "%s include `%s`" % [where, include_id]
	var set_key := str(raw.get("set", ""))
	if not sets.has(set_key):
		errors.append("%s names unknown row set `%s`" % [named, set_key])
		return rows
	var prefix := str(raw.get("prefix", ""))
	if prefix.is_empty():
		# Without a prefix every row binds a bare suffix and fails once per row without naming the cause.
		errors.append("%s has no prefix: set `%s` names its settings by suffix" % [named, set_key])
		return rows
	var set_rows: Array = (sets[set_key] as Dictionary)["rows"]
	var set_where := str((sets[set_key] as Dictionary)["where"])
	var in_set: Dictionary = {}
	for entry: Variant in set_rows:
		if entry is Dictionary:
			in_set[str((entry as Dictionary).get("id", ""))] = true
	if not (raw.get("omit", []) is Array):
		errors.append("%s has an `omit` that is not a list" % named)
		return rows
	var omitted: Dictionary = {}
	for omit: Variant in raw.get("omit", []) as Array:
		if not in_set.has(str(omit)):
			errors.append("%s omits `%s`, which set `%s` does not have" % [named, str(omit), set_key])
			continue
		omitted[str(omit)] = true

	var index := -1
	for entry: Variant in set_rows:
		index += 1
		var row_where := "%s from %s rows[%d]" % [named, set_where, index]
		if not (entry is Dictionary):
			errors.append(row_where + " is not an object")
			continue
		if _is_include(entry):
			# Named once already, by `_row_sets_from`.
			continue
		var declared: Dictionary = entry as Dictionary
		var row_id := str(declared.get("id", ""))
		if omitted.has(row_id):
			continue
		var resolved := _prefixed(declared, prefix)
		# This is reported here rather than by `_row_from`, because only here are the screen, the
		# include and the set row all known. The fix is in settings.json or this `omit`.
		var undeclared := ""
		for setting: String in _settings_named(resolved):
			if not settings_by_id.has(setting):
				undeclared = setting
				break
		if not undeclared.is_empty():
			errors.append("%s: screen `%s` include `%s` row `%s` resolves to undeclared setting `%s`; declare it or omit the row"
				% [row_where, screen_id, include_id, row_id, undeclared])
			continue
		var row := _row_from(resolved, row_where, settings_by_id, errors)
		if row != null:
			rows.append(row)
	return rows


## A copy with `setting` and the conditions' `setting` prefixed. An empty suffix stays empty,
## so `_row_from` reports "bound to no setting" rather than a bare prefix.
static func _prefixed(declared: Dictionary, prefix: String) -> Dictionary:
	var resolved: Dictionary = declared.duplicate(true)
	if not str(resolved.get("setting", "")).is_empty():
		resolved["setting"] = prefix + str(resolved["setting"])
	for condition: Dictionary in _conditions_of(resolved):
		if not str(condition.get("setting", "")).is_empty():
			condition["setting"] = prefix + str(condition["setting"])
	return resolved


static func _settings_named(raw: Dictionary) -> Array[String]:
	var named: Array[String] = []
	if not str(raw.get("setting", "")).is_empty():
		named.append(str(raw["setting"]))
	for condition: Dictionary in _conditions_of(raw):
		var condition_setting := str(condition.get("setting", ""))
		if not condition_setting.is_empty():
			named.append(condition_setting)
	return named


## `visible_when` as a list, whether it holds one object or many. These are the objects themselves,
## so `_prefixed` completes them in place. `_read_condition` names any entry that is not an object.
static func _conditions_of(raw: Dictionary) -> Array[Dictionary]:
	var found: Array[Dictionary] = []
	var declared: Variant = raw.get("visible_when", null)
	var listed: Array = [declared] if declared is Dictionary else (declared as Array if declared is Array else [])
	for condition: Variant in listed:
		if condition is Dictionary:
			found.append(condition as Dictionary)
	return found


static func _row_from(raw: Dictionary, where: String, settings_by_id: Dictionary,
		errors: Array[String]) -> Row:
	var row := Row.new()
	row.kind = str(raw.get("kind", ""))
	if not KINDS.has(row.kind):
		errors.append("%s has unknown kind `%s`" % [where, row.kind])
		return null
	row.id = str(raw.get("id", ""))
	if row.id.is_empty():
		errors.append(where + " has no id")
		return null
	row.label = str(raw.get("label", ""))
	row.help = str(raw.get("help", ""))

	match row.kind:
		"control":
			if not _read_control(raw, row, where, settings_by_id, errors):
				return null
		"action":
			if not _read_action(raw, row, where, errors):
				return null
		"list":
			row.source = str(raw.get("source", ""))
			if not SOURCES.has(row.source):
				errors.append("%s is a list bound to unknown source `%s`" % [where, row.source])
				return null
			if row.label.is_empty():
				errors.append("%s is a list with no label" % where)
				return null
			row.preview = bool(raw.get("preview", false))
		"text":
			if not raw.get("compact_label", "") is String:
				errors.append(where + " has non-text compact_label")
				return null
			row.compact_label = raw.get("compact_label", "")
			row.starts_empty = bool(raw.get("starts_empty", false))
			if row.label.is_empty() and not row.starts_empty:
				errors.append("%s is text with nothing to say" % where)
				return null
		"separator":
			pass

	row.unavailable = str(raw.get("unavailable", ""))
	if not row.unavailable.is_empty() and not ["action", "list"].has(row.kind):
		# A control that exists but is refused goes through `set_row_enabled`, which says something else.
		errors.append("%s is a `%s` row and cannot be declared unavailable" % [where, row.kind])
		return null

	if not _read_condition(raw, row, where, settings_by_id, errors):
		return null
	return row


static func _read_control(raw: Dictionary, row: Row, where: String, settings_by_id: Dictionary,
		errors: Array[String]) -> bool:
	row.setting = str(raw.get("setting", ""))
	if row.setting.is_empty():
		errors.append("%s is a control bound to no setting" % where)
		return false
	if not settings_by_id.has(row.setting):
		errors.append("%s is bound to undeclared setting `%s`" % [where, row.setting])
		return false
	var entry: SettingsRegistry.Entry = settings_by_id[row.setting]
	var setting_type := entry.type
	row.widget = str(raw.get("widget", "auto"))
	if not WIDGETS.has(row.widget):
		errors.append("%s asks for unknown widget `%s`" % [where, row.widget])
		return false
	if row.widget == "auto":
		row.widget = default_widget_for(setting_type)
		if row.widget.is_empty():
			errors.append("%s has no widget for setting type `%s`" % [where, setting_type])
			return false
	elif not (WIDGETS_FOR_TYPE.get(setting_type, []) as Array).has(row.widget):
		errors.append("%s asks for a `%s` on `%s`, which is %s"
			% [where, row.widget, row.setting, setting_type])
		return false
	if row.label.is_empty():
		row.label = entry.label
	if row.help.is_empty():
		row.help = entry.help
		row.short_help = entry.short_help
	return true


static func _read_action(raw: Dictionary, row: Row, where: String, errors: Array[String]) -> bool:
	row.action = str(raw.get("action", ""))
	if row.action.is_empty():
		# An unbuilt row needs no action. This reads `raw` because `row.unavailable` is not set yet.
		if not str(raw.get("unavailable", "")).is_empty():
			return not row.label.is_empty() or _no_label(where, errors)
		errors.append("%s is an action with no action" % where)
		return false
	if row.label.is_empty():
		errors.append("%s is an action with no label" % where)
		return false
	if row.action.begins_with(OPEN_PREFIX):
		row.opens = row.action.substr(OPEN_PREFIX.length())
		if row.opens.is_empty():
			errors.append("%s opens nothing" % where)
			return false
		# Checked against the declared screens in `_resolve_actions`.
		return true
	if not BARE_ACTIONS.has(row.action):
		errors.append("%s names unknown action `%s`" % [where, row.action])
		return false
	return true


static func _no_label(where: String, errors: Array[String]) -> bool:
	errors.append("%s is an action with no label" % where)
	return false


## Every compared value must be one its setting can hold, or the row would be invisible for a
## reason nothing reports.
static func _read_condition(raw: Dictionary, row: Row, where: String, settings_by_id: Dictionary,
		errors: Array[String]) -> bool:
	if not raw.has("visible_when"):
		return true
	var declared: Variant = raw["visible_when"]
	var listed: Array = [declared] if declared is Dictionary else (declared as Array if declared is Array else [])
	if listed.is_empty():
		errors.append("%s has a `visible_when` that is not an object or a list of them" % where)
		return false
	for item: Variant in listed:
		if not (item is Dictionary):
			errors.append("%s has a `visible_when` that is not an object or a list of them" % where)
			return false
		var condition := _condition_from(item as Dictionary, where, settings_by_id, errors)
		if condition.is_empty():
			return false
		row.conditions.append(condition)
	row.visible_setting = row.conditions[0]["setting"]
	row.visible_values = row.conditions[0]["values"]
	return true


## `{"setting", "values"}` with values coerced, or empty with the error recorded.
static func _condition_from(condition: Dictionary, where: String, settings_by_id: Dictionary,
		errors: Array[String]) -> Dictionary:
	var setting := str(condition.get("setting", ""))
	if not settings_by_id.has(setting):
		errors.append("%s is conditional on undeclared setting `%s`" % [where, setting])
		return {}
	if not (condition.get("values", null) is Array) or (condition["values"] as Array).is_empty():
		errors.append("%s is conditional on no values" % where)
		return {}
	var entry: SettingsRegistry.Entry = settings_by_id[setting]
	var values: Array = []
	for value: Variant in condition["values"] as Array:
		var problem := entry.value_error(value)
		if not problem.is_empty():
			errors.append("%s compares `%s` against a value it cannot hold: %s" % [where, setting, problem])
			return {}
		values.append(entry.coerce(value))
	return {"setting": setting, "values": values}

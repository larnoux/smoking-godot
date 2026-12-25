extends RefCounted
## The team modes' Tab table (`teamscore.menu`). Each list is in score order (`SortRanks`,
## g_main.c:1145-1241); on a tie the lower slot goes first, so a tied table does not shuffle.

const ContentImage = preload("res://scripts/adapters/content/content_image.gd")
const MatchReplica = preload("res://scripts/domain/participants/match_replica.gd")
const TeamState = preload("res://scripts/domain/modes/team_state.gd")
const UiScale = preload("res://scripts/presentation/ui/ui_scale.gd")
const MenuLook = preload("res://scripts/presentation/ui/menu_look.gd")
const MenuTable = preload("res://scripts/presentation/ui/menu_table.gd")

## `cgs.media.dead` (`cg_main.c:1354`, `trap_R_RegisterShaderNoMip("gfx/score/dead.tga")`): the icon
## `CG_FeederItemText` hands a team spectator's status cell (`cg_main.c:2642-2646`).
const DEAD_ICON_PATH: String = "res://assets/_restricted_upstream/sg_pak0/gfx/score/dead.tga"
## Without the pak, a dead player is still marked.
const DEAD_MARK_FALLBACK: String = "X"
const DEAD_MARK_SIZE: float = 20.0

## Off rebuilds every row on a refill: the control of a differential test.
var reuse_enabled: bool = true
var rows_built: int = 0

var _team_table: VBoxContainer
var _team_red_name: Label
var _team_blue_name: Label
var _team_tally: Label
var _team_red_list: VBoxContainer
var _team_blue_list: VBoxContainer
## Loaded on the first dead player; null when the pak is not on this machine.
var _dead_texture: Texture2D = null
var _dead_texture_tried: bool = false
## `(value: String, font_size: int, centered: bool) -> Label`
var _make_label: Callable


func _init(make_label: Callable) -> void:
	_make_label = make_label


## `dead` is `cg_main.c:2642-2643`'s test, `trueteam == TEAM_RED_SPECTATOR || TEAM_BLUE_SPECTATOR`.
## Names are the defaults: `g_redteam`/`g_blueteam` are not on the wire, so renamed teams still read
## Lawmen and Outlaws.
static func team_table_model(replica: MatchReplica, roster: Array[String], name_of: Callable) -> Dictionary:
	var model: Dictionary = {
		"red": {"name": TeamState.DEFAULT_RED_TEAM_NAME, "score": replica.red_score, "rows": []},
		"blue": {"name": TeamState.DEFAULT_BLUE_TEAM_NAME, "score": replica.blue_score, "rows": []},
	}
	var slots: Array[int] = []
	for slot: int in roster.size():
		if replica.scores.has(slot):
			slots.append(slot)
	slots.sort_custom(func(first: int, second: int) -> bool:
		var first_score: int = int(replica.scores[first])
		var second_score: int = int(replica.scores[second])
		if first_score != second_score:
			return first_score > second_score
		return first < second)
	for slot: int in slots:
		var team: int = int(replica.teams.get(slot, TeamState.TEAM_FREE))
		var side: int = team if TeamState.is_side(team) else TeamState.side_of_spectator(team)
		if side == TeamState.TEAM_NONE:
			continue
		var list: Array = (model["red"] if side == TeamState.TEAM_RED else model["blue"])["rows"]
		list.append({
			"slot": slot,
			"name": str(name_of.call(roster[slot])),
			"score": int(replica.scores[slot]),
			"dead": TeamState.is_team_spectator(team),
		})
	return model


func build(parent: VBoxContainer) -> void:
	_team_table = VBoxContainer.new()
	_team_table.name = "TeamTable"
	_team_table.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_team_table.add_theme_constant_override("separation", UiScale.gap(6))
	_team_table.hide()
	parent.add_child(_team_table)
	var header: HBoxContainer = HBoxContainer.new()
	header.name = "TeamHeader"
	header.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_team_table.add_child(header)
	_team_red_name = _label(TeamState.DEFAULT_RED_TEAM_NAME, 20)
	_team_red_name.name = "RedTeamName"
	_team_red_name.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	# The original's red-on-gold and black headings are not readable on the port's dark panel.
	_team_red_name.add_theme_color_override("font_color", MenuLook.TEAM_RED)
	header.add_child(_team_red_name)
	_team_tally = _label("0 : 0", 20, true)
	_team_tally.name = "TeamTally"
	header.add_child(_team_tally)
	_team_blue_name = _label(TeamState.DEFAULT_BLUE_TEAM_NAME, 20)
	_team_blue_name.name = "BlueTeamName"
	_team_blue_name.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_team_blue_name.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_team_blue_name.add_theme_color_override("font_color", MenuLook.TEAM_BLUE)
	header.add_child(_team_blue_name)
	var columns: HBoxContainer = HBoxContainer.new()
	columns.name = "TeamLists"
	columns.mouse_filter = Control.MOUSE_FILTER_IGNORE
	columns.add_theme_constant_override("separation", UiScale.gap(16))
	_team_table.add_child(columns)
	_team_red_list = _team_list("RedList")
	_team_blue_list = _team_list("BlueList")
	columns.add_child(_team_red_list)
	columns.add_child(_team_blue_list)


## False once freed with its parent.
func is_built() -> bool:
	return is_instance_valid(_team_table)


func set_shown(value: bool) -> void:
	_team_table.visible = value


func is_shown() -> bool:
	return _team_table.visible


func fill(replica: MatchReplica, roster: Array[String], name_of: Callable) -> void:
	var model: Dictionary = team_table_model(replica, roster, name_of)
	_team_red_name.text = str(model["red"]["name"])
	_team_blue_name.text = str(model["blue"]["name"])
	_team_tally.text = "%d : %d" % [int(model["red"]["score"]), int(model["blue"]["score"])]
	_fill_team_list(_team_red_list, model["red"]["rows"])
	_fill_team_list(_team_blue_list, model["blue"]["rows"])


## `teamscore.menu:133` heads it "Status  Name  Score  Time  Ping"; the port has no data for the last two.
func _team_list(list_name: String) -> VBoxContainer:
	var list: VBoxContainer = VBoxContainer.new()
	list.name = list_name
	list.mouse_filter = Control.MOUSE_FILTER_IGNORE
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	list.custom_minimum_size.x = UiScale.space(230.0)
	var heading: HBoxContainer = _team_row("Heading", "Status", "Name", "Score", false)
	for caption: Node in heading.find_children("*", "Label", true, false):
		MenuLook.set_tone(caption as Label, MenuLook.MUTED_LABEL)
	list.add_child(heading)
	return list


## A living player's status cell is empty, as `CG_FeederItemText` gives them no handle.
func _team_row(row_name: String, status: String, name_text: String, score_text: String, dead: bool) -> HBoxContainer:
	var row: HBoxContainer = HBoxContainer.new()
	row.name = row_name
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var cell: HBoxContainer = HBoxContainer.new()
	cell.name = "Status"
	cell.mouse_filter = Control.MOUSE_FILTER_IGNORE
	cell.custom_minimum_size.x = UiScale.space(52.0)
	row.add_child(cell)
	if not status.is_empty():
		cell.add_child(_label(status, 15))
	if dead:
		cell.add_child(dead_mark())
	var name_label: Label = _label(name_text, 17)
	name_label.name = "Name"
	name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_label.clip_text = true
	row.add_child(name_label)
	var score_label: Label = _label(score_text, 17)
	score_label.name = "Score"
	score_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	score_label.custom_minimum_size.x = UiScale.space(52.0)
	row.add_child(score_label)
	return row


## A new node each call, not yet in the tree.
func dead_mark() -> Control:
	if not _dead_texture_tried:
		_dead_texture_tried = true
		_dead_texture = ContentImage.load_texture(DEAD_ICON_PATH)
	if _dead_texture == null:
		var fallback: Label = _label(DEAD_MARK_FALLBACK, 17)
		fallback.name = "DeadMark"
		return fallback
	var icon: TextureRect = TextureRect.new()
	icon.name = "DeadMark"
	icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	icon.texture = _dead_texture
	icon.custom_minimum_size = Vector2.ONE * UiScale.space(DEAD_MARK_SIZE)
	icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	return icon


func _fill_team_list(list: VBoxContainer, rows: Array) -> void:
	if reuse_enabled:
		_sync_team_list(list, rows)
	else:
		for child: Node in list.get_children():
			if child.name != &"Heading":
				list.remove_child(child)
				child.queue_free()
		for entry: Dictionary in rows:
			list.add_child(_team_row("Row%d" % int(entry["slot"]), "", str(entry["name"]), str(int(entry["score"])), bool(entry["dead"])))
			rows_built += 1
	_tone_rows(list)


## As the flat table's rows; by place, after a refill.
func _tone_rows(list: VBoxContainer) -> void:
	var index: int = 0
	for row: Node in list.get_children():
		if row.name == &"Heading" or row.is_queued_for_deletion():
			continue
		MenuTable.set_row_tone(row as Control, MenuLook.body_tone(index, -1))
		index += 1


## Must leave what a refill from nothing would. A name a sibling holds would be renamed by the engine,
## so changed rows pass through a name no entry can have.
func _sync_team_list(list: VBoxContainer, rows: Array) -> void:
	var kept: Array[Node] = []
	for child: Node in list.get_children():
		if child.name != &"Heading":
			kept.append(child)
	for index: int in range(kept.size() - 1, rows.size() - 1, -1):
		list.remove_child(kept[index])
		kept[index].queue_free()
	kept.resize(mini(kept.size(), rows.size()))
	var renamed: Array[int] = []
	for index: int in kept.size():
		if kept[index].name != StringName("Row%d" % int((rows[index] as Dictionary)["slot"])):
			kept[index].name = StringName("Renaming%d" % index)
			renamed.append(index)
	for index: int in renamed:
		kept[index].name = StringName("Row%d" % int((rows[index] as Dictionary)["slot"]))
	for index: int in kept.size():
		var entry: Dictionary = rows[index]
		var row: Node = kept[index]
		var name_label: Label = row.get_node("Name") as Label
		var score_label: Label = row.get_node("Score") as Label
		name_label.text = str(entry["name"])
		score_label.text = str(int(entry["score"]))
		var cell: Node = row.get_node("Status")
		var mark: Node = cell.get_node_or_null("DeadMark")
		if bool(entry["dead"]):
			if mark == null:
				cell.add_child(dead_mark())
		elif mark != null:
			cell.remove_child(mark)
			mark.queue_free()
	for index: int in range(kept.size(), rows.size()):
		var entry: Dictionary = rows[index]
		list.add_child(_team_row("Row%d" % int(entry["slot"]), "", str(entry["name"]), str(int(entry["score"])), bool(entry["dead"])))
		rows_built += 1


## Read back from the nodes. `icon`: the dead mark is the pak's icon, not the text stand-in.
func view() -> Dictionary:
	return {
		"visible": _team_table.visible,
		"red_name": _team_red_name.text,
		"blue_name": _team_blue_name.text,
		"tally": _team_tally.text,
		"red": _team_list_view(_team_red_list),
		"blue": _team_list_view(_team_blue_list),
	}


func _team_list_view(list: VBoxContainer) -> Array[Dictionary]:
	var view_rows: Array[Dictionary] = []
	for row: Node in list.get_children():
		if row.name == &"Heading":
			continue
		var mark: Node = row.get_node("Status").find_child("DeadMark", true, false)
		view_rows.append({
			"name": (row.get_node("Name") as Label).text,
			"score": int((row.get_node("Score") as Label).text),
			"dead": mark != null,
			"icon": mark is TextureRect,
		})
	return view_rows


func _label(value: String, font_size: int = 20, centered: bool = false) -> Label:
	return _make_label.call(value, font_size, centered) as Label

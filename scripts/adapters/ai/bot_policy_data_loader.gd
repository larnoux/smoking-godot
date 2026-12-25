extends RefCounted
## Reads the three bot policy data files; the domain tables parse and validate the text.
## Each load answers "", the table's refusal for bad text, or `missing_file:<path>` with the
## table emptied; a refusal is also the table's `error`. Nothing is cached.

const PlanTable = preload("res://scripts/domain/ai/plan_table.gd")
const TeamRoles = preload("res://scripts/domain/ai/team_roles.gd")
const FightStance = preload("res://scripts/domain/ai/behaviours/fight_stance.gd")


static func load_plan_table(table: PlanTable, path: String = PlanTable.DEFAULT_PATH) -> String:
	if not FileAccess.file_exists(path):
		return table.refuse_missing_file(path)
	return table.load_text(FileAccess.get_file_as_string(path))


static func load_team_roles(roles: TeamRoles, path: String = TeamRoles.DEFAULT_PATH) -> String:
	if not FileAccess.file_exists(path):
		return roles.refuse_missing_file(path)
	return roles.load_text(FileAccess.get_file_as_string(path))


static func load_fight_stances(table: FightStance, path: String = FightStance.DEFAULT_PATH) -> String:
	if not FileAccess.file_exists(path):
		return table.refuse_missing_file(path)
	return table.load_text(FileAccess.get_file_as_string(path))

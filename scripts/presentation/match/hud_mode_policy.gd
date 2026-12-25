extends RefCounted
## One mode family's share of the match HUD: status keys, the death panel's wording and the Tab
## table's round lines. A gametype is served by an ordered list of these (`hud_mode_policies.gd`):
## status keys are added in list order, and the first non-empty death panel or scoreboard answer wins.

const HudReadModel = preload("res://scripts/presentation/match/hud_read_model.gd")


func add_status(_status: Dictionary, _read: HudReadModel) -> void:
	pass


## `{text, button_text, button_disabled}`, or empty to pass on.
func death_panel(_read: HudReadModel) -> Dictionary:
	return {}


## `{role, tickets, clock}`, or empty to pass on.
func scoreboard_lines(_read: HudReadModel) -> Dictionary:
	return {}


## The key of a centre print that carries none, or "" to pass on.
func center_print_key(_text: String, _age_ms: int, _read: HudReadModel) -> String:
	return ""

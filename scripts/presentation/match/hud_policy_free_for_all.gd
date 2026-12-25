extends "res://scripts/presentation/match/hud_mode_policy.gd"
## The death panel of every mode in which a dead player gets a body back by themselves.


func death_panel(read: HudReadModel) -> Dictionary:
	var wait_ms: int = read.respawn_wait_ms()
	return {
		"text": "The match continues. You will respawn automatically.",
		"button_text": "Respawn (%s)" % read.bound_name.call("jump") if wait_ms <= 0 else "Respawn in %d…" % ceili(float(wait_ms) / 1000.0),
		"button_disabled": wait_ms > 0,
	}

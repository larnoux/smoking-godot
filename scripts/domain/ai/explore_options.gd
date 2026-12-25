extends RefCounted
## The Explore session options `bot_explore`, `explore_sharing` and `team_report_delay_ms`: their values, their check,
## and the sharing a match runs with. It reads only its arguments.

const ExploreTeamChannel = preload("res://scripts/domain/ai/explore_team_channel.gd")

## "classic" offers nothing and the bots roam.
const MODE_EXPLORE: String = "explore"
const MODE_CLASSIC: String = "classic"
const MODES: Array[String] = [MODE_EXPLORE, MODE_CLASSIC]
## Whose memory a bot chooses from ("team" after the report delay, "gossip" when teammates meet).
const SHARING_OWN: String = "own"
const SHARING_TEAM: String = "team"
const SHARING_GOSSIP: String = "gossip"
const SHARINGS: Array[String] = [SHARING_OWN, SHARING_TEAM, SHARING_GOSSIP]
const DEFAULT_DELAY_MS: int = ExploreTeamChannel.DEFAULT_DELAY_MS
const MAX_DELAY_MS: int = 60000


## "" when the options are usable; the session's `configure` returns it as is.
static func config_error(explore: Variant, explore_sharing: Variant, report_delay_ms: Variant) -> String:
	if not explore is String or explore not in MODES:
		return "invalid_bot_explore"
	if not explore_sharing is String or (explore_sharing != "" and explore_sharing not in SHARINGS):
		return "invalid_explore_sharing"
	if not report_delay_ms is int or report_delay_ms < 0 or report_delay_ms > MAX_DELAY_MS:
		return "invalid_team_report_delay_ms"
	return ""


## An empty `sharing` is the mode's default: "team" where the mode has sides, else "own".
static func effective_sharing(sharing: String, has_sides: bool) -> String:
	return sharing if not sharing.is_empty() else (SHARING_TEAM if has_sides else SHARING_OWN)

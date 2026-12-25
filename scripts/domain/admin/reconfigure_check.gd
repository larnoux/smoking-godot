extends RefCounted
## Whether the change the admin staged can be built now. Both hosts ask it before tearing
## anything down; a `Profile` names where the server and solo differ.

const MapCatalogue = preload("res://scripts/domain/maps/map_catalogue.gd")
const ModeChoice = preload("res://scripts/domain/match/mode_choice.gd")
const EconomyRules = preload("res://scripts/domain/loadouts/deathmatch_economy.gd")

const REASON_INVALID_FIXTURE := "invalid_fixture"
const REASON_BAD_MAP := "bad_map"
const REASON_MAP_UNPLAYABLE := "map_unplayable"
const REASON_BAD_LOADOUT := "bad_loadout"
const REASON_BAD_VALUE := "bad_value"


## Built by `server()` or `solo()`; the fields are read-only by intent.
class Profile:
	extends RefCounted

	var unknown_map_reason: String = ""
	## False: the mode is asked of the id the change names, not the catalogue entry's.
	var mode_on_entry_id: bool = false
	var loadouts: Array[String] = []
	var bad_loadout_reason: String = ""


static func server() -> Profile:
	var rules := Profile.new()
	rules.unknown_map_reason = REASON_INVALID_FIXTURE
	rules.mode_on_entry_id = false
	rules.loadouts = [EconomyRules.NETWORK_PROFILE]
	rules.bad_loadout_reason = REASON_BAD_LOADOUT
	return rules


static func solo() -> Profile:
	var rules := Profile.new()
	rules.unknown_map_reason = REASON_BAD_MAP
	rules.mode_on_entry_id = true
	rules.loadouts = [EconomyRules.PROFILE_SANDBOX, EconomyRules.PROFILE_ECONOMY]
	rules.bad_loadout_reason = REASON_BAD_VALUE
	return rules


static func target_map(change: Dictionary, live_map: String) -> String:
	var target: String = str(change.get("map", ""))
	return live_map if target.is_empty() else target


## "" when `change` can be built. `live` (`{"map", "gametype", "loadout"}`) fills what the
## change leaves unstaged. The first refusal wins.
static func error(change: Dictionary, live: Dictionary, rules: Profile, catalogue: MapCatalogue, has_arena: Callable) -> String:
	var options: Dictionary = change.get("options", {}) as Dictionary
	var target: String = target_map(change, str(live.get("map", "")))
	var entry: MapCatalogue.Entry = catalogue.entry(target)
	if entry == null:
		return rules.unknown_map_reason
	# A box is asked whether it is playable too; only a map is asked for an arena.
	if not entry.playable or (entry.is_map() and not bool(has_arena.call(entry))):
		return REASON_MAP_UNPLAYABLE
	var mode: String = str(options.get("gametype", str(live.get("gametype", ""))))
	var mode_map: String = entry.id if rules.mode_on_entry_id else target
	var refused: String = ModeChoice.error(mode_map, mode)
	if refused.is_empty() and not mode.is_empty():
		refused = ModeChoice.error(mode_map, ModeChoice.effective_gametype(mode_map, mode))
	if not refused.is_empty():
		return refused
	if not rules.loadouts.has(str(options.get("loadout", str(live.get("loadout", ""))))):
		return rules.bad_loadout_reason
	return ""

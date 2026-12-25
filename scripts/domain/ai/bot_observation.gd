## Recorded, host-filtered input for one policy decision. No Nodes or live queries.
extends RefCounted

const Command = preload("res://scripts/domain/participants/participant_command.gd")
const CONTRACT_VERSION: int = 1

var contract_version: int = CONTRACT_VERSION
var host_tick: int = 0
var actor_id: String = ""
var self_alive: bool = true
var self_aim_yaw: float = 0.0
var self_aim_pitch: float = 0.0
var ammo_loaded: int = 0
var ammo_reserve: int = 0
## `bg_weaponlist[weapon].clipAmmo`, which BotCheckReload tops a quiet gun up to. Zero is
## the source's `clip == -1` (never reloads) or unknown; both skip the top-up. One value
## covers a pair: every pistol that can be paired takes six rounds.
var ammo_capacity: int = 0
var reloading: bool = false
## The bot holds a pistol pair. A pair reloads a hand only while that hand's fire
## button is held with reload, so the policy must press both (ai_main.c
## BotInputToUserCommand adds BUTTON_ATTACK / BUTTON_ALT_ATTACK to BUTTON_RELOAD
## when `weapon2` is set). The pair rules are in bot_pistol_pair.gd.
var dual_wield: bool = false
## Pair only: rounds in the second pistol (right hand, fired by alternate).
## `ammo_loaded` is the first pistol's (left hand, fired by primary).
var alternate_loaded: int = 0
## Pair only: the first pistol could fire now; the source bot fires the second
## while the first is busy (ai_dmq3.c BotCheckAttack, `cur_ps.weaponTime > 0`).
var primary_ready: bool = true

# These fields are populated only by a current host LOS result. They are
# aim-space/scalar data, never opponent transforms or positions.
var visible_enemy: bool = false
var visible_enemy_id: String = ""
var visible_enemy_aim_yaw: float = 0.0
var visible_enemy_aim_pitch: float = 0.0
var visible_enemy_distance: float = 0.0
var visible_enemy_observed_tick: int = -1

# A recorded navigation adapter result, not a path or live navigation object.
var navigation_request_id: int = 0
var navigation_result_tick: int = -1
var navigation_reachable: bool = false
var navigation_move: Vector2 = Vector2.ZERO


func validation_error() -> String:
	if contract_version != CONTRACT_VERSION:
		return "unsupported_contract_version"
	if host_tick < 0 or actor_id.is_empty():
		return "invalid_host_identity"
	if not is_finite(self_aim_yaw) or not is_finite(self_aim_pitch) or not Vector2(self_aim_yaw, 0.0).is_finite() or Command.pitch_out_of_range(self_aim_pitch):
		return "invalid_self_aim"
	if ammo_loaded < 0 or ammo_reserve < 0 or alternate_loaded < 0 or ammo_capacity < 0:
		return "invalid_ammo"
	if not navigation_move.is_finite() or absf(navigation_move.x) > 1.0 or absf(navigation_move.y) > 1.0:
		return "invalid_navigation_result"
	if navigation_reachable:
		# This navigation is target-derived, so movement is permitted only with
		# current LOS. An occluded target cannot smuggle a route into policy.
		if not visible_enemy or navigation_request_id <= 0 or navigation_result_tick != host_tick:
			return "stale_navigation_result"
	elif navigation_request_id == 0 and navigation_result_tick == -1 and navigation_move == Vector2.ZERO:
		pass # Neutral absent result.
	elif navigation_request_id > 0 and navigation_result_tick == host_tick and navigation_move == Vector2.ZERO:
		pass # Current recorded unreachable result; it reveals no route direction.
	else:
		return "hidden_navigation_result"
	if visible_enemy:
		if visible_enemy_id.is_empty() or visible_enemy_observed_tick != host_tick or visible_enemy_distance < 0.0 or not is_finite(visible_enemy_aim_yaw) or not Vector2(visible_enemy_aim_yaw, 0.0).is_finite() or not is_finite(visible_enemy_aim_pitch) or Command.pitch_out_of_range(visible_enemy_aim_pitch) or not is_finite(visible_enemy_distance):
			return "invalid_visible_enemy"
	elif not visible_enemy_id.is_empty() or visible_enemy_observed_tick != -1 or visible_enemy_aim_yaw != 0.0 or visible_enemy_aim_pitch != 0.0 or visible_enemy_distance != 0.0:
		return "hidden_enemy_data"
	return ""

extends RefCounted
## What the HUD's mode policies (`hud_mode_policy.gd`) read for one refresh: the cached match, the
## owner's replica and the HUD's own flags. The two Callables are the HUD's node-bound contributions
## (the crosshair-friend trace and the escape arrow), asked by the policy whose keys they follow.

const MatchReplica = preload("res://scripts/domain/participants/match_replica.gd")
const ParticipantReplica = preload("res://scripts/domain/participants/participant_replica.gd")

var match_now: MatchReplica = null
var owner_replica: ParticipantReplica = null
var roster: Array[String] = []
var owner_id: String = ""
var followed_id: String = ""
## Milliseconds the cached match has run on since it was read.
var running_ms: int = 0
var name_of: Callable = Callable()
var actor_name: Callable = Callable()
var bound_name: Callable = Callable()
var spectating: bool = false
var following: bool = false
var medalled: bool = false
## Held by Tab or still fading after it.
var scoreboard_up: bool = false
## () -> bool
var crosshair_friend: Callable = Callable()
## () -> Variant: the arrow's angle, or null when none is drawn.
var escape_angle: Callable = Callable()


func now_ms() -> int:
	return int(match_now.elapsed_ms) + running_ms


## The owner's session team from the replica's table; 0 for a player on no side.
func viewer_team() -> int:
	if match_now == null or owner_replica == null:
		return 0
	return int(match_now.teams.get(owner_replica.slot, 0))


func respawn_wait_ms() -> int:
	if match_now == null or owner_replica == null:
		return 0
	return maxi(0, int(match_now.respawn_remaining_ms.get(owner_replica.slot, 0)) - running_ms)

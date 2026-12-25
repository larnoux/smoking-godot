## Actor-local, resettable policy memory; never authoritative world state.
extends RefCounted

var actor_id: String = ""
var acquired_tick: int = -1
var last_seen_tick: int = -1
var last_seen_enemy_id: String = ""
var last_seen_aim_yaw: float = 0.0
var last_seen_aim_pitch: float = 0.0
var last_primary_request_tick: int = -1
var seed: int = 1
var primary_held: bool = false
var alternate_held: bool = false
var reload_held: bool = false
## A pistol pair's reload sequence has begun and is held until both pistols are
## full again (bot_pistol_pair.gd). The source has no such memory: it stops at the
## first full pistol, which leaves a mixed pair fighting with one hand empty.
var pair_refilling: bool = false


func reset(new_actor_id: String, new_seed: int = 1) -> void:
	actor_id = new_actor_id
	acquired_tick = -1
	last_seen_tick = -1
	last_seen_enemy_id = ""
	last_seen_aim_yaw = 0.0
	last_seen_aim_pitch = 0.0
	last_primary_request_tick = -1
	seed = new_seed
	primary_held = false
	alternate_held = false
	reload_held = false
	pair_refilling = false

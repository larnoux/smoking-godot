# SPDX-License-Identifier: GPL-2.0-or-later
## Everything the dedicated server keeps about its connected peers: columns keyed by the
## peer id `server_links.gd` gives (two by slot), so a stay starts, restarts or ends in one call. Data only.
extends RefCounted

## A peer is admitted exactly while it is here.
var slots: Dictionary = {}
var slot_peers: Dictionary = {}
## Sanitized, "" for none; set and erased with `slots`. A label only: a participant is its slot.
var names: Dictionary = {}
## Keyed by slot; kept across a match rebuilt under the connection.
var providers: Dictionary = {}
## The welcome tick, until MSG_READY. The slot stays vacant meanwhile: no body, nothing
## expected, nobody sees it join.
var loading: Dictionary = {}
## Until MSG_WORLD_BUILT: sent only reliable events, since an unserviced client socket
## overflows (about 64 kB) and the system drops the rest. Map catch-up waits too.
var building: Dictionary = {}
## MSG_WORLD_BUILTs still owed for a replaced welcome; they must not release the new map's
## catch-up.
var stale_world_builts: Dictionary = {}
## Rewelcomed while loading, until seated: a MSG_READY before the new world's
## MSG_WORLD_BUILT is about the old match.
var rewelcomed_loading: Dictionary = {}
## Peers that solve their own aim pose and get nine bytes per hand instead of the 240-byte
## pose; absent peers get the whole pose.
var predicting: Dictionary = {}
## The next owner state goes out only when it differs.
var last_owner_state: Dictionary = {}
## The last takeover reason this tick. Sent as `MSG_OWNER_CHANGED` after the tick's events
## (`_flush_owner_changes`); the new body's owner state is held back until then.
var pending_owner_changes: Dictionary = {}
## Reliable packets past this tick's budget (`reliable_pacer.gd`), [bytes, mode, channel] in
## send order; drained first thing each tick.
var reliable_outbox: Dictionary = {}
var reliable_spent: Dictionary = {}
var stats: Dictionary = {}
## From `MSG_MAPS_REPORT`. No entry lacks nothing: a client that cannot load gives up its seat.
var maps: Dictionary = {}
## The nonce a peer has yet to answer; erased by its first answer, right or wrong.
var host_nonces: Dictionary = {}
## Peers that proved they are the host. It ends with the connection, not with the match.
var hosts: Dictionary = {}
## Newest last; the sliding window of `MAX_ADMIN_PER_SECOND`.
var admin_stamps: Dictionary = {}


func holds(peer_id: int) -> bool:
	return slots.has(peer_id)


## Loading and `stats` are the server's next steps, after the session is told the name.
func admit(peer_id: int, slot: String, chosen_name: String, provider: RefCounted) -> void:
	providers[slot] = provider
	slots[peer_id] = slot
	slot_peers[slot] = peer_id
	names[peer_id] = chosen_name


func mark_loading(peer_id: int, tick: int) -> void:
	loading[peer_id] = tick
	building[peer_id] = true


func still_fetching(peer_id: int, tick: int, limit_ticks: int) -> void:
	var record: Variant = stats.get(peer_id)
	if building.has(peer_id) and record != null and tick - int((record as Dictionary).welcomed_tick) < limit_ticks:
		loading[peer_id] = tick


func mark_seated(peer_id: int) -> void:
	loading.erase(peer_id)
	stale_world_builts.erase(peer_id)
	rewelcomed_loading.erase(peer_id)


## A peer still loading owes a stale MSG_READY, and one still building a stale
## MSG_WORLD_BUILT. Prediction is asked again and the record's clock restarts.
func rewelcome(peer_id: int, tick: int) -> void:
	if loading.has(peer_id):
		rewelcomed_loading[peer_id] = true
		if building.has(peer_id):
			stale_world_builts[peer_id] = int(stale_world_builts.get(peer_id, 0)) + 1
	mark_loading(peer_id, tick)
	predicting.erase(peer_id)
	var record: Variant = stats.get(peer_id)
	if record != null:
		(record as Dictionary).welcomed_tick = tick
		(record as Dictionary).world_built_tick = -1
		(record as Dictionary).joined_tick = -1


## It gave up or ran out of time, and departs next.
func end_loading(peer_id: int) -> void:
	loading.erase(peer_id)
	building.erase(peer_id)


## The outbox goes even for a peer never admitted (one refused as full was still sent its
## reason). Answers the slot it held, or "".
func release(peer_id: int) -> String:
	reliable_outbox.erase(peer_id)
	reliable_spent.erase(peer_id)
	if not slots.has(peer_id):
		return ""
	var slot: String = slots[peer_id]
	slots.erase(peer_id)
	names.erase(peer_id)
	slot_peers.erase(slot)
	providers.erase(slot)
	maps.erase(peer_id)
	last_owner_state.erase(peer_id)
	pending_owner_changes.erase(peer_id)
	loading.erase(peer_id)
	building.erase(peer_id)
	stale_world_builts.erase(peer_id)
	rewelcomed_loading.erase(peer_id)
	predicting.erase(peer_id)
	admin_stamps.erase(peer_id)
	host_nonces.erase(peer_id)
	hosts.erase(peer_id)
	stats.erase(peer_id)
	return slot


## A takeover is not carried into the next match; a rewelcome names each peer's own slot.
func forget_match() -> void:
	last_owner_state.clear()
	pending_owner_changes.clear()

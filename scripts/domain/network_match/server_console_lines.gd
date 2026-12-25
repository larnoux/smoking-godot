# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## What the dedicated server prints about its process, its peers and its diagnosis, built from
## plain values. Pure: no node, no socket. The server decides when each line is printed.

const SHOT_DEBUG_ON: String = "[server] shot debug on: every shot event carries its rewind"


static func failed_to_start(error: String) -> String:
	return "[server] failed to start: " + error


static func exiting_unstarted(exit_code: int, error: String) -> String:
	return "[server] no port was opened; exiting %d (%s)" % [exit_code, error]


static func port_mapping(state_name: String, summary: String) -> String:
	return "[server] upnp %s: %s" % [state_name, summary]


## `report_path` when it was written, else the reason it was not.
static func report_written(report_path: String, trouble: String) -> String:
	return "[server] report %s" % (report_path if trouble.is_empty() else trouble)


## Both refusals reach the client as `server_full`; the session's own word goes in the log.
static func peer_refused(peer_id: int, session_reason: String) -> String:
	return "[server] peer %d refused: %s (%s)" % [peer_id, "server_full", session_reason]


static func peer_welcomed(peer_id: int, slot: String, chosen_name: String) -> String:
	return "[server] peer %d welcomed to %s%s, loading" % [
		peer_id, slot, "" if chosen_name.is_empty() else " as \"%s\"" % chosen_name]


## `loading_ticks` is -1 when the peer has no stats record.
static func peer_joined(peer_id: int, slot: String, loading_ticks: int) -> String:
	return "[server] peer %d joined as %s after %d ticks loading" % [peer_id, slot, loading_ticks]


static func peer_gave_up(peer_id: int, reason: String) -> String:
	return "[server] peer %d gave up while loading: %s" % [peer_id, reason]


static func peer_never_ready(peer_id: int) -> String:
	return "[server] peer %d never said it was ready; disconnecting" % peer_id


static func peer_left(peer_id: int, slot: String) -> String:
	return "[server] peer %d left %s" % [peer_id, slot]


static func host_proven(peer_id: int, display_name: String) -> String:
	return "[server] peer %d is the host: %s" % [peer_id, display_name]


static func admin_asked(display_name: String, op: String) -> String:
	return "[server] admin: %s asked %s" % [display_name, op]


static func vote_called(vote: int, by: String, lines: Array[String]) -> String:
	return "[server] vote %d: %s calls for %s" % [vote, by, "; ".join(lines)]


static func vote_went(vote: int, outcome: String, reason: String) -> String:
	return "[server] vote %d %s%s" % [vote, outcome, "" if reason.is_empty() else ": %s" % reason]


static func vote_half_landed(done: int, asked: int, reason: String) -> String:
	return "[server] a passed vote stopped after %d of %d changes to the match: %s" % [done, asked, reason]


static func reconfigure_failed(failure: String) -> String:
	return "[server] reconfigure failed (%s); building the match that was again" % failure


static func rebuild_failed_again(again: String) -> String:
	return "[server] the match could not be built again either (%s); stopping" % again


## `queue` is empty for a slot no peer feeds, else its provider's pending count and its
## `consumed`, `frozen` and `neutral` counters.
static func diagnose_row(id: String, alive: Variant, life: int, at: Vector3, score: int, queue: Array) -> String:
	return "%s alive=%s life=%d at=%s score=%d%s" % [id, str(alive), life, str(at), score,
		(" queue=%d consumed=%d frozen=%d neutral=%d" % queue) if not queue.is_empty() else ""]


static func diagnose_block(tick: int, peers: int, rows: Array[String]) -> String:
	return "[server diagnose] tick=%d peers=%d\n  %s" % [tick, peers, "\n  ".join(rows)]

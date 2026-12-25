# SPDX-License-Identifier: GPL-2.0-or-later
## The words a network client shows about its link: the connection screen's title, hint
## and whether a notice puts it up, and the HUD's status lines. The caller owns every
## number, the link and the screen's nodes.
extends RefCounted

const ServerSilenceWatch = preload("res://scripts/gameplay/network_match/server_silence_watch.gd")

const CONNECTION_HINT: String = "Esc returns to the menu, F12 opens the debug panel (Quit closes this window)"
const PAGE_HINT: String = "Esc returns to the menu"
const UNCONDITIONED: String = "link unconditioned"

const SCREEN_KEEP: int = 0
const SCREEN_SHOW: int = 1
const SCREEN_HIDE: int = 2


## `in_play`: welcomed, ready and past the wait for the first body.
static func screen_for_notice(silence_state: int, line: String, in_play: bool) -> int:
	if silence_state >= ServerSilenceWatch.LOST and not line.is_empty():
		# Over the match, not in a HUD line the player is not reading.
		return SCREEN_SHOW
	if in_play:
		return SCREEN_HIDE
	if not line.is_empty():
		return SCREEN_SHOW
	return SCREEN_KEEP


## `left`: the player ended the link themselves.
static func fault(silence_state: int, link_ended: bool, left: bool) -> bool:
	return silence_state >= ServerSilenceWatch.LOST or (link_ended and not left)


static func title(is_fault: bool, silence_state: int, left: bool) -> String:
	if silence_state >= ServerSilenceWatch.LOST:
		return "Server not answering"
	if is_fault:
		return "Not connected"
	if left:
		return "Left the match"
	return "Joining a match"


static func screen_text(line: String, hint: String = CONNECTION_HINT) -> String:
	return "%s\n\n%s" % [line, hint]


## `rtt_recent_ms` below 0 is unmeasured; `max_correction_m` in metres.
static func status_line(frame_recent_ms: float, rtt_recent_ms: float, jitter_ms: float, loss: float, corrections: int, max_correction_m: float) -> String:
	var fps: float = 1000.0 / frame_recent_ms if frame_recent_ms > 0.0 else 0.0
	return "%.0f fps  input rtt %s  jitter %.1f ms  loss %.1f%%  corrections %d (max %.1f cm)" % [
		fps, ("%d ms" % int(round(rtt_recent_ms))) if rtt_recent_ms >= 0.0 else "--",
		jitter_ms, loss * 100.0,
		corrections, max_correction_m * 100.0]


## `stats` is a conditioner's `stats()`; an empty `preset` reads as custom.
static func link_line(preset: String, stats: Dictionary) -> String:
	return "link %s %.0f+-%.0f ms %.1f%% loss" % [preset if not preset.is_empty() else "custom", float(stats.latency_ms), float(stats.jitter_ms), float(stats.loss) * 100.0]


static func hud_text(address: String, slot: int, link: String, server_tick: int, predicting: bool, status: String, notice: String) -> String:
	var text: String = "NET CLIENT %s  slot=%d  %s  tick=%d  %s\n%s\nWASD move, mouse aim, LMB fire, R reload, Tab scores, Esc menu, F12 debug panel" % [
		address, slot, link, server_tick, "predicting" if predicting else "no prediction", status]
	if not notice.is_empty():
		text += "\n" + notice
	return text

# SPDX-License-Identifier: GPL-2.0-or-later
## The prediction readout's section rows and their tinted numbers, from the view's sample.
extends RefCounted

const PEAK_WINDOW_SEC: float = 5.0
## `owner_motion_prediction.CORRECTION_TOLERANCE` in centimetres: under it the server
## never corrects the body.
const GOOD_CM: float = 2.0
## A body length rather than a nudge.
const BAD_CM: float = 20.0
## Below this a settle is the rounding the predictor's SETTLE_TOLERANCE describes.
const GOOD_DEG: float = 0.05
const BAD_DEG: float = 0.50

const COLOUR_GOOD := Color(0.42, 0.88, 0.48)
const COLOUR_WARN := Color(1.0, 0.76, 0.22)
const COLOUR_BAD := Color(1.0, 0.36, 0.30)
const COLOUR_IDLE := Color(0.70, 0.74, 0.80)


static func shot_markup(shot: Dictionary) -> String:
	if not bool(shot.get("present", false)):
		return "SHOT     [color=#8894a4]no shot view on this client[/color]"
	if not bool(shot.get("drawing", false)):
		return "SHOT     [color=#8894a4]lines hidden by the current layer (debug panel)[/color]"
	var disagreed: int = int(shot.get("disagreements", 0))
	var rewound: int = int(shot.get("rewound", 0))
	var spread: int = int(shot.get("spread_explained", 0))
	var same: int = int(shot.get("coincident", 0))
	var resolved: int = int(shot.get("server_shots", 0))
	var lines: String = "SHOT     server resolved %d   paired %d   %s   %s   %s" % [
		resolved, int(shot.get("paired", 0)),
		tint("%d on the same line as the server" % same, COLOUR_GOOD),
		tint("%d rewound (lag comp working)" % rewound, COLOUR_IDLE),
		tint("%d disagreed on the victim" % disagreed, COLOUR_GOOD if disagreed == 0 else COLOUR_BAD)]
	# The server's spread roll uses an RNG no client holds (`g_weapon.c:621-623`): the
	# gun, not a fault.
	if spread > 0:
		lines += "
         " + tint("%d went to a different man on the server's own spread roll, which no client can predict" % spread, COLOUR_IDLE)
	if rewound == 0 and resolved > 0:
		lines += "
         " + tint("no rewind records: lag compensation is running, the server just is not publishing them (start it with -ShotDebug)", COLOUR_IDLE)
	return lines


static func body_markup(body: Dictionary) -> Array[String]:
	if not bool(body.get("predicting", true)):
		return ["BODY     [color=#8894a4]movement prediction off (--no-predict)[/color]"] as Array[String]
	var error_cm: float = float(body.get("error_cm", -1.0))
	var per_minute: float = float(body.get("per_minute", 0.0))
	var lines: Array[String] = []
	lines.append("BODY     wrong by %s   peak/%ds %s   worst %s" % [
		centimetres(error_cm) if error_cm >= 0.0 else tint("--", COLOUR_IDLE), int(PEAK_WINDOW_SEC),
		centimetres(float(body.get("error_peak_cm", 0.0))), centimetres(float(body.get("worst_cm", 0.0)))])
	lines.append("         corrected %s   mean %s   %d commands replayed" % [
		tint("%d (%.1f/min)" % [int(body.get("corrections", 0)), per_minute],
			COLOUR_GOOD if per_minute < 1.0 else (COLOUR_WARN if per_minute < 30.0 else COLOUR_BAD)),
		centimetres(float(body.get("mean_cm", 0.0))), int(body.get("replayed", 0))])
	# The ghost is mostly the age of the server's last word, not an error.
	lines.append("         ghost: the server's last word is %s back, peak %s" % [
		tint("%.0f cm" % float(body.get("gap_cm", 0.0)), COLOUR_IDLE),
		tint("%.0f cm" % float(body.get("peak_cm", 0.0)), COLOUR_IDLE)])
	return lines


static func gun_markup(gun: Dictionary) -> Array[String]:
	if not bool(gun.get("enabled", false)):
		var reason: String = str(gun.get("reason", ""))
		return ["GUN      [color=#8894a4]pose prediction off%s[/color]" % ((": " + reason) if not reason.is_empty() else "")] as Array[String]
	var owed: float = float(gun.get("owed_blend", 0.0))
	var lines: Array[String] = []
	lines.append("GUN      %s   checked %d   corrected %d" % [
		tint("settling %.4f blend" % owed, COLOUR_WARN) if owed > 0.0 else tint("on the server's pose", COLOUR_GOOD),
		int(gun.get("reconciled", 0)), int(gun.get("settles", 0))])
	lines.append("         worst %s / %.2f mm   mean %.4f deg   %s   %s" % [
		degrees(float(gun.get("max_settle_deg", 0.0))), float(gun.get("max_settle_mm", 0.0)),
		float(gun.get("mean_settle_deg", 0.0)),
		tint("%d shots behind" % int(gun.get("shots_behind", 0)),
			COLOUR_GOOD if int(gun.get("shots_behind", 0)) == 0 else COLOUR_WARN),
		tint("bake mismatch %d" % int(gun.get("revision_mismatches", 0)), COLOUR_BAD) if int(gun.get("revision_mismatches", 0)) > 0 else tint("same bake", COLOUR_GOOD)])
	return lines


static func trigger_markup(trigger: Dictionary) -> Array[String]:
	if not bool(trigger.get("enabled", false)):
		return ["TRIGGER  [color=#8894a4]trigger prediction off (--no-predict-weapon)[/color]"] as Array[String]
	var unpredicted: int = int(trigger.get("unpredicted", 0))
	var ammo: int = int(trigger.get("ammo_corrections", 0))
	var lines: Array[String] = []
	lines.append("TRIGGER  drew %d   server copy dropped %d   %s" % [
		int(trigger.get("predicted", 0)), int(trigger.get("suppressed", 0)),
		tint("%d server events it never guessed" % unpredicted, COLOUR_GOOD if unpredicted == 0 else COLOUR_WARN)])
	lines.append("         %s   click to flash %s" % [
		tint("ammo put back %d" % ammo, COLOUR_GOOD if ammo == 0 else COLOUR_BAD),
		milliseconds(float(trigger.get("predicted_ms", -1.0)), 20.0, 60.0)])
	return lines


static func switch_markup(switching: Dictionary) -> String:
	if not bool(switching.get("enabled", false)):
		return "SWITCH   [color=#8894a4]switch prediction off (--no-predict-switch)[/color]"
	var refused: int = int(switching.get("refused", 0))
	var drawing: String = str(switching.get("phase", ""))
	var drawn: String = str(switching.get("drawn_weapon", ""))
	return "SWITCH   asked %d   %s   press to move %s   drawing %s" % [
		int(switching.get("requests", 0)),
		tint("refused %d" % refused, COLOUR_GOOD if refused == 0 else COLOUR_BAD),
		milliseconds(float(switching.get("mean_ms", -1.0)), 30.0, 120.0),
		tint(("%s %s" % [drawing, drawn]).strip_edges() if not drawing.is_empty() else (drawn if not drawn.is_empty() else "-"), COLOUR_IDLE)]


static func door_markup(door: Dictionary) -> String:
	if not bool(door.get("present", false)):
		return "DOOR     [color=#8894a4]no doors on this map[/color]"
	if not bool(door.get("enabled", false)):
		return "DOOR     [color=#8894a4]door prediction off (--no-door-prediction)[/color]"
	var refused: int = int(door.get("refused", 0))
	var rolled: int = int(door.get("rolled_back", 0))
	var last: String = str(door.get("last_refusal", ""))
	return "DOOR     guessed %d   confirmed %d   %s   %s%s" % [
		int(door.get("made", 0)), int(door.get("confirmed", 0)),
		tint("rolled back %d" % rolled, COLOUR_GOOD if rolled == 0 else COLOUR_WARN),
		tint("refused %d" % refused, COLOUR_GOOD if refused == 0 else COLOUR_WARN),
		(" (%s)" % last) if not last.is_empty() else ""]


static func link_markup(link: Dictionary) -> String:
	var loss: float = float(link.get("loss", 0.0)) * 100.0
	var frozen: int = int(link.get("frozen", 0))
	return "LINK     rtt %s   input %s   queue %d/%d   %s   %s" % [
		milliseconds(float(link.get("enet_rtt_ms", -1)), 60.0, 200.0),
		milliseconds(float(link.get("input_rtt_ms", -1.0)), 60.0, 200.0),
		int(link.get("queue_target", 0)), int(link.get("max_queue_target", 0)),
		tint("lost %.1f%%" % loss, COLOUR_GOOD if loss < 1.0 else (COLOUR_WARN if loss < 8.0 else COLOUR_BAD)),
		tint("starved %d ticks" % frozen, COLOUR_GOOD if frozen == 0 else COLOUR_WARN)]


static func tint(text: String, colour: Color) -> String:
	return "[color=#%s]%s[/color]" % [colour.to_html(false), text]


static func centimetres(value: float) -> String:
	var colour: Color = COLOUR_GOOD if value < GOOD_CM else (COLOUR_WARN if value < BAD_CM else COLOUR_BAD)
	return tint("%.1f cm" % value, colour)


static func degrees(value: float) -> String:
	var colour: Color = COLOUR_GOOD if value < GOOD_DEG else (COLOUR_WARN if value < BAD_DEG else COLOUR_BAD)
	return tint("%.3f deg" % value, colour)


## Negative means never measured.
static func milliseconds(value: float, good: float, bad: float) -> String:
	if value < 0.0:
		return tint("--", COLOUR_IDLE)
	var colour: Color = COLOUR_GOOD if value < good else (COLOUR_WARN if value < bad else COLOUR_BAD)
	return tint("%.0f ms" % value, colour)

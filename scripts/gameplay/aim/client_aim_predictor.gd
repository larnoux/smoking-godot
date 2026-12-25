extends RefCounted
## Predicts the local V2 pose for display only. The server resolves every shot.
## Blend corrections settle over SETTLE_MS (cg_errordecay, cg_predict.c:1237-1258).

const Contracts = preload("res://scripts/domain/aim/aim_contracts.gd")
const Runtime = preload("res://scripts/gameplay/aim/weapon_aim_runtime.gd")
const AimLoader = preload("res://scripts/adapters/aim/aim_definition_loader.gd")
const Command = preload("res://scripts/domain/participants/participant_command.gd")
const DynamicAimLoader = preload("res://scripts/adapters/aim/dynamic_aim_loader.gd")

## The original decays a mispredicted view origin over `cg_errordecay` = 100 ms and moves
## only the view, never the simulation; this moves only the drawn blend.
const SETTLE_MS: float = 100.0
## Below this a blend difference is the rounding between a 60 Hz server tick and a rendered
## frame, not a disagreement. A fraction of the hip-to-sights travel.
const SETTLE_TOLERANCE: float = 0.002
## The client's own command history is 128; the server acknowledges within a round trip.
const NOTED_COMMANDS: int = 128

var configured: bool = false
var last_error: String = ""
var actor_id: String = ""
var life: int = -1
var counters: Dictionary = {
	"frames": 0, "poses": 0, "refused": 0, "rebinds": 0,
	"impulses": 0, "duplicate_impulses": 0,
	"reconciled": 0, "settles": 0,
	"max_settle_deg": 0.0, "max_settle_mm": 0.0, "max_blend_error": 0.0,
	"settle_deg_sum": 0.0, "max_shots_behind": 0, "revision_mismatches": 0,
	"bindings_behind": 0,
}

## revision digest -> definition id, over every bake this client holds. The wire carries the
## digest and no id, so this tells a different bake (a real mismatch) from a different gun
## (the binding, a snapshot old, still catching up after a weapon change).
var _digest_names: Dictionary = {}

var _runtime: RefCounted = null
var _tick: int = 0
var _binding_key: String = ""
var _bindings: Array[Dictionary] = []
var _poses: Array[Dictionary] = []
## hand -> {"owed": float, "rate": float}, so a whole correction is spent in SETTLE_MS
## however the frames fall.
var _blend_error: Dictionary = {}
## sequence -> {hand: {"blend", "shot_sequence", "definition_id", "revision_digest"}}:
## predicted for the command sent under that sequence, the shape the server answers with.
var _noted: Dictionary = {}


## Empty definitions load the baked set. Returns "" on success; a client whose definitions
## are refused predicts nothing and keeps drawing the server's pose.
func configure(definitions: Dictionary = {}) -> String:
	configured = false
	last_error = ""
	var source: Dictionary = definitions
	if source.is_empty():
		var loaded: Dictionary = AimLoader.load_definitions()
		if not bool(loaded.get("ok", false)):
			last_error = "V2 definitions rejected: " + str(loaded.get("errors", []))
			return last_error
		source = loaded["definitions"]
	var runtime: RefCounted = Runtime.new()
	runtime.configure(source)
	if not str(runtime.last_error).is_empty():
		last_error = str(runtime.last_error)
		return last_error
	# As the session hands its own runtime, so a dynamic pose here is the server's.
	var dynamic: Dictionary = DynamicAimLoader.runtime_inputs(source)
	runtime.configure_dynamic(dynamic.record, dynamic.points)
	# A networked session leaves both at 1.0 (aim README): every peer of one
	# simulation must sample the same multipliers, and the server's are 1.0.
	runtime.set_recoil_strength(1.0)
	runtime.set_recoil_recovery(1.0)
	_runtime = runtime
	_digest_names.clear()
	for key: Variant in source.keys():
		var definition: Variant = source[key]
		if not (definition is Dictionary):
			continue
		var revision: String = str((definition as Dictionary).get("definition_revision", ""))
		if revision.is_empty():
			continue
		_digest_names[Contracts.revision_digest(revision)] = str(key)
	configured = true
	return ""


## "" for a digest of no bake this client holds. A named one is not a calibration
## difference: both ends read the same bake and are on different guns for this command.
func definition_for_digest(digest: int) -> String:
	return str(_digest_names.get(digest, ""))


## Each life starts the physical state again, as the session's `reset_life` does at a respawn.
func begin_life(in_actor_id: String, in_life: int) -> void:
	if not configured or in_actor_id.is_empty() or in_life < 0:
		return
	if actor_id == in_actor_id and life == in_life:
		return
	actor_id = in_actor_id
	life = in_life
	_runtime.reset_life(actor_id, life)
	_binding_key = ""
	_bindings.clear()
	_poses.clear()
	_blend_error.clear()
	_noted.clear()


## A death, a match restart, a client that left.
func clear() -> void:
	actor_id = ""
	life = -1
	_binding_key = ""
	_bindings.clear()
	_poses.clear()
	_blend_error.clear()
	_noted.clear()


## Must match the intent `match_session.gd` builds from the same command. The lead is clamped
## as there, so a wider presentation box cannot make the predicted pose disagree with the
## accepted one, and the sights need readable buttons and a single gun in hand.
static func intent_for(raw: Dictionary, dual_wield: bool, buttons: bool) -> Dictionary:
	var asked: int = int(raw.get("mode", 0))
	var mode: int = asked if asked == 1 or asked == 2 else 0
	var lead: Variant = raw.get("lead", Vector2.ZERO)
	var clamped: Vector2 = Vector2.ZERO
	if mode >= 1 and Contracts.finite_vector2(lead):
		var yaw_bound: float = Command.lead_limit_yaw(mode)
		var pitch_bound: float = Command.lead_limit_pitch(mode)
		clamped = Vector2(clampf((lead as Vector2).x, -yaw_bound, yaw_bound), clampf((lead as Vector2).y, -pitch_bound, pitch_bound))
	var intent := {
		"mode": mode,
		"lead": clamped,
		"ads_held": mode >= 1 and buttons and not dual_wield and bool(raw.get("ads_held", false)),
		"sight_hand": "right" if dual_wield else "single",
	}
	if mode == 2:
		# Unclamped here: the runtime bounds the stock angle exactly as the server's does.
		var stock: Variant = raw.get("stock", Vector2.ZERO)
		intent["stock"] = stock if Contracts.finite_vector2(stock) else Vector2.ZERO
	return intent


## One rendered frame. False leaves `poses()` empty, which draws no authoritative pose at all
## rather than a stale one.
func advance(bindings: Array[Dictionary], intent: Dictionary, elapsed_ms: int) -> bool:
	_poses.clear()
	if not configured or actor_id.is_empty() or life < 0 or elapsed_ms < 0:
		return false
	counters.frames = int(counters.frames) + 1
	var firearm_v2: bool = int(intent.get("mode", 0)) >= 1 and not bindings.is_empty()
	var key: String = _binding_key_for(bindings) if firearm_v2 else ""
	if key != _binding_key:
		_runtime.bind_actor(actor_id, life, bindings if firearm_v2 else ([] as Array[Dictionary]))
		if not str(_runtime.last_error).is_empty():
			last_error = str(_runtime.last_error)
			counters.refused = int(counters.refused) + 1
			return false
		_binding_key = key
		_bindings = bindings.duplicate(true) if firearm_v2 else ([] as Array[Dictionary])
		counters.rebinds = int(counters.rebinds) + 1
	# Recovery keeps running outside V2 and while a firearm is stowed, as the
	# aim README requires of every host; only the drawn pose stops.
	var advanced: Dictionary = intent.duplicate()
	advanced["mode"] = int(intent.get("mode", 0)) if firearm_v2 else 0
	if not firearm_v2:
		advanced["lead"] = Vector2.ZERO
		advanced["ads_held"] = false
		advanced.erase("stock")
	_tick += 1
	_runtime.advance_actor(actor_id, advanced, elapsed_ms, _tick)
	if not str(_runtime.last_error).is_empty():
		last_error = str(_runtime.last_error)
		counters.refused = int(counters.refused) + 1
		return false
	_settle(elapsed_ms)
	if not firearm_v2:
		return true
	for binding: Dictionary in _bindings:
		var pose: Dictionary = _runtime.pose(actor_id, str(binding.hand))
		if not bool(pose.get("ok", false)):
			last_error = str(pose.get("error", "pose refused"))
			counters.refused = int(counters.refused) + 1
			_poses.clear()
			return false
		_poses.append(pose)
	counters.poses = int(counters.poses) + _poses.size()
	return true


## `WeaponAimRuntime.pose`'s shape, carrying the identity the view checks before applying one.
func poses() -> Array[Dictionary]:
	var copy: Array[Dictionary] = []
	for pose: Dictionary in _poses:
		copy.append(pose.duplicate(true))
	return copy


func has_poses() -> bool:
	return not _poses.is_empty()


## The first of the predicted trigger and the server's `weapon` event wins; the other names
## the same shot sequence and is refused, so the gun is never kicked twice for one shot.
func note_discharge(hand: String, instance_id: String, shot_sequence: int, alternate: bool) -> bool:
	if not configured or actor_id.is_empty() or shot_sequence <= 0:
		return false
	if _runtime.apply_predicted_recoil(actor_id, hand, instance_id, shot_sequence, alternate):
		counters.impulses = int(counters.impulses) + 1
		return true
	counters.duplicate_impulses = int(counters.duplicate_impulses) + 1
	return false


## Notes the state for the command being sent now, so the server's answer is compared with
## it and not with the pose drawn a round trip later.
func note_command(sequence: int) -> void:
	if not configured or _bindings.is_empty() or actor_id.is_empty() or sequence < 0:
		return
	var entry: Dictionary = {}
	for binding: Dictionary in _bindings:
		# Not the last frame's pose: a shot predicted since that frame is on this command too.
		var pose: Dictionary = _runtime.pose(actor_id, str(binding.hand))
		if not bool(pose.get("ok", false)):
			continue
		entry[str(pose.get("hand", ""))] = {
			"blend": float(pose.get("ads_blend", 0.0)),
			"shot_sequence": int(pose.get("shot_sequence", 0)),
			"definition_id": str(pose.get("definition_id", "")),
			"revision_digest": Contracts.revision_digest(str(pose.get("definition_revision", ""))),
		}
	if entry.is_empty():
		return
	_noted[sequence] = entry
	if _noted.size() > NOTED_COMMANDS:
		var oldest: Array = _noted.keys()
		oldest.sort()
		for index: int in (oldest.size() - NOTED_COMMANDS):
			_noted.erase(oldest[index])


## One record per hand, with what the correction is worth in degrees and millimetres of the
## gun's rest offset. Nothing is snapped: `advance` pays the blend error off over SETTLE_MS.
func reconcile(sequence: int, server_states: Array) -> Array[Dictionary]:
	var found: Array[Dictionary] = []
	if not configured or not _noted.has(sequence):
		return found
	var predicted: Dictionary = _noted[sequence]
	for value: Variant in server_states:
		if not (value is Dictionary):
			continue
		var state: Dictionary = value
		var hand: String = str(state.get("hand", ""))
		if not bool(state.get("ok", false)) or int(state.get("life", -1)) != life or not predicted.has(hand):
			continue
		var mine: Dictionary = predicted[hand]
		var error: float = float(state.get("ads_blend", 0.0)) - float(mine["blend"])
		var behind: int = int(state.get("shot_sequence", 0)) - int(mine["shot_sequence"])
		var differs: bool = int(state.get("revision_digest", 0)) != int(mine["revision_digest"])
		# Only a digest of no bake this client holds is a calibration difference.
		var server_definition: String = definition_for_digest(int(state.get("revision_digest", 0))) if differs else ""
		var behind_binding: bool = differs and not server_definition.is_empty()
		var mismatch: bool = differs and server_definition.is_empty()
		var worth: Dictionary = _correction_worth(hand, error) if absf(error) > SETTLE_TOLERANCE else {"deg": 0.0, "mm": 0.0}
		found.append({
			"hand": hand, "definition_id": str(mine["definition_id"]),
			"settle_deg": float(worth["deg"]), "settle_mm": float(worth["mm"]),
			"blend_error": error, "shots_behind": behind, "revision_mismatch": mismatch,
			"binding_behind": behind_binding, "server_definition_id": server_definition,
		})
		if behind_binding:
			counters.bindings_behind = int(counters.bindings_behind) + 1
		counters.reconciled = int(counters.reconciled) + 1
		counters.max_settle_deg = maxf(float(counters.max_settle_deg), float(worth["deg"]))
		counters.max_settle_mm = maxf(float(counters.max_settle_mm), float(worth["mm"]))
		counters.settle_deg_sum = float(counters.settle_deg_sum) + float(worth["deg"])
		counters.max_shots_behind = maxi(int(counters.max_shots_behind), absi(behind))
		if mismatch:
			counters.revision_mismatches = int(counters.revision_mismatches) + 1
		if absf(error) > SETTLE_TOLERANCE:
			counters.settles = int(counters.settles) + 1
			counters.max_blend_error = maxf(float(counters.max_blend_error), absf(error))
			var owed: float = error
			if _blend_error.has(hand):
				owed += float((_blend_error[hand] as Dictionary)["owed"])
			_blend_error[hand] = {"owed": owed, "rate": absf(owed) / SETTLE_MS}
	for key: Variant in _noted.keys():
		if int(key) <= sequence:
			_noted.erase(key)
	return found


## The bore as it stands against the bore with the correction in it, at the same lead. The
## runtime is restored exactly; `_settle` spends the correction, not this.
func _correction_worth(hand: String, delta: float) -> Dictionary:
	var still: Dictionary = {"deg": 0.0, "mm": 0.0}
	var before: Dictionary = _runtime.pose(actor_id, hand)
	if not _has_bore(before):
		return still
	var saved: Dictionary = _runtime.snapshot_state(actor_id)
	if not bool(saved.get("ok", false)) or not _runtime.correct_ads_blend(actor_id, hand, delta):
		return still
	var after: Dictionary = _runtime.pose(actor_id, hand)
	_runtime.restore_state(actor_id, saved)
	if not _has_bore(after):
		return still
	var mine: Transform3D = before["bores_eye"][0]
	var theirs: Transform3D = after["bores_eye"][0]
	return {
		"deg": rest_offset_degrees(mine, theirs),
		"mm": mine.origin.distance_to(theirs.origin) * 1000.0,
	}


static func _has_bore(pose: Dictionary) -> bool:
	if not bool(pose.get("ok", false)) or not (pose.get("bores_eye", null) is Array):
		return false
	var bores: Array = pose["bores_eye"]
	return not bores.is_empty() and bores[0] is Transform3D


func pending_settle() -> Dictionary:
	var owed: Dictionary = {}
	for hand: String in _blend_error:
		owed[hand] = float((_blend_error[hand] as Dictionary)["owed"])
	return owed


## A steady rate, so a whole correction is spent in SETTLE_MS whatever the frame rate, as the
## original ramps its view error out over `cg_errordecay` (cg_view.c:889-900).
func _settle(elapsed_ms: int) -> void:
	if _blend_error.is_empty():
		return
	for hand: String in _blend_error.keys():
		var entry: Dictionary = _blend_error[hand]
		var owed: float = float(entry["owed"])
		var step: float = signf(owed) * minf(absf(owed), float(entry["rate"]) * float(elapsed_ms))
		if absf(owed) <= SETTLE_TOLERANCE * 0.5 or not _runtime.correct_ads_blend(actor_id, hand, step):
			_blend_error.erase(hand)
			continue
		entry["owed"] = owed - step
		if absf(float(entry["owed"])) <= SETTLE_TOLERANCE * 0.5:
			_blend_error.erase(hand)


static func rest_offset_degrees(mine: Transform3D, theirs: Transform3D) -> float:
	var difference: Quaternion = mine.basis.get_rotation_quaternion().inverse() * theirs.basis.get_rotation_quaternion()
	return rad_to_deg(2.0 * atan2(Vector3(difference.x, difference.y, difference.z).length(), absf(difference.w)))


func _binding_key_for(bindings: Array[Dictionary]) -> String:
	var parts: Array[String] = []
	for binding: Dictionary in bindings:
		parts.append("%s/%s/%s/%s" % [str(binding.get("hand", "")), str(binding.get("instance_id", "")), str(binding.get("definition_id", "")), str(binding.get("action", ""))])
	parts.sort()
	return "|".join(parts)

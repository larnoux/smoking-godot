extends RefCounted
## Session-owned simulation aim state. Weapon permission and collision stay outside.

const Contracts = preload("res://scripts/domain/aim/aim_contracts.gd")
const Solver = preload("res://scripts/domain/aim/aim_pose_solver.gd")
const WeaponState = preload("res://scripts/domain/aim/weapon_aim_state.gd")

const RecoilTuning = preload("res://scripts/domain/aim/recoil_tuning.gd")
const DynamicAimPose = preload("res://scripts/domain/aim/dynamic_aim_pose.gd")
const Command = preload("res://scripts/domain/participants/participant_command.gd")
## The lead box the solver is calibrated for.
const FREE_AIM_LEAD := Vector2(Command.MAX_GUN_LEAD_YAW, Command.MAX_GUN_LEAD_PITCH)
const RECOIL_STRENGTH_MAX := RecoilTuning.STRENGTH_MAX
const RECOIL_RECOVERY_MIN := RecoilTuning.RECOVERY_MIN
const RECOIL_RECOVERY_MAX := RecoilTuning.RECOVERY_MAX
## Half a degree of slack over the data file's lag before a stock angle is clamped; the
## client's filter never exceeds the lag, so only a client not running it reaches this.
const DYNAMIC_STOCK_TOLERANCE_RAD: float = 0.008726646259971648

var _definitions: Dictionary = {}
var _actors: Dictionary = {}
var last_error: String = ""
## Empty refuses mode 2. {"stock_inertia": {hip_lag_deg, ads_lag_deg, ..., shoulder_ratio},
##  "settings": {weapon_id: pose settings}, "points": {weapon_id: {"front", "rear"}}}
var _dynamic: Dictionary = {}
## Dynamic stock angles `clamped` over the lag, and `refused` (not finite, or no record).
## Never reset by a life.
var dynamic_counters: Dictionary = {"clamped": 0, "refused": 0}
## 1 = original animation. Applied when a pose is solved, so snapshots and replay ignore it;
## every peer of one simulation must use the same value, and networked sessions leave it at 1.
var recoil_strength: float = 1.0
## 1 = original animation, 0.5 = twice as slow to settle. Same rules as `recoil_strength`.
var recoil_recovery: float = 1.0


func set_recoil_strength(value: float) -> void:
	recoil_strength = RecoilTuning.clamp_strength(value)


func set_recoil_recovery(value: float) -> void:
	recoil_recovery = RecoilTuning.clamp_recovery(value)


func configure(definitions: Dictionary) -> void:
	_definitions.clear()
	_dynamic.clear()
	_actors.clear()
	last_error = ""
	for key: Variant in definitions.keys():
		var definition: Variant = definitions[key]
		if not (definition is Dictionary) or str(key) != str(definition.get("definition_id", "")):
			last_error = "invalid definition identity: " + str(key)
			continue
		var error := Contracts.definition_error(definition)
		if not error.is_empty():
			last_error = str(key) + ": " + error
			continue
		_definitions[key] = (definition as Dictionary).duplicate(true)


## Takes `dynamic_aim_loader.gd` `runtime_inputs` (shapes as on `_dynamic`; a point may be
## null). A malformed pair is refused whole, leaving mode 2 refused.
func configure_dynamic(record: Dictionary, points: Dictionary) -> bool:
	_dynamic = {}
	var inertia: Variant = record.get("stock_inertia", null)
	var settings: Variant = record.get("settings", null)
	if not (inertia is Dictionary) or not (settings is Dictionary):
		last_error = "invalid dynamic aim record"
		return false
	for key: String in ["hip_lag_deg", "ads_lag_deg", "shoulder_ratio"]:
		var value: Variant = (inertia as Dictionary).get(key, null)
		if not (value is float or value is int) or not is_finite(float(value)) or float(value) < 0.0:
			last_error = "invalid dynamic aim inertia: " + key
			return false
	for weapon_id: Variant in points:
		var entry: Variant = points[weapon_id]
		if not (entry is Dictionary):
			last_error = "invalid dynamic aim points: " + str(weapon_id)
			return false
		for side: String in ["front", "rear"]:
			var point: Variant = (entry as Dictionary).get(side, null)
			if point != null and (not (point is Vector3) or not (point as Vector3).is_finite()):
				last_error = "invalid dynamic aim points: " + str(weapon_id)
				return false
	_dynamic = {"stock_inertia": (inertia as Dictionary).duplicate(true), "settings": (settings as Dictionary).duplicate(true), "points": points.duplicate(true)}
	return true


func is_dynamic_configured() -> bool:
	return not _dynamic.is_empty()


## The largest stock angle (radians) a dynamic intent may carry at `ads` (0 hip, 1 sights):
## the data file's lag there, plus DYNAMIC_STOCK_TOLERANCE_RAD.
func dynamic_stock_limit(ads: float) -> float:
	if _dynamic.is_empty():
		return 0.0
	var inertia: Dictionary = _dynamic["stock_inertia"]
	return deg_to_rad(lerpf(float(inertia["hip_lag_deg"]), float(inertia["ads_lag_deg"]), clampf(ads, 0.0, 1.0))) + DYNAMIC_STOCK_TOLERANCE_RAD


func bind_actor(actor_id: String, life: int, bindings: Array[Dictionary]) -> void:
	last_error = ""
	if actor_id.is_empty() or life < 0:
		last_error = "invalid actor identity"
		return
	if _actors.has(actor_id) and int((_actors[actor_id] as Dictionary)["life"]) != life:
		last_error = "actor life differs; call reset_life"
		return
	var next_bindings: Dictionary = {}
	var seen_instances: Dictionary = {}
	for binding: Dictionary in bindings:
		var hand := str(binding.get("hand", ""))
		var instance_id := str(binding.get("instance_id", ""))
		var definition_id := str(binding.get("definition_id", ""))
		var action := str(binding.get("action", ""))
		if not Contracts.HANDS.has(hand) or instance_id.is_empty() or next_bindings.has(hand) or seen_instances.has(instance_id):
			last_error = "invalid or duplicate hand/instance binding"
			return
		if not _definitions.has(definition_id) or str(_definitions[definition_id]["hand"]) != hand:
			last_error = "missing or mismatched definition: " + definition_id
			return
		if not Contracts.ACTIONS.has(action):
			last_error = "invalid weapon action"
			return
		next_bindings[hand] = binding.duplicate(true)
		seen_instances[instance_id] = true
	var actor: Dictionary = _actors[actor_id] if _actors.has(actor_id) else _new_actor(life)
	var instances: Dictionary = actor["instances"]
	for hand: String in next_bindings:
		var binding: Dictionary = next_bindings[hand]
		var instance_id: String = binding["instance_id"]
		var definition_id: String = binding["definition_id"]
		if instances.has(instance_id):
			var prior_id := str((instances[instance_id] as RefCounted).get("definition_id"))
			if str(_definitions[prior_id]["weapon_id"]) != str(_definitions[definition_id]["weapon_id"]):
				last_error = "instance weapon changed: " + instance_id
				return
	for hand: String in next_bindings:
		var binding: Dictionary = next_bindings[hand]
		var instance_id: String = binding["instance_id"]
		if not instances.has(instance_id):
			instances[instance_id] = WeaponState.new(instance_id, binding["definition_id"], _physical_profile(binding["definition_id"]))
		else:
			(instances[instance_id] as RefCounted).set("definition_id", binding["definition_id"])
			(instances[instance_id] as RefCounted).set("physical_profile", _physical_profile(binding["definition_id"]))
	actor["bindings"] = next_bindings
	_actors[actor_id] = actor


func advance_actor(actor_id: String, intent: Dictionary, elapsed_ms: int, tick: int) -> void:
	last_error = ""
	if not _actors.has(actor_id) or elapsed_ms < 0 or tick < 0:
		last_error = "unknown actor or negative simulation time"
		return
	var actor: Dictionary = _actors[actor_id]
	if tick < int(actor["tick"]) or (tick == int(actor["tick"]) and elapsed_ms > 0):
		last_error = "stale or duplicate aim tick"
		return
	var mode: Variant = intent.get("mode", null)
	var lead: Variant = intent.get("lead", null)
	var ads_held: Variant = intent.get("ads_held", null)
	var sight_hand: Variant = intent.get("sight_hand", null)
	if not (mode is int) or not [0, 1, 2].has(mode) or not Contracts.finite_vector2(lead) or not (ads_held is bool) or not (sight_hand is String) or not Contracts.HANDS.has(sight_hand):
		last_error = "invalid aim intent"
		return
	if not _valid_sight_motion(intent):
		last_error = "invalid sight motion"
		return
	if mode == 2:
		# Dynamic aim: the client's stock angle is trusted only within the cheap bounds.
		if _dynamic.is_empty():
			dynamic_counters.refused = int(dynamic_counters.refused) + 1
			last_error = "dynamic aim is not configured"
			return
		if not Contracts.finite_vector2(intent.get("stock", null)):
			dynamic_counters.refused = int(dynamic_counters.refused) + 1
			last_error = "invalid dynamic stock angle"
			return
	var bindings: Dictionary = actor["bindings"]
	var dual_pistols := _dual_pistols_bound(bindings)
	if bool(ads_held) and mode >= 1 and not dual_pistols and not bindings.has(sight_hand):
		last_error = "sight hand is not equipped"
		return
	var instances: Dictionary = actor["instances"]
	for instance_id: String in instances:
		var state: RefCounted = instances[instance_id]
		var definition_id: String = state.get("definition_id")
		if not _definitions.has(definition_id):
			last_error = "instance definition is unavailable"
			return
		var target := false
		for hand: String in bindings:
			var binding: Dictionary = bindings[hand]
			if str(binding["instance_id"]) == instance_id:
				target = not dual_pistols and mode >= 1 and bool(ads_held) and hand == sight_hand and Contracts.AIMABLE_ACTIONS.has(str(binding["action"]))
				break
		if not state.advance(_definitions[definition_id], target, elapsed_ms):
			last_error = "invalid instance state"
			return
	actor["intent"] = intent.duplicate(true)
	if mode == 2:
		(actor["intent"] as Dictionary)["stock"] = _bounded_stock(intent["stock"], instances)
	actor["tick"] = tick
	_actors[actor_id] = actor


func pose(actor_id: String, hand: String) -> Dictionary:
	if not _actors.has(actor_id):
		return {"ok": false, "error": "actor is not bound"}
	var actor: Dictionary = _actors[actor_id]
	var bindings: Dictionary = actor["bindings"]
	if not bindings.has(hand):
		return {"ok": false, "error": "hand is not equipped"}
	var intent: Dictionary = actor["intent"]
	var mode := int(intent["mode"])
	if mode != 1 and mode != 2:
		return {"ok": false, "error": "actor is not in V2 aim mode"}
	var binding: Dictionary = bindings[hand]
	var definition: Dictionary = _definitions[binding["definition_id"]]
	var state: RefCounted = actor["instances"][binding["instance_id"]]
	# Dynamic aim's lead may be wider than the calibrated box the solver knows; the solver
	# takes the bounded part and the dynamic stage the rest (DynamicAimPose.lead_correction).
	var lead: Vector2 = intent["lead"]
	var solved_lead: Vector2 = lead if mode == 1 else Vector2(clampf(lead.x, -FREE_AIM_LEAD.x, FREE_AIM_LEAD.x), clampf(lead.y, -FREE_AIM_LEAD.y, FREE_AIM_LEAD.y))
	# Validated once in configure(); the runtime's own copy cannot change.
	var solved := Solver.solve_validated(definition, solved_lead, state.get("ads_blend"), state.physical_recoil_transform(recoil_strength, recoil_recovery))
	if not bool(solved.get("ok", false)):
		return solved
	var points: Dictionary = definition.get("sight_points", {})
	if not points.is_empty():
		solved["front_in_asset"] = points.front
	if mode == 2:
		_apply_dynamic_stage(solved, str(definition["weapon_id"]), hand, lead, solved_lead, intent["stock"], points)
	var sample: Dictionary = intent.get("sight_motion", {})
	if hand == "single" and solved.ads_blend > 0.0 and not sample.is_empty() and Contracts.AIMABLE_ACTIONS.has(binding.action):
		_apply_pose_stage(solved, _sway_transform(solved, sample))
		solved["sway_applied"] = true
	solved["tick"] = int(actor["tick"])
	solved["actor_id"] = actor_id
	solved["life"] = int(actor["life"])
	solved["weapon_id"] = str(definition["weapon_id"])
	solved["instance_id"] = str(binding["instance_id"])
	solved["hand"] = hand
	solved["definition_id"] = str(binding["definition_id"])
	solved["definition_revision"] = str(definition["definition_revision"])
	# Unread by the solve: a predicting client compares it to count the kicks it applied.
	solved["shot_sequence"] = int(state.get("last_shot_sequence"))
	# Built fresh on every call and shared with nothing, so no copy is needed.
	return solved


func snapshot_discharge(actor_id: String, event: Dictionary, eye_world: Transform3D, max_distance_m: float) -> Dictionary:
	if not _actors.has(actor_id) or not Contracts.rigid_transform(eye_world) or not is_finite(max_distance_m) or max_distance_m <= 0.0:
		return {"ok": false, "error": "invalid actor, eye, or range"}
	var actor: Dictionary = _actors[actor_id]
	var hand: Variant = event.get("hand", null)
	var sequence: Variant = event.get("shot_sequence", null)
	var generation: Variant = event.get("generation", null)
	var alternate: Variant = event.get("alternate", null)
	var indices: Variant = event.get("barrel_indices", null)
	if not (hand is String) or not (sequence is int) or sequence <= 0 or not (generation is int) or generation < 0 or not (alternate is bool) or not (indices is Array) or (indices as Array).is_empty():
		return {"ok": false, "error": "malformed discharge event"}
	var bindings: Dictionary = actor["bindings"]
	if not bindings.has(hand):
		return {"ok": false, "error": "discharge hand is not equipped"}
	var binding: Dictionary = bindings[hand]
	var definition: Dictionary = _definitions[binding["definition_id"]]
	var instance_id := str(binding["instance_id"])
	if str(event.get("weapon_id", "")) != str(definition["weapon_id"]) or str(event.get("instance_id", "")) != instance_id:
		return {"ok": false, "error": "discharge weapon/instance mismatch"}
	var current_generation := int(actor["generation"])
	if current_generation >= 0 and current_generation != generation:
		return {"ok": false, "error": "stale match generation"}
	var state: RefCounted = actor["instances"][instance_id]
	if sequence <= int(state.get("last_shot_sequence")):
		return {"ok": false, "error": "stale or duplicate shot sequence"}
	if not Contracts.AIMABLE_ACTIONS.has(str(binding["action"])):
		return {"ok": false, "error": "weapon action is not fireable"}
	var aimed := pose(actor_id, hand)
	if not bool(aimed.get("ok", false)):
		return aimed
	var bores: Array = aimed["bores_eye"]
	var emitters: Array[Dictionary] = []
	var used: Dictionary = {}
	for index: Variant in indices:
		if not (index is int) or index < 0 or index >= bores.size() or used.has(index):
			return {"ok": false, "error": "invalid or duplicate barrel index"}
		used[index] = true
		emitters.append({"barrel_index": index, "bore_world": eye_world * (bores[index] as Transform3D)})
	var request := {
		"actor_id": actor_id,
		"life": int(actor["life"]),
		"generation": generation,
		"tick": int(actor["tick"]),
		"weapon_id": str(definition["weapon_id"]),
		"instance_id": instance_id,
		"hand": hand,
		"definition_revision": str(definition["definition_revision"]),
		"shot_sequence": sequence,
		"alternate": alternate,
		"eye_world": eye_world,
		"emitters": emitters,
		"max_distance_m": max_distance_m,
	}
	actor["generation"] = generation
	state.set("last_shot_sequence", sequence)
	var key := _discharge_key(request)
	actor["pending"][key] = request.duplicate(true)
	_actors[actor_id] = actor
	return {"ok": true, "request": request.duplicate(true)}


func apply_discharge_recoil(request: Dictionary) -> bool:
	last_error = ""
	var actor_id := str(request.get("actor_id", ""))
	if not _actors.has(actor_id):
		last_error = "unknown discharge actor"
		return false
	var actor: Dictionary = _actors[actor_id]
	if int(request.get("life", -1)) != int(actor["life"]) or int(request.get("generation", -2)) != int(actor["generation"]):
		last_error = "stale discharge identity"
		return false
	var key := _discharge_key(request)
	var pending: Dictionary = actor["pending"]
	if not pending.has(key):
		last_error = "duplicate or unknown recoil impulse"
		return false
	var issued: Dictionary = pending[key]
	if request != issued:
		last_error = "discharge request was altered"
		return false
	var instance_id := str(request.get("instance_id", ""))
	var instances: Dictionary = actor["instances"]
	if not instances.has(instance_id):
		last_error = "discharge instance is absent"
		return false
	var state: RefCounted = instances[instance_id]
	var source_definition_id := str(request.get("weapon_id", "")) + ":" + str(request.get("hand", ""))
	if not _definitions.has(source_definition_id):
		last_error = "discharge definition is absent"
		return false
	var definition: Dictionary = _definitions[source_definition_id]
	var current_definition_id: String = state.get("definition_id")
	if str(_definitions[current_definition_id]["weapon_id"]) != str(definition["weapon_id"]):
		last_error = "discharge instance weapon changed"
		return false
	if str(request.get("definition_revision", "")) != str(definition["definition_revision"]):
		last_error = "stale definition revision"
		return false
	state.add_discharge_recoil(bool(request["alternate"]))
	pending.erase(key)
	_actors[actor_id] = actor
	return true


## The kick of one accepted discharge, for a client predicting its own first-person pose; not a
## way to shoot, since only `snapshot_discharge` opens a pending request. Servers and sessions
## that own their simulation never call it.
func apply_predicted_recoil(actor_id: String, hand: String, instance_id: String, shot_sequence: int, alternate: bool) -> bool:
	last_error = ""
	if not _actors.has(actor_id) or shot_sequence <= 0:
		last_error = "unknown actor or invalid shot sequence"
		return false
	var actor: Dictionary = _actors[actor_id]
	var bindings: Dictionary = actor["bindings"]
	if not bindings.has(hand):
		last_error = "recoil hand is not equipped"
		return false
	var binding: Dictionary = bindings[hand]
	if str(binding["instance_id"]) != instance_id:
		last_error = "recoil instance is not the bound one"
		return false
	if not Contracts.AIMABLE_ACTIONS.has(str(binding["action"])) and str(binding["action"]) != "RELOAD":
		# RELOAD is allowed: the source accepts a shot on the tick a reload completes, and
		# this client's binding may still say reloading.
		last_error = "weapon action is not fireable"
		return false
	var state: RefCounted = actor["instances"][instance_id]
	if shot_sequence <= int(state.get("last_shot_sequence")):
		last_error = "stale or duplicate shot sequence"
		return false
	state.set("last_shot_sequence", shot_sequence)
	state.add_discharge_recoil(alternate)
	return true


## Lets a predicting client settle its ADS blend onto the server's after an action it learned
## late (a reload that dropped the sights). Presentation only: it opens no discharge and touches
## no calibration.
func correct_ads_blend(actor_id: String, hand: String, delta: float) -> bool:
	last_error = ""
	if not _actors.has(actor_id) or not is_finite(delta):
		last_error = "unknown actor or invalid blend correction"
		return false
	var actor: Dictionary = _actors[actor_id]
	var bindings: Dictionary = actor["bindings"]
	if not bindings.has(hand):
		last_error = "blend hand is not equipped"
		return false
	var state: RefCounted = actor["instances"][str((bindings[hand] as Dictionary)["instance_id"])]
	state.set("ads_blend", clampf(float(state.get("ads_blend")) + delta, 0.0, 1.0))
	return true


func reset_life(actor_id: String, life: int) -> void:
	last_error = ""
	if actor_id.is_empty() or life < 0:
		last_error = "invalid life reset"
		return
	_actors[actor_id] = _new_actor(life)


func snapshot_state(actor_id: String) -> Dictionary:
	if not _actors.has(actor_id):
		return {"ok": false, "error": "actor is not bound"}
	var actor: Dictionary = _actors[actor_id]
	var instances: Dictionary = {}
	for instance_id: String in actor["instances"]:
		instances[instance_id] = (actor["instances"][instance_id] as RefCounted).snapshot()
	return {
		"ok": true,
		"actor_id": actor_id,
		"life": int(actor["life"]),
		"generation": int(actor["generation"]),
		"tick": int(actor["tick"]),
		"intent": (actor["intent"] as Dictionary).duplicate(true),
		"bindings": (actor["bindings"] as Dictionary).duplicate(true),
		"instances": instances,
		"pending": (actor["pending"] as Dictionary).duplicate(true),
	}


func restore_state(actor_id: String, state: Dictionary) -> bool:
	last_error = ""
	if actor_id.is_empty() or not bool(state.get("ok", false)) or str(state.get("actor_id", "")) != actor_id:
		last_error = "invalid actor state identity"
		return false
	for key: String in ["life", "generation", "tick"]:
		if not (state.get(key, null) is int):
			last_error = "invalid state " + key
			return false
	if int(state["life"]) < 0 or int(state["generation"]) < -1 or int(state["tick"]) < -1:
		last_error = "negative state identity/time"
		return false
	var raw_instances: Variant = state.get("instances", null)
	var bindings: Variant = state.get("bindings", null)
	var intent: Variant = state.get("intent", null)
	var pending: Variant = state.get("pending", null)
	if not (raw_instances is Dictionary) or not (bindings is Dictionary) or not (intent is Dictionary) or not (pending is Dictionary):
		last_error = "malformed state containers"
		return false
	if not Contracts.finite_vector2(intent.get("lead", null)) or not [0, 1, 2].has(intent.get("mode", null)) or not (intent.get("ads_held", null) is bool) or not Contracts.HANDS.has(str(intent.get("sight_hand", ""))):
		last_error = "invalid restored intent"
		return false
	if not _valid_sight_motion(intent):
		last_error = "invalid restored sight motion"
		return false
	if intent.get("mode", null) == 2 and not Contracts.finite_vector2(intent.get("stock", null)):
		last_error = "invalid restored intent"
		return false
	var restored := _new_actor(int(state["life"]))
	restored["generation"] = int(state["generation"])
	restored["tick"] = int(state["tick"])
	restored["intent"] = (intent as Dictionary).duplicate(true)
	var new_instances: Dictionary = {}
	for key: Variant in raw_instances.keys():
		var instance_id := str(key)
		var entry: Variant = raw_instances[key]
		if not (entry is Dictionary) or str(entry.get("instance_id", "")) != instance_id:
			last_error = "invalid restored instance"
			return false
		var definition_id := str(entry.get("definition_id", ""))
		if not _definitions.has(definition_id):
			last_error = "restored definition is absent"
			return false
		var weapon_state: RefCounted = WeaponState.new(instance_id, definition_id, _physical_profile(definition_id))
		if not weapon_state.restore(entry):
			last_error = "invalid restored weapon state"
			return false
		new_instances[instance_id] = weapon_state
	var seen_bound: Dictionary = {}
	for hand: Variant in bindings.keys():
		var binding: Variant = bindings[hand]
		if not Contracts.HANDS.has(str(hand)) or not (binding is Dictionary) or str(binding.get("hand", "")) != str(hand):
			last_error = "invalid restored binding"
			return false
		var bound_instance := str(binding.get("instance_id", ""))
		var definition_id := str(binding.get("definition_id", ""))
		if bound_instance.is_empty() or seen_bound.has(bound_instance) or not new_instances.has(bound_instance) or not _definitions.has(definition_id) or str((new_instances[bound_instance] as RefCounted).get("definition_id")) != definition_id or str(_definitions[definition_id]["hand"]) != str(hand) or not Contracts.ACTIONS.has(str(binding.get("action", ""))):
			last_error = "invalid restored binding"
			return false
		seen_bound[bound_instance] = true
	for key: Variant in pending.keys():
		var request: Variant = pending[key]
		if not (request is Dictionary) or not _valid_pending_request(actor_id, restored, new_instances, request) or str(key) != _discharge_key(request):
			last_error = "invalid restored pending discharge"
			return false
	restored["instances"] = new_instances
	restored["bindings"] = (bindings as Dictionary).duplicate(true)
	restored["pending"] = (pending as Dictionary).duplicate(true)
	_actors[actor_id] = restored
	return true


## Limits at the most raised bound instance's blend this tick: the client filtered with the blend
## it saw a round trip earlier, and the slack covers the difference.
func _bounded_stock(stock: Vector2, instances: Dictionary) -> Vector2:
	var limit := dynamic_stock_limit(0.0)
	for instance_id: String in instances:
		limit = maxf(limit, dynamic_stock_limit(float((instances[instance_id] as RefCounted).get("ads_blend"))))
	if stock.length() <= limit:
		return stock
	dynamic_counters.clamped = int(dynamic_counters.clamped) + 1
	return stock.limit_length(limit)


## Lays dynamic aim's pose stages over the model and every bore, so shots, the recoil base,
## the muzzle and the bore markers all follow it.
func _apply_dynamic_stage(solved: Dictionary, weapon_id: String, hand: String, lead: Vector2, solved_lead: Vector2, stock: Vector2, points: Dictionary) -> void:
	if points.is_empty():
		points = (_dynamic["points"] as Dictionary).get(weapon_id, {})
	var settings: Dictionary = (_dynamic["settings"] as Dictionary).get(weapon_id, DynamicAimPose.ORIGINAL)
	var motion := {"lead": lead, "bounded_lead": solved_lead, "stock": stock,
		"shoulder_ratio": float((_dynamic["stock_inertia"] as Dictionary)["shoulder_ratio"])}
	var base: Transform3D = solved["asset_to_eye"]
	var stage: Transform3D = DynamicAimPose.transform(base, weapon_id, hand, float(solved["ads_blend"]), motion,
		points.get("front", null), points.get("rear", null), settings)
	_apply_pose_stage(solved, stage)
	solved["aim_dynamic"] = true


static func _valid_sight_motion(intent: Dictionary) -> bool:
	var sample: Variant = intent.get("sight_motion", {})
	if not sample is Dictionary:
		return false
	if sample.is_empty():
		return true
	return Contracts.finite_vector3(sample.get("angles")) and Contracts.finite_vector3(sample.get("push")) \
		and sample.get("eye_basis") is Basis and Contracts.rigid_transform(Transform3D(sample.eye_basis, Vector3.ZERO))


## Apply the same movement-command sample to presentation and to every
## pre-recoil event. The pivot is fixed in eye space, independent of the camera.
func _sway_transform(solved: Dictionary, sample: Dictionary) -> Transform3D:
	var blend: float = solved.ads_blend
	var angles: Vector3 = sample.angles * blend
	var eye: Basis = sample.eye_basis
	var turn := eye.inverse() * Basis.from_euler(eye.get_euler()
		+ Vector3(-deg_to_rad(angles.x), deg_to_rad(angles.y), -deg_to_rad(angles.z)))
	var push: Vector3 = (eye.inverse() * sample.push) * blend
	var pivot := Vector3(0.0, 0.0, 2.0 / 32.0)
	return Transform3D(turn, pivot + push - turn * pivot)


static func _apply_pose_stage(solved: Dictionary, stage: Transform3D) -> void:
	solved["asset_to_eye"] = stage * (solved["asset_to_eye"] as Transform3D)
	var bores: Array[Transform3D] = []
	for bore: Transform3D in solved["bores_eye"]:
		bores.append(stage * bore)
	solved["bores_eye"] = bores


## Read-only, so every instance of the weapon shares it; null without one.
func _physical_profile(definition_id: String) -> RecoilProfile:
	return (_definitions[definition_id] as Dictionary).get("physical_recoil", null)


func _new_actor(life: int) -> Dictionary:
	return {
		"life": life,
		"generation": -1,
		"tick": -1,
		"intent": {"mode": 0, "lead": Vector2.ZERO, "ads_held": false, "sight_hand": "single"},
		"bindings": {},
		"instances": {},
		"pending": {},
	}


func _dual_pistols_bound(bindings: Dictionary) -> bool:
	if not bindings.has("left") or not bindings.has("right"):
		return false
	var left: Dictionary = bindings["left"]
	var right: Dictionary = bindings["right"]
	if str(left["instance_id"]) == str(right["instance_id"]):
		return false
	for binding: Dictionary in [left, right]:
		var definition_id := str(binding["definition_id"])
		if not _definitions.has(definition_id) or not bool((_definitions[definition_id] as Dictionary).get("akimbo", false)):
			return false
	return true


func _discharge_key(request: Dictionary) -> String:
	return "%d:%s:%d:%s:%d" % [int(request.get("generation", -1)), str(request.get("actor_id", "")), int(request.get("life", -1)), str(request.get("instance_id", "")), int(request.get("shot_sequence", -1))]


func _valid_pending_request(actor_id: String, actor: Dictionary, instances: Dictionary, request: Dictionary) -> bool:
	for key: String in ["life", "generation", "tick", "shot_sequence"]:
		if not (request.get(key, null) is int):
			return false
	if str(request.get("actor_id", "")) != actor_id or int(request["life"]) != int(actor["life"]) or int(request["generation"]) != int(actor["generation"]):
		return false
	if int(request["tick"]) < 0 or int(request["tick"]) > int(actor["tick"]) or int(request["shot_sequence"]) <= 0:
		return false
	var instance_id := str(request.get("instance_id", ""))
	if not instances.has(instance_id):
		return false
	var weapon_state: RefCounted = instances[instance_id]
	if int(request["shot_sequence"]) > int(weapon_state.get("last_shot_sequence")):
		return false
	var current_definition_id: String = weapon_state.get("definition_id")
	var request_definition_id := str(request.get("weapon_id", "")) + ":" + str(request.get("hand", ""))
	if not _definitions.has(request_definition_id):
		return false
	var definition: Dictionary = _definitions[request_definition_id]
	if str(_definitions[current_definition_id]["weapon_id"]) != str(definition["weapon_id"]):
		return false
	if str(request.get("weapon_id", "")) != str(definition["weapon_id"]) or str(request.get("hand", "")) != str(definition["hand"]) or str(request.get("definition_revision", "")) != str(definition["definition_revision"]):
		return false
	if not (request.get("alternate", null) is bool) or not Contracts.rigid_transform(request.get("eye_world", null)):
		return false
	var range: Variant = request.get("max_distance_m", null)
	if not (range is float or range is int) or not is_finite(float(range)) or float(range) <= 0.0:
		return false
	var emitters: Variant = request.get("emitters", null)
	if not (emitters is Array) or (emitters as Array).is_empty():
		return false
	var used: Dictionary = {}
	for emitter: Variant in emitters:
		if not (emitter is Dictionary) or not (emitter.get("barrel_index", null) is int):
			return false
		var index: int = emitter["barrel_index"]
		if index < 0 or index >= (definition["bores_metric"] as Array).size() or used.has(index) or not Contracts.rigid_transform(emitter.get("bore_world", null)):
			return false
		used[index] = true
	return true

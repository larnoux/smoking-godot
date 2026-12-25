## Presents one match source in the 3D world: character views, hit feedback, the owner's weapon,
## combat audio, impacts, debris and projectiles. It reads the source (`match_source.gd`) and its
## own configuration, never the session or the HUD.
class_name MatchPresenter
extends Node3D

const MatchSource = preload("res://scripts/gameplay/contracts/match_source.gd")
const Gametype = preload("res://scripts/domain/modes/gametype.gd")
const ParticipantReplica = preload("res://scripts/domain/participants/participant_replica.gd")
const MovementSettingsLoader = preload("res://scripts/adapters/movement/movement_settings_loader.gd")
const OriginalCharacterView = preload("res://scripts/presentation/characters/original_character_view.gd")
const ArsenalWeaponView = preload("res://scripts/presentation/loadouts/arsenal_weapon_view.gd")
const ArsenalCatalogue = preload("res://scripts/adapters/loadouts/arsenal_catalogue.gd")
const GraphicsSettings = preload("res://scripts/adapters/graphics/graphics_settings.gd")
const ImpactView = preload("res://scripts/presentation/weapons/original_impact_view.gd")
const MissileView = preload("res://scripts/presentation/weapons/missile_world_view.gd")
const MatchAudio = preload("res://scripts/presentation/match/match_audio.gd")
const MatchOwnerWeapon = preload("res://scripts/presentation/match/match_owner_weapon.gd")
const MatchBodyPoser = preload("res://scripts/presentation/match/match_body_poser.gd")
const MatchShadows = preload("res://scripts/presentation/match/match_shadows.gd")
const MatchWorldProps = preload("res://scripts/presentation/match/match_world_props.gd")
const PresenterOptions = preload("res://scripts/presentation/match/presenter_options.gd")
const ActorHitFeedback = preload("res://scripts/presentation/match/actor_hit_feedback.gd")
const BreakableDebris = preload("res://scripts/presentation/maps/breakable_debris.gd")
const MapEntityBody = preload("res://scripts/adapters/maps/map_entity_body.gd")
const BreakableAudio = preload("res://scripts/presentation/maps/breakable_audio.gd")
const ItemCatalogue = preload("res://scripts/domain/items/item_catalogue.gd")
const SourceSpace = preload("res://scripts/adapters/combat/source_space.gd")
const MapModelLightingTags = preload("res://scripts/presentation/maps/map_model_lighting_tags.gd")
const DeathPresentation = preload("res://scripts/presentation/death/death_presentation.gd")
const DeathRecord = preload("res://scripts/domain/death/death_record.gd")
const GunSmoke = preload("res://scripts/presentation/weapons/gun_smoke.gd")
const MuzzleFlash = preload("res://scripts/presentation/weapons/muzzle_flash.gd")
const SmokeProfiles = preload("res://scripts/domain/smoke/smoke_profiles.gd")
const SmokeLight = preload("res://scripts/presentation/smoke/smoke_light.gd")
const WorldCapsuleShadows = preload("res://scripts/presentation/shadows/world_capsule_shadows.gd")
const PUFF_MEMORY := 64
## The head is under. The muzzle sits at the eye, so it is in water (CG_MakeSmokePuff tests the shot's origin).
const MUZZLE_UNDER_WATER_LEVEL := 3

## bg_public.h MINS_Z: the origin, where the original samples a player's light, is 24 units above their feet.
const PLAYER_LIGHT_HEIGHT: float = 24.0 / 32.0

## EV_BUILD_TURRET / EV_DISM_TURRET (cg_event.c:1327-1334).
const GATLING_BUILD_SOUND: String = "sound/weapons/gatling_build.wav"
const GATLING_DISM_SOUND: String = "sound/weapons/gatling_dism.wav"

var source: Object = null
var owner_id: String = ""
var world_parent: Node3D = null
var owner_actor: Node3D = null
var configured: bool = false
var configure_error: String = ""
var original_view_count: int = 0
var presentation_warning: String = ""
var paused: bool = false
var poser: MatchBodyPoser

var views: Dictionary = {}
var hit_feedback: Dictionary = {}
var owner_weapon: MatchOwnerWeapon
## Declared `Node3D` because suites hand the presenter stand-ins.
var weapon_view: Node3D:
	get:
		return owner_weapon.weapon_view
	set(value):
		owner_weapon.weapon_view = value
var audio: MatchAudio = MatchAudio.new()
var weapon_audio: Node:
	get:
		return audio.weapon_audio
	set(value):
		audio.weapon_audio = value
var dual_audio: Node:
	get:
		return audio.dual_audio
	set(value):
		audio.dual_audio = value
var impact_view: Node3D = null
## Null on a local match, whose `projectile_world.gd` already draws the thrown weapons.
var missile_view: Node3D = null
var impact_audio: Node3D:
	get:
		return audio.impact_audio
	set(value):
		audio.impact_audio = value
var other_weapon_sound_random: RandomNumberGenerator:
	get:
		return audio.other_weapon_sound_random
var unknown_sound_weapons: Dictionary:
	get:
		return audio.unknown_sound_weapons
var pickup_audio: Node3D:
	get:
		return audio.pickup_audio
var breakable_debris: Node3D = null
var breakable_audio: Node3D = null
var water_audio: Node3D:
	get:
		return audio.water_audio
var footstep_audio: Node3D:
	get:
		return audio.footstep_audio
var landing_audio: Node3D:
	get:
		return audio.landing_audio
## Presentation's own stream, never a gameplay one.
var hit_shake_random: RandomNumberGenerator = RandomNumberGenerator.new()
## Water and footstep cues come from the owner's predicted body; the server's copy is dropped.
var owner_cues_predicted: bool = false
var audio_monitor: Node:
	get:
		return audio.audio_monitor
var death: DeathPresentation = null
var counters: Dictionary = {
	"views_loaded": 0, "unnamed_characters": 0, "aim_poses_applied": 0, "aim_poses_rejected": 0,
	"breaks_presented": 0, "events": 0,
	"round_marks_cleared": 0,
	"weapon_switches": 0, "weapon_switches_predicted": 0, "weapon_switch_corrections": 0,
	"landings_presented": 0, "owner_landings_dropped": 0, "hit_shakes": 0,
}

var _actor_nodes: Dictionary = {}
var _anchors: Dictionary = {}
var _own_anchors: Dictionary = {}
## Lets a player first seen dead lie where the replica says, not at the world origin.
var _placed_anchors: Dictionary = {}
## id -> [death_anim, died_at_ms, now_ms, clock_ms] for a late joiner's corpse whose view is loading.
var _pending_corpses: Dictionary = {}
var _pending_bodies: Dictionary = {}
## The respawn event can arrive before the snapshot that has them standing, and that stale
## replica must not lay the corpse down again.
var _ended_deaths: Dictionary = {}
## Each player whose body `SetTeam` already left in the queue. Their live actor is hidden, or they would
## lie there twice.
var _promoted_hidden: Dictionary = {}
var _seen_round: int = 0
var _round_known: bool = false
var _pending_views: Array[String] = []
var _slept_views: Dictionary = {}
var _view_characters: Dictionary = {}
## The match record is built afresh on every read, and a bag changes hands at a kill or a pickup.
const BAG_POLL_MS: int = 100
## Taken from `match_replica.bag_slot`, because `PW_GOLD` is public in the original.
var _bag_carrier_id: String = ""
var _bag_age_ms: int = BAG_POLL_MS
var _gun_smoke: Node3D = null
var _puffed_order: Array[String] = []
var _puffed_keys: Dictionary = {}
const GUNSMOKE_MODES: Array[String] = ["original", "simulated", "single_puff"]
var _gunsmoke_mode: String = "original"
var _gunsmoke_mode_chosen: bool = false
var _simulated_smoke: SimulatedGunSmoke = null
var simulated_standin: String = ""
var simulated_smoke_build: Dictionary = {}
var simulated_probe_rays: int = 0
var simulated_probe_usec: int = 0
var _smoked_keys: Dictionary = {}
var _smoked_order: Array[String] = []
var _owner_aim_projection: bool = false
var _weapon_recipes: Array[Dictionary] = []
var world_props: MatchWorldProps = MatchWorldProps.new(audio.inspect_owner_sound, _listening_camera)
var world_gatlings: Dictionary:
	get:
		return world_props.world_gatlings
var world_items: Dictionary:
	get:
		return world_props.world_items
## Static, because the cache it warms is static. A capture turns it off before the match is built.
static var world_item_prewarm_enabled: bool = true
## With `gatling_list()` every gun, the owner's included, is drawn from the host's record and the
## weapon view only hides the owner's carried Gatling.
var _draws_world_guns: bool = false
var _draws_world_items: bool = false
var _draws_missiles: bool = true
var _broken_entities: Dictionary = {}
var _world_nodes: Array[Node] = []
var _lean_profile := MovementSettingsLoader.profile()
## Its claim is decided once per entry (see the design doc), because a body cannot change species.
var _character_kit: RefCounted = null
var _view_kits: Dictionary = {}
var owner_body_visible: bool = false
var spectating: bool = false
## The followed client of `SPECTATOR_FOLLOW`, or "".
var followed_id: String = ""
## The world layers, not the bodies.
var floor_probe_mask: int = 1
var _options_floor_probe: Variant = null
var _options_graphics: Dictionary = {}
## Null draws the marks at full brightness.
var _options_light_grid: Variant = null
var shadow_glue: MatchShadows
var shadows: String:
	get:
		return shadow_glue.shadows
	set(value):
		shadow_glue.shadows = value
## As `sync_owner_weapon` last read it, one frame behind.
var _owner_spawned: bool = true
## A fresh copy each read, so `_take_owner_stance` may write into it.
var _owner_read: ParticipantReplica = null
var _floor_query: PhysicsRayQueryParameters3D = null
var interpolate_bodies: bool = false:
	set(value):
		if value == interpolate_bodies:
			return
		interpolate_bodies = value
		_follow_body_interpolation()
var body_placements: int = 0
var bodies_placed: int = 0
var _tick_from: Dictionary = {}
## A snap or a jump drops the entry, so no body is swept from its old life or across a teleport.
var _tick_before: Dictionary = {}
var _snap_ids: Dictionary = {}
var _placed_views: Dictionary = {}


func _init() -> void:
	owner_weapon = MatchOwnerWeapon.new(views, counters, audio, func() -> String: return owner_id,
		_live_owner_actor, func() -> bool: return configured,
		func(overlay: Node) -> void: add_child(overlay), _tell_weapon_view_gunsmoke, _gun_light_share,
		func() -> bool: return _owner_water_level() >= MUZZLE_UNDER_WATER_LEVEL, _note_owner_read)
	poser = MatchBodyPoser.new(views, _anchors, hit_feedback, _view_kits, _lean_profile,
		func() -> Viewport: return get_viewport() if is_inside_tree() else null)
	shadow_glue = MatchShadows.new(views, _pending_views, _promoted_hidden, _own_anchors, _world_nodes,
		_add_world_node, _free_world_node, _place_anchor, poser.present_body)


## Returns "" or why it refused; a refused presenter stays inert. Call `load_next_view` until
## nothing is pending, so no model loads lazily during play.
func configure(match_source: Object, options: Dictionary = {}) -> String:
	if configured:
		return _refuse("presenter_already_configured")
	var missing: Array[String] = MatchSource.missing(match_source)
	if not missing.is_empty():
		return _refuse("source does not conform to the match source contract: " + ", ".join(missing))
	var given: PresenterOptions = PresenterOptions.from_dictionary(options)
	if given.world_parent == null:
		return _refuse("world_parent must be a Node3D")
	source = match_source
	world_parent = given.world_parent
	owner_actor = given.owner_actor
	_actor_nodes = given.actor_nodes
	_owner_aim_projection = given.owner_aim_projection
	owner_cues_predicted = given.owner_cue_prediction
	_character_kit = given.character_kit
	_options_floor_probe = given.floor_probe
	_options_light_grid = given.light_grid
	_options_graphics = given.graphics
	shadow_glue.options_sun_shadows = given.sun_shadows
	shadow_glue.live_shadows_withheld = given.live_shadows_withheld
	if given.floor_probe_mask_given:
		floor_probe_mask = given.floor_probe_mask
	owner_id = str(source.call("owner_id"))
	_draws_world_guns = MatchSource.offers(source, "gatling_list")
	_draws_world_items = MatchSource.offers(source, "item_list")
	world_props.attach(world_parent, source, _draws_world_guns, _draws_world_items)
	_draws_missiles = not given.missiles_drawn_by_source
	_weapon_recipes = ArsenalCatalogue.recipes()
	owner_weapon.attach(source, world_parent, _weapon_recipes, _owner_aim_projection, _draws_world_guns)
	_build_effects()
	if given.breakables:
		_build_breakables(given.map_resolver as RefCounted)
	var roster: Array[String] = []
	roster.assign(source.call("participant_ids"))
	for id: String in roster:
		_ensure_entry(id)
	owner_weapon.build(_options_light_grid)
	shadow_glue.attach(world_parent, death)
	# Attach the hook before the live node, because the node's receiver variant goes on top of the hook's.
	shadow_glue.attach_shadow_hook(_options_light_grid)
	if shadow_glue.shadows == "live":
		shadow_glue.begin_sun_shadows(given.map_arena, _live_owner_actor(), owner_id)
	shadow_glue.update_blob()
	add_to_group(GraphicsSettings.LIVE_GROUP)
	# Warm the decals now rather than on the first hit. Nothing can have replaced the view inside `configure`.
	(impact_view as ImpactView).warm_decals()
	source.connect("combat_event", _on_combat_event)
	source.connect("participant_respawned", _on_participant_respawned)
	source.connect("match_finished", _on_match_finished)
	world_props.prewarm_item_views(world_item_prewarm_enabled)
	configured = true
	configure_error = ""
	if _gunsmoke_mode == "simulated":
		_build_simulated_smoke()
	if interpolate_bodies:
		_follow_body_interpolation()
	return ""


func _refuse(reason: String) -> String:
	configure_error = reason
	push_error("MatchPresenter refused: " + reason)
	return reason


func _build_effects() -> void:
	audio.build(self, owner_id)
	hit_shake_random.randomize()
	var impacts: ImpactView = ImpactView.new()
	impact_view = impacts
	impacts.name = "SharedImpactView"
	impacts.defer_marks = true
	# Through `audio` at the moment of the sound, so a bank a suite put in its place hears it.
	impacts.sound_requested.connect(func(source_path: String, at: Vector3) -> void: audio.present_world_sound(source_path, at))
	_add_world_node(impacts)
	if _draws_missiles:
		missile_view = MissileView.new()
		missile_view.name = "DrawnMissileWorld"
		missile_view.set("recipes", _weapon_recipes)
		_add_world_node(missile_view)
	death = DeathPresentation.new()
	death.name = "DeathPresentation"
	# Read once, because turning ragdolls on mid-round would leave the bodies lying in the other style.
	var graphics: Dictionary = _graphics_settings()
	death.ragdoll_corpses = bool(GraphicsSettings.read(graphics, GraphicsSettings.KEY_RAGDOLL_CORPSES))
	death.ragdoll_layout = int(GraphicsSettings.read(graphics, GraphicsSettings.KEY_RAGDOLL_PIECES))
	death.ragdoll_seconds = float(GraphicsSettings.read(graphics, GraphicsSettings.KEY_RAGDOLL_SECONDS))
	death.ragdoll_wakes = bool(GraphicsSettings.read(graphics, GraphicsSettings.KEY_RAGDOLL_WAKES))
	if not _gunsmoke_mode_chosen:
		_gunsmoke_mode = str(GraphicsSettings.read(graphics, GraphicsSettings.KEY_GUNSMOKE))
	set_enhanced_muzzle_light(bool(GraphicsSettings.read(graphics, GraphicsSettings.KEY_ENHANCED_MUZZLE_LIGHT)))
	set_sight_blur(bool(GraphicsSettings.read(graphics, GraphicsSettings.KEY_SIGHT_BLUR)))
	set_gun_bob(bool(GraphicsSettings.read(graphics, GraphicsSettings.KEY_GUN_BOB)))
	_apply_weapon_lighting(graphics, true)
	# Applied once the roster's views exist, because the blob and the live node read the views as casters.
	shadow_glue.shadows = MatchShadows.shadows_value(str(GraphicsSettings.read(graphics, GraphicsSettings.KEY_SHADOWS)))
	impacts.decal_seconds = float(GraphicsSettings.read(graphics, GraphicsSettings.KEY_DECAL_SECONDS))
	impacts.decal_budget = int(GraphicsSettings.read(graphics, GraphicsSettings.KEY_DECAL_BUDGET))
	impacts.blood_budget = int(GraphicsSettings.read(graphics, GraphicsSettings.KEY_BLOOD_BUDGET))
	var grid: Variant = _options_light_grid
	impacts.light_grid = grid as RefCounted if grid is RefCounted else null
	_add_world_node(death)
	if _options_floor_probe is Callable:
		death.configure(_options_floor_probe)
	else:
		death.configure(_world_floor_probe)
	# Bodies are frozen copies of animated parts, so they take no marks either.
	impacts.exclude_from_decals(death.corpses)
	owner_weapon.select_first_family()


## `func_breakable_die` sends one `EV_FUNCBREAKABLE`, which the client turns into debris and a
## material sound. A missing private gib lane leaves both nodes inert.
func _build_breakables(resolver: RefCounted) -> void:
	breakable_audio = BreakableAudio.new()
	breakable_audio.name = "BreakableAudio"
	_add_world_node(breakable_audio)
	audio.watch(breakable_audio)
	breakable_debris = BreakableDebris.new()
	breakable_debris.name = "BreakableDebris"
	_add_world_node(breakable_debris)
	var debris_error: String = str(breakable_debris.call("configure", resolver))
	if not debris_error.is_empty():
		push_warning("breakable debris unavailable: %s" % debris_error)
	breakable_debris.connect("sound_requested", Callable(breakable_audio, "present_sound"))


## Moves the owner after `configure` (a dead player who drives a bot). The old gun leaves the tree
## at once, so there is never a second.
func set_view_owner(id: String, actor: Node3D) -> bool:
	if not configured or id.is_empty() or id == owner_id or not views.has(id):
		return false
	var previous: String = owner_id
	owner_weapon.release()
	owner_id = id
	owner_actor = actor if is_instance_valid(actor) else null
	owner_weapon.drawn_poses.clear()
	# They are playing again, whoever they were, so the watch that hid the old owner's gun does not carry over.
	spectating = false
	owner_weapon.event_reload_phase = ""
	owner_weapon.was_reloading = false
	reset_aim_generation()
	audio.reset_owner_weapon()
	owner_weapon.build(_options_light_grid)
	if views.has(previous):
		shadow_glue.set_sun_only(previous, false)
		(views[previous] as Node3D).visible = _body_drawn(previous)
		shadow_glue.shadow_when_hidden(previous, false)
		(hit_feedback[previous] as Node).call("reset_actor", _victim_kind(previous))
	shadow_glue.set_sun_only(id, false)
	(views[id] as Node3D).visible = false
	(hit_feedback[id] as Node).call("reset_actor", _victim_kind(id))
	shadow_glue.follow_owner_sun_shadow(_live_owner_actor(), owner_id)
	var owner_replica: ParticipantReplica = source.call("replica_of", id, true)
	owner_weapon.set_weapon_visible(owner_replica.alive, owner_body_visible, spectating)
	return true


func _kit_for(id: String) -> RefCounted:
	if _character_kit == null:
		return null
	if _character_kit.has_method("dresses") and not bool(_character_kit.call("dresses", id, id == owner_id)):
		return null
	return _character_kit


func _ensure_entry(id: String) -> void:
	if id.is_empty() or views.has(id):
		return
	var anchor: Node3D = _actor_nodes.get(id) as Node3D
	if not is_instance_valid(anchor):
		anchor = Node3D.new()
		anchor.name = "View_" + id
		_add_world_node(anchor)
		_own_anchors[id] = true
	_anchors[id] = anchor
	var kit: RefCounted = _kit_for(id)
	if kit != null:
		_view_kits[id] = kit
	var view: Node3D = kit.call("make_view") as Node3D if kit != null else OriginalCharacterView.new()
	view.name = "OriginalCharacterView" if kit == null else "CharacterView"
	anchor.add_child(view)
	# Lit from the light grid at the player's origin, not their feet.
	view.add_to_group(MapModelLightingTags.GROUP)
	view.set_meta(MapModelLightingTags.META_LIGHT_HEIGHT, PLAYER_LIGHT_HEIGHT)
	# Its parts animate, so their mesh data is a rest pose and takes no marks.
	if impact_view.has_method("exclude_from_decals"):
		impact_view.exclude_from_decals(view)
	if id == owner_id or _own_anchors.has(id):
		view.visible = false
	views[id] = view
	shadow_glue.add_caster_view(view)
	var feedback := ActorHitFeedback.new()
	# The death voice is the death event's, matched to its clip.
	feedback.death_voice_enabled = false
	_add_world_node(feedback)
	hit_feedback[id] = feedback
	_pending_views.append(id)


func _add_world_node(node: Node) -> void:
	world_parent.add_child(node)
	_world_nodes.append(node)


func _exit_tree() -> void:
	# Release both before the nodes are queued, which stay in the tree until the next idle frame. Release
	# the live node first, because its receiver variant sits on the hook's and the hook's detach would not recognise it.
	shadow_glue.release_sun_shadows(true)
	shadow_glue.release_shadow_hook(true)
	for node: Node in _world_nodes:
		if is_instance_valid(node) and not node.is_queued_for_deletion():
			node.queue_free()
	_world_nodes.clear()
	world_props.free_all()


func pending_view_count() -> int:
	var vacant_ids: Dictionary = _vacant_ids()
	var count: int = 0
	for id: String in _pending_views:
		if not _sleeps_unloaded(id, vacant_ids):
			count += 1
	return count


## Read fresh and never held, because the source rebuilds it at a restart.
func _vacant_ids() -> Dictionary:
	var held: Variant = source.get("vacant") if is_instance_valid(source) else null
	return held as Dictionary if held is Dictionary else {}


## A sleeping bot loads the frame it wakes. An empty human seat keeps its preload, because somebody is on their way.
func _sleeps_unloaded(id: String, vacant_ids: Dictionary) -> bool:
	return vacant_ids.has(id) and id.begins_with("bot_")


## A corpse keeps the model it fell in until the player's respawn, so an admin's swap never lands mid-death.
func _restyle_view(id: String, replica: ParticipantReplica) -> bool:
	if replica.character_id.is_empty() or not _view_characters.has(id) or _view_characters[id] == replica.character_id:
		return false
	if _view_kits.has(id) or death.is_dead(id) or not replica.alive or _pending_views.has(id):
		return false
	var view: Node3D = views[id]
	_view_characters[id] = replica.character_id
	if not bool(view.call("configure", replica.character_id, "blue")):
		presentation_warning = "Original character assets unavailable; %s kept no model. %s" % [id, str(view.get("status"))]
		return true
	(hit_feedback[id] as Node).call("configure", view)
	counters.views_loaded = int(counters.views_loaded) + 1
	return true


## Microseconds taken, or -1 when no pending participant names a model yet.
func load_next_view() -> int:
	var vacant_ids: Dictionary = _vacant_ids()
	for id: String in _pending_views:
		if _sleeps_unloaded(id, vacant_ids):
			continue
		var replica: ParticipantReplica = source.call("replica_of", id, false)
		if replica.character_id.is_empty():
			continue
		var started_us: int = Time.get_ticks_usec()
		_load_view(id, replica.character_id)
		return Time.get_ticks_usec() - started_us
	return -1


func _load_view(id: String, character_id: String) -> void:
	_pending_views.erase(id)
	var view: Node3D = views[id]
	var kit: RefCounted = _view_kits.get(id) as RefCounted
	var loaded: bool = bool(kit.call("load_view", view, character_id)) if kit != null else bool(view.call("configure", character_id, "blue"))
	_view_characters[id] = character_id
	if loaded:
		original_view_count += 1
		# Join the blob casters whatever the setting. With live shadows on, no blob reads the group.
		view.add_to_group(WorldCapsuleShadows.CASTER_GROUP)
	elif presentation_warning.is_empty():
		presentation_warning = "Original character assets unavailable; diagnostic uses collision-only actors. %s: %s" % [id, str(view.get("status"))]
	counters.views_loaded = int(counters.views_loaded) + 1
	(hit_feedback[id] as Node).call("configure", view)
	death.view_loaded(id)
	if _pending_bodies.has(id):
		var waiting: Array = _pending_bodies[id]
		_pending_bodies.erase(id)
		for entry: Array in waiting:
			show_queued_body(id, entry[0] as RefCounted, int(entry[1]) + death.clock_ms - int(entry[2]))
	if _pending_corpses.has(id):
		var corpse: Array = _pending_corpses[id]
		_pending_corpses.erase(id)
		# The time spent loading counts, so the clip and the body's age are that much further on.
		show_corpse(id, int(corpse[0]), int(corpse[1]), int(corpse[2]) + death.clock_ms - int(corpse[3]))


## Reads each other participant's public half once and the owner's whole replica once; nothing else.
func advance(elapsed_ms: int) -> void:
	if not configured:
		return
	var elapsed: int = maxi(1, elapsed_ms)
	FrameProfiler.begin(&"visuals/characters")
	var loaded_this_frame: bool = false
	var now_ms: int = -1
	audio.advance(elapsed)
	_poll_bag_carrier(elapsed)
	poser.begin_frame(owner_id, followed_id, _bag_carrier_id, death)
	var vacant_ids: Dictionary = _vacant_ids()
	for id: String in views:
		var listening: bool = id == owner_id and not owner_id.is_empty()
		if listening:
			_present_water_depth(id, _owner_water_level())
		if id == owner_id and not owner_body_visible:
			if not is_instance_valid(weapon_view):
				# No first-person gun means `sync_owner_weapon` is not reading the owner this frame.
				_owner_read = source.call("replica_of", id, true)
				_owner_spawned = _owner_read.spawned
			shadow_glue.shadow_when_hidden(id, not spectating and _owner_spawned)
			shadow_glue.pose_hidden_owner(id, elapsed, _owner_read, _live_owner_actor(), spectating)
			(hit_feedback[id] as Node).call("advance_visual", elapsed)
			# The respawn's corpse is frozen from the owner's hidden body, and the death camera rides its head.
			if death.is_dead(id):
				if poser.is_settled(views[id]):
					poser.settled += 1
				else:
					(views[id] as Node3D).call("advance_visual", elapsed)
			continue
		if vacant_ids.has(id) and id != owner_id:
			if not _slept_views.has(id):
				_put_view_away(id)
			continue
		if not _slept_views.is_empty():
			_slept_views.erase(id)
		var replica: ParticipantReplica = source.call("replica_of", id, false)
		if not listening:
			# The dead are dry, or a loop would follow the drowned corpse for the rest of the round.
			_present_water_depth(id, replica.water_level if replica.spawned and replica.alive and not death.is_dead(id) else 0)
		var view: Node3D = views[id]
		var body: bool = replica.spawned
		if body and not loaded_this_frame and _pending_views.has(id):
			if replica.character_id.is_empty():
				counters.unnamed_characters = int(counters.unnamed_characters) + 1
			else:
				_load_view(id, replica.character_id)
				loaded_this_frame = true
		elif body and not loaded_this_frame and _restyle_view(id, replica):
			loaded_this_frame = true
		# The followed player's body is drawn for the sun camera alone, so it still casts.
		shadow_glue.set_sun_only(id, id == followed_id and body and replica.alive and shadow_glue.casts_hidden(id))
		view.visible = (body and id != followed_id and not _promoted_hidden.has(id)) or shadow_glue.sun_only_views.has(id)
		if id == followed_id:
			shadow_glue.shadow_when_hidden(id, body)
		if _own_anchors.has(id) and body and ((replica.alive and not death.is_dead(id)) or not _placed_anchors.has(id)):
			# The `death` event reaches a client ahead of the interpolated replica, which still walks
			# them on. Once they are laid down at the record's origin, the replica does not move them.
			_place_anchor(id, replica)
		if body and not replica.alive and replica.death_anim >= 0 and not death.is_dead(id) and int(_ended_deaths.get(id, -1)) != replica.death_time_ms:
			if now_ms < 0:
				now_ms = int((source.call("match_replica") as RefCounted).get("elapsed_ms"))
			show_corpse(id, replica.death_anim, replica.death_time_ms, now_ms)
		poser.pose(id, view, replica, body, elapsed)
	poser.finish_frame(elapsed)
	FrameProfiler.end(&"visuals/characters")
	FrameProfiler.begin(&"visuals/deaths")
	death.advance(elapsed)
	FrameProfiler.end(&"visuals/deaths")
	FrameProfiler.begin(&"visuals/weapon_view")
	owner_weapon.advance(elapsed)
	FrameProfiler.end(&"visuals/weapon_view")
	var owner_gun: Dictionary = world_props.present_gatlings(elapsed, owner_id, _live_owner_actor(), not owner_body_visible)
	if _draws_world_guns:
		owner_weapon.present_mount(owner_gun)
	world_props.retire_gatlings(owner_gun, _live_owner_actor())
	world_props.present_items()
	FrameProfiler.begin(&"visuals/impacts")
	impact_view.advance_visual(elapsed)
	# The fuse runs on the match clock, so two players see the same fuse (cg_ents.c:594-611).
	if is_instance_valid(missile_view) and bool(missile_view.call("is_drawing")):
		if now_ms < 0:
			now_ms = int((source.call("match_replica") as RefCounted).get("elapsed_ms"))
		missile_view.call("advance_visual", elapsed, now_ms)
	FrameProfiler.end(&"visuals/impacts")
	if is_instance_valid(_gun_smoke):
		_gun_smoke.call("advance", elapsed)
	if is_instance_valid(_simulated_smoke):
		_simulated_smoke.advance(elapsed)


## Metres: the first-person view's MAX_STEP_M, past any run, fall or knockback, short of a teleporter.
const BODY_MAX_STEP_M: float = 2.5
const BODY_TICKS_KEPT: int = 2


func place_bodies(fraction: float) -> void:
	_place_bodies(0, clampf(fraction, 0.0, 1.0))


## `behind` in ticks. A body whose older tick is gone is drawn at the oldest point it still has.
func place_bodies_behind(behind: float) -> void:
	var b: float = clampf(behind, 0.0, float(BODY_TICKS_KEPT))
	var segment: int = clampi(ceili(b) - 1, 0, BODY_TICKS_KEPT - 1)
	_place_bodies(segment, float(segment + 1) - b)


func _place_bodies(segment: int, t: float) -> void:
	if not interpolate_bodies or not configured:
		return
	FrameProfiler.begin(&"visuals/body_placement")
	body_placements += 1
	for id: String in _tick_from:
		var held_view: Variant = views.get(id)
		var held_anchor: Variant = _actor_nodes.get(id)
		if not is_instance_valid(held_view) or not is_instance_valid(held_anchor):
			continue
		var view: Node3D = held_view as Node3D
		var anchor: Node3D = held_anchor as Node3D
		# Something else that moved the view since this pass drew it (a reset, a death's slide) sets its rest.
		var rest: Transform3D = view.transform
		var placed: Variant = _placed_views.get(id)
		if placed is Array and rest == (placed as Array)[1]:
			rest = (placed as Array)[0]
		var drawn: Transform3D = rest
		if (segment > 0 or t < 1.0) and id != owner_id and id != followed_id and view.visible and anchor.is_inside_tree():
			var to: Transform3D = anchor.global_transform
			var from: Transform3D = _tick_from[id]
			if segment == 0:
				if from != to and not _jumped(id, from, to):
					drawn = to.affine_inverse() * _between_ticks(from, to, t) * rest
			elif not _jumped(id, from, to):
				var at: Transform3D = from
				var before: Variant = _tick_before.get(id)
				if before is Transform3D and not _jumped(id, before as Transform3D, from):
					at = _between_ticks(before as Transform3D, from, t)
				if at != to:
					drawn = to.affine_inverse() * at * rest
		if drawn == rest:
			if placed is Array:
				view.transform = rest
				_placed_views.erase(id)
			continue
		view.transform = drawn
		_placed_views[id] = [rest, drawn]
		bodies_placed += 1
	FrameProfiler.end(&"visuals/body_placement")


func _jumped(id: String, from: Transform3D, to: Transform3D) -> bool:
	return _snap_ids.has(id) or from.origin.distance_squared_to(to.origin) > BODY_MAX_STEP_M * BODY_MAX_STEP_M


## A body turns only about the up axis and is never scaled, so this is the position and the yaw.
static func _between_ticks(from: Transform3D, to: Transform3D, t: float) -> Transform3D:
	var basis: Basis = to.basis
	if from.basis != to.basis:
		basis = Basis(from.basis.get_rotation_quaternion().slerp(to.basis.get_rotation_quaternion(), t))
	return Transform3D(basis, from.origin.lerp(to.origin, t))


func _follow_body_interpolation() -> void:
	var tree: SceneTree = get_tree() if is_inside_tree() else null
	if interpolate_bodies and configured and tree != null:
		if not tree.physics_frame.is_connected(_on_body_physics_frame):
			tree.physics_frame.connect(_on_body_physics_frame)
		if not source.is_connected("participant_respawned", _snap_body):
			source.connect("participant_respawned", _snap_body)
		if not source.is_connected("combat_event", _snap_at_restart):
			source.connect("combat_event", _snap_at_restart)
		return
	_restore_placed_views()
	_tick_from.clear()
	_tick_before.clear()
	_snap_ids.clear()
	if tree != null and tree.physics_frame.is_connected(_on_body_physics_frame):
		tree.physics_frame.disconnect(_on_body_physics_frame)
	if is_instance_valid(source):
		if source.is_connected("participant_respawned", _snap_body):
			source.disconnect("participant_respawned", _snap_body)
		if source.is_connected("combat_event", _snap_at_restart):
			source.disconnect("combat_event", _snap_at_restart)


## `physics_frame` comes ahead of every `_physics_process`, so each drawn view is back on its body
## before anything simulated runs. A paused tree keeps the frozen picture.
func _on_body_physics_frame() -> void:
	if not is_inside_tree() or not can_process():
		return
	_restore_placed_views()
	for id: String in _actor_nodes:
		var held: Variant = _actor_nodes[id]
		if is_instance_valid(held) and (held as Node3D).is_inside_tree():
			var now: Transform3D = (held as Node3D).global_transform
			var from: Variant = _tick_from.get(id)
			if from is Transform3D and not _jumped(id, from as Transform3D, now):
				_tick_before[id] = from
			else:
				_tick_before.erase(id)
			_tick_from[id] = now
		else:
			_tick_from.erase(id)
			_tick_before.erase(id)
	_snap_ids.clear()


func _restore_placed_views() -> void:
	for id: String in _placed_views:
		var held: Variant = views.get(id)
		var placed: Array = _placed_views[id]
		if is_instance_valid(held) and (held as Node3D).transform == placed[1]:
			(held as Node3D).transform = placed[0]
	_placed_views.clear()


func _snap_body(id: String) -> void:
	_snap_ids[id] = true


func _snap_at_restart(event: Dictionary) -> void:
	if str(event.get("kind", "")) == "restart":
		for id: String in views:
			_snap_ids[id] = true


## Puts out a muzzle light it was still burning, because a body nobody holds cannot be left lit.
func _put_view_away(id: String) -> void:
	_slept_views[id] = true
	poser.put_away(id)
	shadow_glue.set_sun_only(id, false)
	var view: Node3D = views[id]
	view.visible = false
	if view.has_method("muzzle_effect_active") and bool(view.call("muzzle_effect_active")):
		view.call("advance_muzzle_flash", 1000)


func _poll_bag_carrier(elapsed: int) -> void:
	_bag_age_ms += elapsed
	if _bag_age_ms >= BAG_POLL_MS:
		refresh_bag_carrier()


## `BodySink` removes every body of an earlier round (`g_main.c:2313`, `g_client.c:665-672`). Clearing
## the marks too deviates from the original, whose marks outlive a round start (`cg_marks.c:44`).
func _follow_round(round_index: int) -> void:
	if not _round_known:
		# A joiner's first value counts as no change, since purging the queue's older rounds would take every body.
		_round_known = true
		if round_index > 0:
			_seen_round = round_index
			if death != null:
				death.round_id = round_index
			return
	if round_index == _seen_round:
		return
	_seen_round = round_index
	if death != null:
		death.begin_round(round_index)
	if is_instance_valid(impact_view) and impact_view.has_method(&"clear_marks"):
		impact_view.clear_marks()
		counters.round_marks_cleared = int(counters.round_marks_cleared) + 1


func refresh_bag_carrier() -> void:
	_bag_age_ms = 0
	var record: RefCounted = source.call("match_replica") as RefCounted
	_follow_round(int(record.get("round_index")) if record != null else 0)
	# Duel bodies never sink (`g_client.c:681-698`); the pool is built before the mode is read.
	if record != null and death != null:
		death.set_duel(int(record.get("gametype")) == Gametype.GT_DUEL)
	var slot: int = int(record.get("bag_slot")) if record != null else -1
	var ids: Array[String] = []
	ids.assign(source.call("participant_ids"))
	_bag_carrier_id = ids[slot] if slot >= 0 and slot < ids.size() else ""


func _present_water_depth(id: String, level: int) -> void:
	if not audio.has_water_audio():
		return
	var listening: bool = id == owner_id and not owner_id.is_empty()
	audio.present_water_depth(id, level, listening, _listening_camera() if listening else null)


## With no body to ask, or dead, the owner is dry rather than costing a second replica read a frame.
func _owner_water_level() -> int:
	if death.is_dead(owner_id) or not is_instance_valid(owner_actor) or not owner_actor.has_method("get_water_level"):
		return 0
	return int(owner_actor.call("get_water_level"))


func _listening_camera() -> Camera3D:
	if not is_instance_valid(owner_actor) or not owner_actor.has_method("get_camera"):
		return null
	return owner_actor.call("get_camera") as Camera3D


func _live_owner_actor() -> Node3D:
	return owner_actor if is_instance_valid(owner_actor) else null


func present_owner_water(events: Array, at: Vector3) -> void:
	if not configured or events.is_empty():
		return
	audio.present_water_events(events, at)


func present_owner_stride(water_level: int, running: bool, at: Vector3) -> void:
	if not configured:
		return
	audio.present_stride(water_level, running, at)


## The drowning voice is the one the server already marked `lethal`.
func _present_water(event: Dictionary) -> void:
	var actor_id: String = str(event.get("actor_id", ""))
	if owner_cues_predicted and actor_id == owner_id and not owner_id.is_empty():
		return
	var events: Variant = event.get("events", [])
	var at: Variant = event.get("position")
	if events is Array and at is Vector3:
		audio.present_water_events(events as Array, at as Vector3)


## `running` is the authority's answer to PM_Footsteps' dry-step condition; missing is running.
func _present_stride(event: Dictionary) -> void:
	var actor_id: String = str(event.get("actor_id", ""))
	if owner_cues_predicted and actor_id == owner_id and not owner_id.is_empty():
		return
	var at: Variant = event.get("position")
	if at is Vector3:
		audio.present_stride(int(event.get("water_level", 0)), bool(event.get("running", true)), at as Vector3)


func present_owner_land(tier: String, at: Vector3) -> Dictionary:
	if not configured or owner_id.is_empty():
		return {}
	return _present_landing(owner_id, tier, at)


func _present_land(event: Dictionary) -> Dictionary:
	var actor_id: String = str(event.get("actor_id", ""))
	if owner_cues_predicted and actor_id == owner_id and not owner_id.is_empty():
		counters.owner_landings_dropped = int(counters.owner_landings_dropped) + 1
		return {}
	var at: Variant = event.get("position")
	if actor_id.is_empty() or not at is Vector3:
		return {}
	return _present_landing(actor_id, str(event.get("tier", "")), at as Vector3)


## EV_FALL_* for any entity (cg_event.c:820-927), `at` their feet. The view's dip and roll come from
## the owner's body, not from this.
func _present_landing(actor_id: String, tier: String, at: Vector3) -> Dictionary:
	if not audio.can_present_land(tier):
		return {}
	var own: bool = actor_id == owner_id and not owner_id.is_empty()
	var decision: Dictionary = audio.present_land(actor_id, tier, at, own, _character_of(actor_id))
	counters.landings_presented = int(counters.landings_presented) + 1
	if bool(decision.get("pain_time", false)) and hit_feedback.has(actor_id):
		(hit_feedback[actor_id] as Node).call("note_pain_time", _victim_kind(actor_id))
	if bool(decision.get("blood", false)) and is_instance_valid(impact_view):
		# CG_LaunchImpactParticle's flesh branch alone, at the origin (cg_sg_utils.c:709-768).
		impact_view.present_impact({"position": at + Vector3.UP * SourceSpace.ORIGIN_ABOVE_FEET_METRES,
			"normal": Vector3.DOWN, "weapon_id": "", "flesh": true})
	return decision


func _character_of(actor_id: String) -> String:
	if not str(_view_characters.get(actor_id, "")).is_empty():
		return str(_view_characters[actor_id])
	if source == null or not source.has_method("replica_of"):
		return ""
	var replica: ParticipantReplica = source.call("replica_of", actor_id, false)
	return replica.character_id if replica != null else ""


func begin_owner_weapon_switch(weapon: String = "") -> bool:
	return owner_weapon.begin_owner_weapon_switch(weapon)


func cancel_owner_weapon_switch() -> void:
	owner_weapon.cancel_owner_weapon_switch()


func owner_weapon_switch_state() -> Dictionary:
	return owner_weapon.owner_weapon_switch_state()


func sync_owner_weapon(elapsed: int = 0) -> void:
	owner_weapon.sync_owner_weapon(elapsed)


func _note_owner_read(replica: ParticipantReplica) -> void:
	_owner_spawned = replica.spawned
	_owner_read = replica


func set_owner_body_visible(value: bool) -> void:
	owner_body_visible = value
	if views.has(owner_id):
		shadow_glue.set_sun_only(owner_id, false)
		(views[owner_id] as Node3D).visible = value
	var alive: bool = true
	if source != null and not owner_id.is_empty():
		alive = (source.call("replica_of", owner_id, true) as ParticipantReplica).alive
	owner_weapon.set_weapon_visible(alive, owner_body_visible, spectating)


## A watcher's gun is not drawn, because `SetTeam` tears their loadout down (`g_cmds.c:656-670`) and
## `CG_DrawWeapon` has nothing to draw.
func set_spectating(value: bool) -> void:
	if spectating == value:
		return
	spectating = value
	if value:
		# Do it now rather than at the next step, which a paused match may not have.
		shadow_glue.set_sun_only(owner_id, false)
	var alive: bool = true
	if source != null and not owner_id.is_empty():
		alive = (source.call("replica_of", owner_id, true) as ParticipantReplica).alive
	owner_weapon.set_weapon_visible(alive, owner_body_visible, spectating)


## Not drawn, because following adopts their `clientNum` (`g_active.c:1911-1925`), which `CG_Player` draws
## `RF_THIRD_PERSON`. Deviation: their first-person gun is not drawn either, since the weapon view is
## bound to the owner's inventory and pose.
func set_followed_body(id: String) -> void:
	if followed_id == id:
		return
	var released: String = followed_id
	followed_id = id
	# For frames `advance` never gets: a pause, a finished match.
	if not released.is_empty() and views.has(released):
		shadow_glue.set_sun_only(released, false)
		(views[released] as Node3D).visible = _body_drawn(released)
		shadow_glue.shadow_when_hidden(released, false)
	if not id.is_empty() and views.has(id):
		(views[id] as Node3D).visible = false


func _body_drawn(id: String) -> bool:
	if id == followed_id or id.is_empty() or source == null or not configured:
		return false
	var replica: ParticipantReplica = source.call("replica_of", id, false)
	return replica != null and replica.spawned


func _on_combat_event(event: Dictionary) -> void:
	FrameProfiler.begin(&"emit/presenter")
	counters.events = int(counters.events) + 1
	var kind: String = str(event.get("kind", ""))
	match kind:
		"weapon":
			_present_weapon_event(event)
		"shot", "melee":
			_present_shot(event, kind == "melee")
		"hurt":
			_present_hurt(event)
		"projectile_spawn":
			if is_instance_valid(missile_view):
				missile_view.call("present_spawn", event)
		"projectile_impact":
			var impact: Variant = event.get("event", {})
			if impact is Dictionary:
				impact_view.present_impact(impact)
				# G_ExplodeMissile frees the entity after its event (g_missile.c:118).
				if is_instance_valid(missile_view) and str((impact as Dictionary).get("kind", "")) == "explosion":
					missile_view.call("present_gone", str((impact as Dictionary).get("missile_id", "")))
				# A client is told nothing more about a stick at rest.
				if is_instance_valid(missile_view) and bool((impact as Dictionary).get("settled", false)):
					missile_view.call("present_rest", str((impact as Dictionary).get("missile_id", "")),
						(impact as Dictionary).get("position"))
				# `impact_view` leaves the Molotov's pools to the host that owns the drops.
				if is_instance_valid(missile_view):
					var pool_kind: String = str((impact as Dictionary).get("kind", ""))
					if pool_kind == "whiskey_ignited":
						missile_view.call("present_pool_ignited", (impact as Dictionary).get("position"))
					elif pool_kind == "impact" and str((impact as Dictionary).get("weapon_id", "")) == "whiskey_drop":
						missile_view.call("present_pool", impact)
		"projectile_gone":
			if is_instance_valid(missile_view):
				missile_view.call("present_gone", str(event.get("missile_id", "")))
		"projectile_segment":
			var segment: Dictionary = event.get("event", {}) if event.get("event", {}) is Dictionary else {}
			var from: Variant = segment.get("from")
			var to: Variant = segment.get("to")
			if from is Vector3 and to is Vector3:
				if is_instance_valid(missile_view):
					missile_view.call("present_segment", segment)
				impact_view.present_segment(from, to, str(segment.get("weapon_id", "")))
		"death":
			var victim_id: String = str(event.get("victim_id", ""))
			_present_death(victim_id, event)
			if victim_id == owner_id and not owner_id.is_empty():
				owner_weapon.set_weapon_visible(false, owner_body_visible, spectating)
				audio.reset_owner_weapon()
		"pause":
			set_paused(bool(event.get("paused", false)))
		"selection":
			if str(event.get("actor_id", "")) == owner_id:
				sync_owner_weapon()
		"join":
			_ensure_entry(str(event.get("actor_id", "")))
		"map_entity":
			_present_map_entity(event)
		"body":
			# Live rows are ignored, because this presenter queues a body at the respawn itself.
			if bool(event.get("promoted", false)):
				_present_promoted_body(str(event.get("victim_id", "")), event)
			elif bool(event.get("catch_up", false)):
				show_queued_body(str(event.get("victim_id", "")), DeathRecord.from_wire(event), int(event.get("age_ms", 0)))
		"restart":
			_present_restart()
		"world_item":
			_present_world_item_change(event)
		"item_pickup":
			_present_knife_pickup(event)
		"water":
			_present_water(event)
		"stride":
			_present_stride(event)
		"land":
			_present_land(event)
		_:
			pass
	FrameProfiler.end(&"emit/presenter")


## `Touch_Item` plays the item's pickup sound (bg_misc.c) where it was, for everyone nearby. It plays
## off the tombstone, since `item_pickup` travels to the picker alone.
func _present_world_item_change(event: Dictionary) -> void:
	if str(event.get("change", "")) != "removed" or str(event.get("reason", "")) != "picked":
		return
	if bool(event.get("catch_up", false)):
		return
	var sound := ItemCatalogue.pickup_sound(str(event.get("item_class", "")))
	var at: Variant = event.get("origin")
	if sound.is_empty() or not (at is Vector3):
		return
	audio.present_pickup(sound, SourceSpace.godot_point(at as Vector3))


## A standing knife is a missile with no tombstone, so online only the player who pulls it out hears it.
func _present_knife_pickup(event: Dictionary) -> void:
	if not event.has("missile_id"):
		return
	var sound := ItemCatalogue.pickup_sound(str(event.get("item_class", "")))
	var at: Variant = event.get("position")
	if sound.is_empty() or not (at is Vector3):
		return
	audio.present_pickup(sound, at as Vector3)


func _present_weapon_event(event: Dictionary) -> void:
	var actor_id: String = str(event.get("actor_id", ""))
	var weapon_event: Dictionary = event.get("event", {}) if event.get("event", {}) is Dictionary else {}
	var weapon_kind: String = str(weapon_event.get("kind", ""))
	if weapon_kind == "shot":
		_show_view(actor_id, &"shot")
		_present_other_muzzle_flash(actor_id, weapon_event)
	var gatling_sounded: bool = false
	if weapon_kind == "shot" and str(weapon_event.get("weapon_id", "")) == "wp_gatling":
		var drawn: Node3D = world_gatlings.get(str(world_props.gatling_gunners.get(actor_id, ""))) as Node3D
		if is_instance_valid(drawn):
			# Under `cg_gunsmoke 0` a shot starts no smoke, because CG_FireWeapon arms the timer only with it on
			# (cg_weapons.c:3229-3241), as CG_Turret draws it (cg_players.c:3275-3276).
			var muzzle: Variant = drawn.get("muzzle")
			var own_muzzle: bool = actor_id == owner_id and muzzle is Node3D and is_instance_valid(muzzle)
			if own_muzzle and (_gunsmoke_mode == "single_puff" or _simulated_took_pull(event, weapon_event)):
				(muzzle as Node3D).set("skip_next_smoke", true)
			gatling_sounded = bool(drawn.call("present_shot", actor_id != owner_id or owner_id.is_empty()))
	if weapon_kind == "deploy_started" or weapon_kind == "undeploy_started":
		var where: Variant = event.get("position")
		if where is Vector3:
			audio.present_world_sound(GATLING_BUILD_SOUND if weapon_kind == "deploy_started" else GATLING_DISM_SOUND, where)
	if actor_id == owner_id and not owner_id.is_empty():
		if weapon_kind == "shot" and str(weapon_event.get("weapon_id", "")) == "wp_gatling":
			owner_weapon.gatling_firing = true
		if weapon_kind in ["reload_started", "reload_inserted"]:
			owner_weapon.event_reload_phase = str(weapon_event.get("phase", ""))
		elif weapon_kind in ["reload_finished", "reload_completed"]:
			owner_weapon.event_reload_phase = ""
		audio.present_owner_event(weapon_event)
		if is_instance_valid(weapon_view):
			# Pass the second argument only when withheld: a stand-in's `present_event` may take one.
			if _simulated_took_pull(event, weapon_event):
				weapon_view.present_event(weapon_event, false)
			else:
				weapon_view.present_event(weapon_event)
		return
	if not views.has(actor_id) or gatling_sounded:
		return
	var source_path: String = other_weapon_sound(weapon_event)
	var at: Variant = event.get("position")
	if not source_path.is_empty() and at is Vector3:
		audio.present_world_sound(source_path, at)


func other_weapon_sound(weapon_event: Dictionary) -> String:
	return audio.other_weapon_sound(weapon_event)


## `silent` is the melee flag. It draws no shot line or tracer, and it lands as EV_KNIFEHIT.
func _present_shot(event: Dictionary, silent: bool) -> void:
	var query: Dictionary = _struck_query(event)
	var weapon_id: String = str(event.get("weapon_id", "wp_rem58"))
	var victim_id: String = str(event.get("victim_id", ""))
	var continuations: Array = event.get("continuations", []) if event.get("continuations", []) is Array else []
	var crossings: Array = event.get("penetrations", []) if event.get("penetrations", []) is Array else []
	var boxed: bool = is_instance_valid(owner_actor) and owner_actor.has_method("is_boxed_aim_enabled") and bool(owner_actor.call("is_boxed_aim_enabled"))
	if silent or not _present_simulated_smoke(event):
		_present_gun_puff(event, silent)
	impact_view.set_shot_line_mode(boxed and not silent)
	impact_view.present_shot(query, weapon_id, not victim_id.is_empty() and continuations.is_empty(), silent, silent)
	# Bullet_Fire marks both sides of every wall it shoots through and keeps tracing from the far side.
	for index: int in continuations.size():
		if index < crossings.size() and crossings[index] is Dictionary:
			var crossing: Dictionary = crossings[index]
			if crossing.has("exit_position"):
				impact_view.present_impact({"position": crossing["exit_position"], "normal": crossing.get("exit_normal", Vector3.UP), "weapon_id": weapon_id})
		var last: bool = index == continuations.size() - 1
		var continuation: Dictionary = continuations[index] if continuations[index] is Dictionary else {}
		impact_view.present_shot(continuation, weapon_id, last and not victim_id.is_empty(), silent)
	if victim_id == owner_id and not owner_id.is_empty():
		_shake_owner_for_hit()
	var damage: int = int(event.get("damage", 0))
	if victim_id.is_empty() or damage <= 0 or not hit_feedback.has(victim_id):
		return
	# A health of 0 on a player still alive is a source withholding a stranger's health. The pain
	# voice takes it as unknown, not as nearly dead.
	var killed: bool = bool(event.get("killed", false))
	var hit: Dictionary = query.get("hit", {}) if query.get("hit", {}) is Dictionary else {}
	var carried: Variant = event.get("health")
	var victim: ParticipantReplica = null
	if not carried is int or not hit.get("position") is Vector3:
		victim = source.call("replica_of", victim_id, true)
	var health: int = int(carried) if carried is int else victim.health
	var remaining: int = health if health > 0 or killed else -1
	var hit_position: Vector3 = victim.position if victim != null else Vector3.ZERO
	if hit.get("position") is Vector3:
		hit_position = hit.get("position")
	(hit_feedback[victim_id] as Node).call("present_hit", _victim_kind(victim_id), damage, killed, hit_position, remaining)


## `cg.landAngleChange = (rand()%30)-15` (cg_event.c:1622-1627, 1658-1664, cg_effects.c:537-542,
## cg_weapons.c:3869-3874). The boiler plate's `%40` spread (cg_event.c:1599-1604) has no case,
## because the shot event does not say the plate took it.
func _shake_owner_for_hit(spread: int = 30) -> void:
	if not is_instance_valid(owner_actor) or not owner_actor.has_method("shake_view"):
		return
	@warning_ignore("integer_division")
	var angle: int = int(hit_shake_random.randi() % spread) - spread / 2
	owner_actor.call("shake_view", float(angle))
	counters.hit_shakes = int(counters.hit_shakes) + 1


## A line let through bodies (`passed_ids`) ends at `impact_position`, because the query still holds
## the first box the ray met, which is not where the bullet struck.
static func _struck_query(event: Dictionary) -> Dictionary:
	var query: Dictionary = event.get("query", {}) if event.get("query", {}) is Dictionary else {}
	var passed: Variant = event.get("passed_ids")
	if not passed is Array or (passed as Array).is_empty():
		return query
	var struck: Dictionary = query.duplicate()
	var origin: Vector3 = query.get("origin", Vector3.ZERO) if query.get("origin") is Vector3 else Vector3.ZERO
	var at: Variant = event.get("impact_position")
	if at is Vector3:
		var back: Vector3 = origin - (at as Vector3)
		var normal: Variant = event.get("impact_normal")
		struck["hit"] = {"position": at, "normal": normal if normal is Vector3 else (back.normalized() if back.length_squared() > 0.0 else Vector3.UP)}
		struck["end"] = at
	else:
		struck["hit"] = {}
		var ray_end: Variant = query.get("ray_end")
		if ray_end is Vector3:
			struck["end"] = ray_end
	return struck


## The flash and its 20 ms light (cg_weapons.c:2009-2060). A shot naming a gun they are not drawn
## holding (ahead of the replica's change of gun) gets no flash rather than the wrong model's.
func _present_other_muzzle_flash(actor_id: String, weapon_event: Dictionary) -> void:
	if actor_id == owner_id and not owner_id.is_empty():
		return
	var fired: String = str(weapon_event.get("weapon_id", ""))
	if fired == "wp_gatling" or not views.has(actor_id):
		return
	var view: Node3D = views[actor_id]
	if not view.has_method("show_muzzle_flash") or not view.has_method("held_weapon_id"):
		return
	var held: String = str(view.call("held_weapon_id"))
	if held != fired and (str(weapon_event.get("hand", "")).is_empty() or not MuzzleFlash.has_flash(held)):
		return
	view.call("show_muzzle_flash")


## CG_MakeSmokePuff / CG_ShotgunFire. Not for a player in first person with `cg_gunsmoke` on, whose
## smoke is the muzzle trail (cg_event.c:1676, cg_weapons.c:4116); a chase camera puffs theirs too.
func _present_gun_puff(event: Dictionary, silent: bool) -> void:
	if silent:
		return
	var kind: String = GunSmoke.observer_puff(str(event.get("weapon_id", "")))
	if kind.is_empty():
		return
	var actor_id: String = str(event.get("actor_id", ""))
	if actor_id == owner_id and not owner_id.is_empty() and _owner_trails() and not owner_body_visible:
		return
	var query: Dictionary = event.get("query", {}) if event.get("query", {}) is Dictionary else {}
	if not query.get("origin") is Vector3:
		return
	var origin: Vector3 = query.get("origin")
	var direction: Vector3 = _muzzle_line(query, origin)
	if direction.length_squared() < 0.0000001:
		return
	var key: String = "%s|%d|%s|%d" % [actor_id, int(event.get("command_sequence", -1)),
		str(event.get("hand", "")), int(event.get("time_ms", -1))]
	if _puffed_keys.has(key):
		return
	_puffed_keys[key] = true
	_puffed_order.append(key)
	if _puffed_order.size() > PUFF_MEMORY:
		_puffed_keys.erase(_puffed_order.pop_front())
	if _muzzle_in_water(actor_id):
		return
	if not is_instance_valid(_gun_smoke):
		_gun_smoke = GunSmoke.new()
		_gun_smoke.name = "ObserverGunSmoke"
		_add_world_node(_gun_smoke)
	_gun_smoke.call("add_observer_puff", origin, direction, kind)


## Before `configure` the mode is only remembered, and wins over the graphics settings.
func set_gunsmoke_mode(mode: String) -> bool:
	if not GUNSMOKE_MODES.has(mode):
		return false
	_gunsmoke_mode = mode
	if not configured:
		_gunsmoke_mode_chosen = true
		return true
	_tell_weapon_view_gunsmoke()
	if mode == "simulated":
		if not is_instance_valid(_simulated_smoke):
			_build_simulated_smoke()
	elif is_instance_valid(_simulated_smoke):
		_world_nodes.erase(_simulated_smoke)
		if _simulated_smoke.get_parent() != null:
			_simulated_smoke.get_parent().remove_child(_simulated_smoke)
		_simulated_smoke.queue_free()
		_simulated_smoke = null
		_forget_smoked_shots()
	return true


func gunsmoke_mode() -> String:
	return _gunsmoke_mode


## `cg_gunsmoke 1` (cg_weapons.c:1890-1943, 3229-3252).
func _owner_trails() -> bool:
	return _gunsmoke_mode == "original"


func _tell_weapon_view_gunsmoke() -> void:
	if is_instance_valid(weapon_view) and weapon_view.has_method("set_detailed_gunsmoke"):
		weapon_view.call("set_detailed_gunsmoke", _owner_trails())


func _build_simulated_smoke() -> void:
	var started: int = Time.get_ticks_usec()
	var shipped: Dictionary = SimulatedGunSmoke.load_shipped_volumes()
	var loaded: int = Time.get_ticks_usec()
	var bytes: int = 0
	for volume: Variant in (shipped["volumes"] as Dictionary).values():
		bytes += int((volume as Dictionary).get("bytes", 0))
	_simulated_smoke = SimulatedGunSmoke.new()
	if not simulated_standin.is_empty():
		_simulated_smoke.set_standin(simulated_standin)
	_add_world_node(_simulated_smoke)
	var grid: RefCounted = _options_light_grid as RefCounted if _options_light_grid is RefCounted else null
	var problems: Array[String] = []
	for problem: String in [str(shipped["problems"]), _simulated_smoke.configure(shipped["volumes"], _smoke_probe, grid, Vector3.ZERO)]:
		if not problem.is_empty():
			problems.append(problem)
	if not problems.is_empty():
		push_warning("MatchPresenter: simulated gun smoke: %s" % "; ".join(problems))
	_simulated_smoke.set_paused(paused)
	_fit_simulated_resolution()
	var viewport: Viewport = _simulated_smoke.get_viewport()
	if viewport != null and not viewport.size_changed.is_connected(_fit_simulated_resolution):
		viewport.size_changed.connect(_fit_simulated_resolution)
	simulated_probe_rays = 0
	simulated_probe_usec = 0
	_forget_smoked_shots()
	simulated_smoke_build = {"load_ms": float(loaded - started) / 1000.0, "build_ms": float(Time.get_ticks_usec() - started) / 1000.0,
		"volume_bytes": bytes, "problems": "; ".join(problems)}


## Above `HALF_ABOVE_PIXELS` of the window's or SubViewport's own pixels: the root's visible rect
## is in stretched 2D units.
func _fit_simulated_resolution() -> void:
	if not is_instance_valid(_simulated_smoke) or not _simulated_smoke.is_inside_tree():
		return
	var viewport: Viewport = _simulated_smoke.get_viewport()
	var pixels := Vector2i.ZERO
	if viewport is Window:
		pixels = (viewport as Window).size
	elif viewport is SubViewport:
		pixels = (viewport as SubViewport).size
	_simulated_smoke.set_resolution(SimulatedGunSmoke.resolution_for_pixels(pixels.x * pixels.y))


func _forget_smoked_shots() -> void:
	_smoked_keys.clear()
	_smoked_order.clear()


func _smoke_probe(from: Vector3, to: Vector3) -> float:
	var started: int = Time.get_ticks_usec()
	var free: float = 1.0
	var world: World3D = world_parent.get_world_3d() if is_instance_valid(world_parent) and world_parent.is_inside_tree() else null
	if world != null and from.distance_squared_to(to) > 0.0000001:
		var ray := PhysicsRayQueryParameters3D.create(from, to, floor_probe_mask)
		var hit: Dictionary = world.direct_space_state.intersect_ray(ray)
		if not hit.is_empty():
			free = clampf(from.distance_to(hit["position"] as Vector3) / from.distance_to(to), 0.0, 1.0)
	simulated_probe_rays += 1
	simulated_probe_usec += Time.get_ticks_usec() - started
	return free


## The owner's pull is keyed without the tick, which the owner's prediction does not carry.
func _smoke_pull_key(actor_id: String, sequence: int, hand: String, time_ms: int) -> String:
	if actor_id == owner_id and not owner_id.is_empty() and sequence >= 0:
		return "%s|%d|%s" % [actor_id, sequence, hand]
	return "%s|%d|%s|%d" % [actor_id, sequence, hand, time_ms]


func _remember_smoked(key: String, accepted: bool) -> void:
	if not _smoked_keys.has(key):
		_smoked_order.append(key)
		if _smoked_order.size() > PUFF_MEMORY * 4:
			_smoked_keys.erase(_smoked_order.pop_front())
	_smoked_keys[key] = accepted


## A shotgun's pellets are one pull. The first record of a pull and barrel is the shot, and a pull
## drawn at its prediction answers for every record of it.
func _present_simulated_smoke(event: Dictionary) -> bool:
	if not is_instance_valid(_simulated_smoke):
		return false
	var predicted: bool = str(event.get("kind", "")) == "weapon"
	var inner: Dictionary = (event["event"] if event["event"] is Dictionary else {}) if predicted else event
	var weapon_id: String = str(inner.get("weapon_id", ""))
	if SmokeProfiles.smoke_class(weapon_id).is_empty():
		return false
	var actor_id: String = str(event.get("actor_id", ""))
	var pull: String = _smoke_pull_key(actor_id, int(event.get("command_sequence", -1)), str(inner.get("hand", "")), int(event.get("time_ms", -1)))
	if _smoked_keys.has(pull):
		return bool(_smoked_keys[pull])
	var query: Dictionary = {} if predicted else _struck_query(event)
	var barrels: Array[int] = []
	if predicted:
		# A V2 alternate pull of a double gun fires both barrels; any other pull, one.
		var pose: Dictionary = owner_weapon.drawn_poses.get(_drawn_pose_hand(str(inner.get("hand", ""))), {})
		var bores: int = (pose.get("bores_eye", []) as Array).size() if pose.get("bores_eye", []) is Array else 0
		barrels.assign([0, 1] if bool(inner.get("alternate", false)) and bores >= 2 else [0])
	else:
		barrels = [int(query.get("barrel_index", 0))]
		var barrel_key: String = "%s|%d" % [pull, barrels[0]]
		if _smoked_keys.has(barrel_key):
			return bool(_smoked_keys[barrel_key])
	var accepted: bool = false
	if not _muzzle_in_water(actor_id):
		for barrel: int in barrels:
			var shot: Dictionary = _smoke_shot_for(event, barrel)
			if shot.is_empty():
				continue
			shot["key"] = "%s|%d" % [pull, barrel]
			if _simulated_smoke.present_shot(shot) > 0:
				accepted = true
				var grid: RefCounted = _options_light_grid as RefCounted if _options_light_grid is RefCounted else null
				if grid != null:
					_simulated_smoke.set_sun(SmokeLight.sun_direction(grid, shot["origin"] as Vector3))
	if predicted:
		_remember_smoked(pull, accepted)
	else:
		_remember_smoked("%s|%d" % [pull, barrels[0]], accepted)
		if accepted:
			_remember_smoked(pull + "|drawn", true)
	return accepted


static func _drawn_pose_hand(hand: String) -> String:
	return "single" if hand.is_empty() else hand


func _simulated_took_pull(event: Dictionary, weapon_event: Dictionary) -> bool:
	if not is_instance_valid(_simulated_smoke) or str(weapon_event.get("kind", "")) != "shot":
		return false
	if bool(event.get("predicted", false)):
		return _present_simulated_smoke(event)
	return _pull_smoked(_smoke_pull_key(str(event.get("actor_id", "")), int(event.get("command_sequence", -1)), str(weapon_event.get("hand", "")), -1))


func _pull_smoked(pull: String) -> bool:
	return bool(_smoked_keys.get(pull, false)) or bool(_smoked_keys.get(pull + "|drawn", false))


## `seed7` comes from the shot key, so one shot rolls the same on every client.
func _smoke_shot_for(event: Dictionary, barrel: int) -> Dictionary:
	var predicted: bool = str(event.get("kind", "")) == "weapon"
	var inner: Dictionary = (event["event"] if event["event"] is Dictionary else {}) if predicted else event
	var weapon_id: String = str(inner.get("weapon_id", ""))
	var actor_id: String = str(event.get("actor_id", ""))
	var own: bool = actor_id == owner_id and not owner_id.is_empty()
	var hand: String = str(inner.get("hand", ""))
	var query: Dictionary = {} if predicted else _struck_query(event)
	var origin: Variant = query.get("origin")
	var direction: Vector3 = Vector3.ZERO
	if origin is Vector3:
		direction = _muzzle_line(query, origin as Vector3)
		if bool(query.get("authoritative", false)):
			var bore: Variant = _emitter_bore(query, barrel)
			if bore is Transform3D:
				direction = -(bore as Transform3D).basis.z
	if weapon_id == "wp_gatling":
		var gun: Node3D = world_gatlings.get(str(world_props.gatling_gunners.get(actor_id, ""))) as Node3D
		var muzzle: Variant = gun.get("muzzle") if is_instance_valid(gun) else null
		if muzzle is Node3D and is_instance_valid(muzzle) and (muzzle as Node3D).is_inside_tree():
			origin = (muzzle as Node3D).global_position
		if own and predicted and direction.length_squared() < 0.0000001:
			var eye: Camera3D = _listening_camera()
			if eye != null:
				direction = -eye.global_basis.z
	elif own and predicted:
		var camera: Camera3D = _listening_camera()
		var pose: Dictionary = owner_weapon.drawn_poses.get(_drawn_pose_hand(hand), {})
		var bores: Array = pose.get("bores_eye", []) if pose.get("bores_eye", []) is Array else []
		if camera != null and not bores.is_empty() and bores[mini(barrel, bores.size() - 1)] is Transform3D:
			var bore_world: Transform3D = camera.global_transform * (bores[mini(barrel, bores.size() - 1)] as Transform3D)
			origin = bore_world.origin
			direction = -bore_world.basis.z
		elif camera != null and weapon_view is ArsenalWeaponView:
			origin = (weapon_view as ArsenalWeaponView).hand_muzzle_world_position(1 if hand == "right" else 0)
			direction = -camera.global_basis.z
	elif own:
		if not bool(query.get("authoritative", false)) and weapon_view is ArsenalWeaponView:
			var drawn: Variant = (weapon_view as ArsenalWeaponView).hand_muzzle_world_position(1 if hand == "right" else 0)
			if drawn is Vector3:
				origin = drawn
	elif views.has(actor_id) and _muzzle_trusted(actor_id, weapon_id, hand):
		var flash: Variant = (views[actor_id] as Node3D).call("muzzle_world_transform")
		if flash is Transform3D:
			origin = (flash as Transform3D).origin
	if not origin is Vector3 or direction.length_squared() < 0.0000001:
		return {}
	return {"weapon_id": weapon_id, "origin": origin, "direction": direction.normalized(), "barrel_index": barrel,
		"seed7": hash("%s|%d" % [_smoke_pull_key(actor_id, int(event.get("command_sequence", -1)), hand, int(event.get("time_ms", -1))), barrel]) & 127}


static func _emitter_bore(query: Dictionary, barrel: int) -> Variant:
	var request: Dictionary = query.get("request", {}) if query.get("request", {}) is Dictionary else {}
	var emitters: Array = request.get("emitters", []) if request.get("emitters", []) is Array else []
	for emitter: Variant in emitters:
		if emitter is Dictionary and int((emitter as Dictionary).get("barrel_index", -1)) == barrel and (emitter as Dictionary).get("bore_world") is Transform3D:
			return (emitter as Dictionary)["bore_world"]
	return null


## A body out of view is not posed, so its muzzle tag is where it was last seen.
func _muzzle_trusted(actor_id: String, weapon_id: String, hand: String) -> bool:
	var view: Node3D = views[actor_id]
	if not view.visible or not view.has_method("muzzle_world_transform") or not view.has_method("held_weapon_id"):
		return false
	var held: String = str(view.call("held_weapon_id"))
	if held != weapon_id and (hand.is_empty() or not MuzzleFlash.has_flash(held)):
		return false
	return int(poser.unseen_ms.get(actor_id, 0)) == 0 or poser.rest_frames.has(actor_id)


static func _muzzle_line(query: Dictionary, origin: Vector3) -> Vector3:
	var end: Variant = query.get("end")
	if end is Vector3 and ((end as Vector3) - origin).length_squared() >= 0.0000001:
		return (end as Vector3) - origin
	var carried: Variant = query.get("direction")
	if carried is Vector3 and (carried as Vector3).length_squared() >= 0.0000001:
		return carried as Vector3
	var ray_end: Variant = query.get("ray_end")
	if ray_end is Vector3:
		return (ray_end as Vector3) - origin
	return Vector3.ZERO


func _muzzle_in_water(actor_id: String) -> bool:
	if actor_id == owner_id and not owner_id.is_empty():
		return _owner_water_level() >= MUZZLE_UNDER_WATER_LEVEL
	var replica: ParticipantReplica = source.call("replica_of", actor_id, false)
	return replica != null and replica.water_level >= MUZZLE_UNDER_WATER_LEVEL


func _present_hurt(event: Dictionary) -> void:
	var victim_id: String = str(event.get("victim_id", ""))
	var damage: int = int(event.get("damage", 0))
	if victim_id.is_empty() or damage <= 0 or not hit_feedback.has(victim_id):
		return
	var killed: bool = bool(event.get("killed", false))
	var health: int = int(event.get("health", 0))
	var at: Variant = event.get("position")
	if str(event.get("damage_kind", "")) == "fall":
		# There is no EV_PAIN for a fall (g_active.c:979), so only the victim voices it (cg_playerstate.c:387-392),
		# minus a sound their landing started under 50 ms ago (snd_dma.c:527-536).
		var own: bool = victim_id == owner_id and not owner_id.is_empty()
		var dropped: PackedStringArray = PackedStringArray()
		if own:
			dropped = audio.recent_voice_keys(victim_id)
		(hit_feedback[victim_id] as Node).call("present_fall_hit", _victim_kind(victim_id), damage, killed,
			at if at is Vector3 else Vector3.ZERO, health if health > 0 or killed else -1, own, dropped)
		return
	(hit_feedback[victim_id] as Node).call("present_hit", _victim_kind(victim_id), damage, killed, at if at is Vector3 else Vector3.ZERO, health if health > 0 or killed else -1)


## A `catch_up` record broke before the joiner arrived. It is remembered as broken and throws nothing.
func _present_map_entity(event: Dictionary) -> void:
	var entity_id: String = str(event.get("entity_id", ""))
	var state: Dictionary = event.get("state", {}) if event.get("state", {}) is Dictionary else {}
	if entity_id.is_empty() or not state.has("broken"):
		return
	if not bool(state.get("broken", false)):
		_broken_entities.erase(entity_id)
		if is_instance_valid(impact_view) and impact_view.has_method("restore_marks_on_entity"):
			impact_view.restore_marks_on_entity(entity_id)
		return
	if _broken_entities.has(entity_id):
		return
	_broken_entities[entity_id] = true
	# Marks are world-space meshes, not children of the brush, so they would hang in the air. The
	# volume goes too: the breaking shot is presented after the break and its mark bound to nothing.
	if is_instance_valid(impact_view) and impact_view.has_method("remove_marks_on_entity"):
		impact_view.remove_marks_on_entity(entity_id, _broken_brush_box(state))
	if bool(event.get("catch_up", false)) or not is_instance_valid(breakable_debris):
		return
	var mins: Variant = state.get("mins_source")
	var maxs: Variant = state.get("maxs_source")
	if not mins is Vector3 or not maxs is Vector3:
		return
	breakable_debris.call("present_break", str(state.get("material", "unknown")), mins, maxs)
	counters.breaks_presented = int(counters.breaks_presented) + 1


func _broken_brush_box(state: Dictionary) -> AABB:
	var mins: Variant = state.get("mins_source")
	var maxs: Variant = state.get("maxs_source")
	if not mins is Vector3 or not maxs is Vector3:
		return AABB()
	var low: Vector3 = MapEntityBody.to_godot(mins as Vector3)
	var high: Vector3 = MapEntityBody.to_godot(maxs as Vector3)
	return AABB(low.min(high), (high - low).abs())


func _present_restart() -> void:
	# Release these before the dead are cleared, because a ragdoll handed back shows the view it came from.
	shadow_glue.release_sun_only_views()
	death.clear()
	for id: String in [owner_id, followed_id]:
		shadow_glue.hide_camera_body(id, owner_id, owner_body_visible, followed_id)
	_promoted_hidden.clear()
	_seen_round = 0
	_round_known = false
	_pending_corpses.clear()
	_pending_bodies.clear()
	_ended_deaths.clear()
	for id: String in views:
		_show_view(id, &"reset")
		(hit_feedback[id] as Node).call("reset_actor", _victim_kind(id))
	impact_view.reset_effects()
	if is_instance_valid(_simulated_smoke):
		_simulated_smoke.clear()
	_forget_smoked_shots()
	if is_instance_valid(missile_view):
		missile_view.call("reset_missiles")
	audio.silence()
	_broken_entities.clear()
	if is_instance_valid(breakable_debris):
		breakable_debris.call("reset_debris")
	if is_instance_valid(breakable_audio):
		breakable_audio.call("reset_audio")
	owner_weapon.event_reload_phase = ""
	reset_aim_generation()
	sync_owner_weapon()
	if not owner_id.is_empty():
		var owner_replica: ParticipantReplica = source.call("replica_of", owner_id, false)
		owner_weapon.set_weapon_visible(owner_replica.alive, owner_body_visible, spectating)


## A new match's aim ticks start over on the same life strings; a client's new generation can
## arrive a snapshot before the restart event.
func reset_aim_generation() -> void:
	owner_weapon.reset_aim_generation()


func _on_participant_respawned(id: String) -> void:
	_promoted_hidden.erase(id)
	var ended: RefCounted = death.record_of(id)
	if ended != null:
		_ended_deaths[id] = int(ended.get("time_ms"))
	else:
		var last: ParticipantReplica = source.call("replica_of", id, false)
		if last != null and last.death_anim >= 0:
			_ended_deaths[id] = last.death_time_ms
	# The copy takes its meshes' layers, so never copy a view drawn for the sun camera alone.
	shadow_glue.set_sun_only(id, false)
	death.respawned(id)
	shadow_glue.hide_camera_body(id, owner_id, owner_body_visible, followed_id)
	_pending_corpses.erase(id)
	_show_view(id, &"reset")
	if hit_feedback.has(id):
		(hit_feedback[id] as Node).call("reset_actor", _victim_kind(id))
	if id == owner_id and not owner_id.is_empty():
		owner_weapon.set_weapon_visible(true, owner_body_visible, spectating)
		owner_weapon.presented_selection = ""
		sync_owner_weapon()


func _on_match_finished(_payload: Variant) -> void:
	set_paused(true)


func set_paused(value: bool) -> void:
	paused = value
	if not configured:
		return
	for feedback: Node in hit_feedback.values():
		feedback.call("set_paused", value)
	death.set_paused(value)
	if is_instance_valid(_simulated_smoke):
		_simulated_smoke.set_paused(value)
	if value:
		# The underwater loop would otherwise hold a note through a pause.
		audio.silence()


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT and configured:
		audio.reset_owner_weapon()
		audio.reset_impact()
		audio.reset_pickup()
		audio.reset_water()


func _show_view(id: String, action: StringName) -> void:
	if not views.has(id):
		return
	var view: Node3D = views[id]
	if action == &"shot":
		poser.catch_up_rested(id, view)
		view.call("show_shot")
	else:
		view.call("reset_view")


func _present_death(victim_id: String, event: Dictionary) -> void:
	if not views.has(victim_id):
		return
	_pending_corpses.erase(victim_id)
	(hit_feedback[victim_id] as Node).call("mark_dead", _victim_kind(victim_id))
	if _own_anchors.has(victim_id):
		# A remote player's interpolated replica is still behind the event, and the owner's anchor is
		# placed only while the owner's hidden body is posed for a shadow.
		var record: RefCounted = DeathRecord.from_wire(event)
		if record != null:
			_place_anchor_at(victim_id, record.position, record.yaw)
	shadow_glue.set_sun_only(victim_id, false)
	death.present_death(victim_id, views[victim_id], _anchors[victim_id], event, victim_id == owner_id and not owner_id.is_empty())


## `CopyToBodyQue` in `SetTeam` (`g_cmds.c:808-817`). The player is still dead, so the death is marked ended
## or the per-frame catch-up would lay the corpse down again.
func _present_promoted_body(id: String, event: Dictionary) -> void:
	if not views.has(id) or _promoted_hidden.has(id):
		return
	shadow_glue.set_sun_only(id, false)
	var age_ms: int = maxi(int(event.get("age_ms", 0)), 0)
	if bool(event.get("standing", false)):
		show_queued_body(id, DeathRecord.from_wire(event), age_ms)
		_promoted_hidden[id] = true
		(views[id] as Node3D).visible = false
		return
	if death.record_of(id) != null:
		death.respawned(id, death.clock_ms - age_ms if age_ms > 0 else -1)
	else:
		show_queued_body(id, DeathRecord.from_wire(event), age_ms)
	_ended_deaths[id] = int(event.get("time_ms", -1))
	_pending_corpses.erase(id)
	_promoted_hidden[id] = true
	(views[id] as Node3D).visible = false


## A late joiner's corpse, no voice. `died_at_ms` must be on the clock of the event's `time_ms`, so
## a `death` event arriving after it keeps the clip and only adds the voice.
func show_corpse(id: String, death_anim: int, died_at_ms: int, now_ms: int) -> void:
	if not configured or not views.has(id) or death.is_dead(id):
		return
	if _pending_views.has(id):
		_pending_corpses[id] = [death_anim, died_at_ms, now_ms, death.clock_ms]
		return
	if _own_anchors.has(id):
		_place_anchor(id, source.call("replica_of", id, false))
	shadow_glue.set_sun_only(id, false)
	death.show_corpse(id, views[id], _anchors[id], death_anim, maxi(now_ms - died_at_ms, 0), died_at_ms)


## Their view is borrowed and put back, which holds whether they walk again or lie dead a second time.
func show_queued_body(id: String, record: RefCounted, age_ms: int) -> void:
	if not configured or record == null or not views.has(id):
		return
	if _pending_views.has(id):
		var waiting: Array = _pending_bodies.get(id, [])
		waiting.append([record, age_ms, death.clock_ms])
		_pending_bodies[id] = waiting
		return
	shadow_glue.set_sun_only(id, false)
	if bool(record.get("standing")):
		_pose_standing_body(id)
	death.show_queued_body(id, views[id], record, age_ms)


## Their torso over `LEGS_IDLE` with their gun (`g_client.c:836-838`, `cg_players.c:4336`), cleared of
## torso and head angles (`cg_players.c:2060-2063`).
func _pose_standing_body(id: String) -> void:
	var view: Node3D = views[id]
	var replica: ParticipantReplica = source.call("replica_of", id, false)
	view.call("reset_view")
	view.call("present", {
		"velocity_local": Vector3.ZERO, "aim_pitch": 0.0, "crouched": false, "walking": false,
		"lean_tilt": 0.0, "lean_pivot": 0.0,
		"weapon_id": replica.weapon_id, "gatling_deployed": false,
	}, 0)
	var kit: RefCounted = _view_kits.get(id) as RefCounted
	if kit != null:
		kit.call("follow_view", view)


func _place_anchor(id: String, replica: ParticipantReplica) -> void:
	_place_anchor_at(id, replica.position, replica.yaw)


func _place_anchor_at(id: String, at: Vector3, yaw: float) -> void:
	var anchor: Node3D = _anchors[id]
	anchor.global_position = at
	anchor.rotation.y = yaw
	_placed_anchors[id] = true


func _victim_kind(id: String) -> String:
	return ActorHitFeedback.VICTIM_PLAYER if id == owner_id and not owner_id.is_empty() else ActorHitFeedback.VICTIM_BOT


func _world_floor_probe(from: Vector3, to: Vector3) -> Dictionary:
	if not is_instance_valid(world_parent) or not world_parent.is_inside_tree():
		return {}
	var space: PhysicsDirectSpaceState3D = world_parent.get_world_3d().direct_space_state
	if space == null:
		return {}
	if _floor_query == null:
		_floor_query = PhysicsRayQueryParameters3D.new()
	_floor_query.from = from
	_floor_query.to = to
	_floor_query.collision_mask = floor_probe_mask
	_floor_query.exclude = []
	for _attempt: int in 4:
		var hit: Dictionary = space.intersect_ray(_floor_query)
		if hit.is_empty() or not hit.get("collider") is CharacterBody3D:
			return hit
		var excluded: Array[RID] = _floor_query.exclude
		excluded.append(hit.get("rid") as RID)
		_floor_query.exclude = excluded
	return {}


func view_of(id: String) -> Node3D:
	return views.get(id) as Node3D


func get_diagnostics() -> Dictionary:
	var result: Dictionary = counters.duplicate()
	result["original_view_count"] = original_view_count
	result["pending_views"] = _pending_views.size()
	result["paused"] = paused
	result["broken_entities"] = _broken_entities.size()
	result["death"] = death.get_diagnostics() if death != null else {}
	result["audio"] = audio.diagnostics()
	return result

## Deviates from the original with a brighter light that lights the map and outlives the 20 ms flash.
func set_enhanced_muzzle_light(enabled: bool) -> void:
	MuzzleFlash.enhanced = enabled


func set_sight_blur(enabled: bool) -> void:
	owner_weapon.set_sight_blur(enabled)


func sight_blur() -> bool:
	return owner_weapon.sight_blur()


func set_gun_bob(enabled: bool) -> void:
	owner_weapon.set_gun_bob(enabled)


func gun_bob() -> bool:
	return owner_weapon.gun_bob()


func shadow_blob() -> Node3D:
	return shadow_glue.shadow_blob()


func sun_shadows() -> Node:
	return shadow_glue.sun_shadows()


func live_shadows_drawn() -> bool:
	return shadow_glue.live_shadows_drawn()


func _apply_weapon_lighting(settings: Dictionary, initial: bool) -> void:
	const KEY := GraphicsSettings.KEY_WEAPON_LIGHTING
	if initial or settings.has(KEY):
		owner_weapon.set_weapon_lighting(str(GraphicsSettings.read(settings, KEY)))


## Every other setting waits for the next match.
func apply_live_graphics(settings: Dictionary) -> void:
	if settings.has(GraphicsSettings.KEY_SHADOWS):
		shadow_glue.set_shadows(str(settings[GraphicsSettings.KEY_SHADOWS]))
	if settings.has(GraphicsSettings.KEY_GUNSMOKE):
		apply_live_gunsmoke(str(settings[GraphicsSettings.KEY_GUNSMOKE]))
	if settings.has(GraphicsSettings.KEY_SIGHT_BLUR):
		set_sight_blur(bool(settings[GraphicsSettings.KEY_SIGHT_BLUR]))
	if settings.has(GraphicsSettings.KEY_GUN_BOB):
		set_gun_bob(bool(settings[GraphicsSettings.KEY_GUN_BOB]))
	_apply_weapon_lighting(settings, false)


func apply_live_gunsmoke(value: String) -> String:
	var mode: String = value if GUNSMOKE_MODES.has(value) else GraphicsSettings.GUNSMOKE_DEFAULT
	set_gunsmoke_mode(mode)
	return _gunsmoke_mode


func _free_world_node(node: Node, exiting: bool) -> void:
	if not is_instance_valid(node):
		return
	_world_nodes.erase(node)
	if node.get_parent() != null and not exiting:
		node.get_parent().remove_child(node)
	node.queue_free()


func _gun_light_share() -> float:
	var percent: float = float(GraphicsSettings.read(_graphics_settings(), GraphicsSettings.KEY_GUN_AMBIENT_LIGHT))
	return clampf(percent / 100.0, 0.0, 1.0)


func _graphics_settings() -> Dictionary:
	return GraphicsSettings.normalize_settings(_options_graphics) \
		if not _options_graphics.is_empty() else GraphicsSettings.load_settings()

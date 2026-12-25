extends RefCounted
## The Gatlings standing in the world and the items lying in it, drawn by the match presenter from its
## source's records. `present_gatlings` runs after the owner's weapon each frame.

const GatlingAssemblyView = preload("res://scripts/presentation/weapons/gatling_assembly_view.gd")
const WorldItemView = preload("res://scripts/presentation/items/world_item_view.gd")
const ItemCatalogue = preload("res://scripts/domain/items/item_catalogue.gd")
const ContentCatalogue = preload("res://scripts/adapters/content/content_catalogue.gd")
const MapItemRules = preload("res://scripts/domain/maps/map_item_rules.gd")
const GlbSceneCache = preload("res://scripts/presentation/weapons/glb_scene_cache.gd")

## The spinning loop and WP_GATLING's flashSound[0..3] (cg_main.c:1205-1215, cg_weapons.c:753-759).
const GATLING_LOOP_SOUND: String = "sound/weapons/gatling_loop.wav"
const GATLING_SHOT_SOUND: String = "sound/weapons/gatling_%d.wav"
## The dollars the three money models are prewarmed with (`MapItemRules.money_model`).
const ITEM_PREWARM_MONEY: Array[int] = [1, 10, 100]

var world_parent: Node3D = null
var source: Object = null
var draws_guns: bool = false
var draws_items: bool = false
var world_gatlings: Dictionary = {}
var world_items: Dictionary = {}
var item_views_built: int = 0
## Gunner id -> the gun id they work, as last drawn, for their shots' muzzle.
var gatling_gunners: Dictionary = {}
var _inspect_sound: Callable
var _listening_camera: Callable
var _drawn_gun_ids: Dictionary = {}
var _first_person: bool = false


func _init(inspect_sound: Callable, listening_camera: Callable) -> void:
	_inspect_sound = inspect_sound
	_listening_camera = listening_camera


func attach(parent: Node3D, match_source: Object, guns_listed: bool, items_listed: bool) -> void:
	world_parent = parent
	source = match_source
	draws_guns = guns_listed
	draws_items = items_listed


## The owner's included: in first person the owner sees its staged build, their magazine and their hand on the
## crank (CG_Turret). Returns their row for the weapon view's mount; then call `retire_gatlings`.
func present_gatlings(elapsed: int, owner_id: String, owner_actor: Node3D, first_person_view: bool) -> Dictionary:
	var present: Dictionary = {}
	var owner_gun: Dictionary = {}
	var first_person := false
	gatling_gunners.clear()
	if draws_guns:
		first_person = first_person_view
		for gun: Dictionary in source.call("gatling_list"):
			var gun_id: String = str(gun.get("id", ""))
			present[gun_id] = true
			var assembly: Node3D = world_gatlings.get(gun_id) as Node3D
			if not is_instance_valid(assembly):
				assembly = GatlingAssemblyView.new()
				assembly.name = "WorldGatling_" + gun_id
				world_parent.add_child(assembly)
				world_gatlings[gun_id] = assembly
				var loop: Dictionary = _inspect_sound.call(GATLING_LOOP_SOUND)
				if bool(loop.get("playback_available", false)) and loop.get("stream") is AudioStream:
					assembly.call("set_loop_stream", loop.stream)
				var shots: Array[AudioStream] = []
				for number: int in range(1, 5):
					var shot: Dictionary = _inspect_sound.call(GATLING_SHOT_SOUND % number)
					if bool(shot.get("playback_available", false)) and shot.get("stream") is AudioStream:
						shots.append(shot.stream)
				assembly.call("set_shot_streams", shots)
			var own: bool = not owner_id.is_empty() and str(gun.get("gunner_id", "")) == owner_id
			if own:
				gun = _with_owner_aim(gun, owner_actor)
				owner_gun = gun
			if not str(gun.get("gunner_id", "")).is_empty():
				gatling_gunners[str(gun.gunner_id)] = gun_id
			assembly.call("present_turret", gun, elapsed, first_person, own and first_person, own)
	_drawn_gun_ids = present
	_first_person = first_person
	return owner_gun


func retire_gatlings(owner_gun: Dictionary, owner_actor: Node3D) -> void:
	for gun_id: String in world_gatlings.keys():
		if not _drawn_gun_ids.has(gun_id):
			var gone: Node3D = world_gatlings[gun_id] as Node3D
			if is_instance_valid(gone):
				gone.queue_free()
			world_gatlings.erase(gun_id)


## Only the owner's row learns whether their aim fires from the bottom barrel (their boxed aim): the hosts'
## rows do not carry a gunner's aim mode, and a bot's commands are Original aim.
func _with_owner_aim(gun: Dictionary, owner_actor: Node3D) -> Dictionary:
	var body: Node = owner_actor as Node
	if gun.has("barrel_aim") or not is_instance_valid(body) or not body.has_method("is_boxed_aim_enabled"):
		return gun
	var row: Dictionary = gun.duplicate()
	row["barrel_aim"] = bool(body.call("is_boxed_aim_enabled"))
	return row


## One death can drop several weapons in a single frame.
func present_items() -> void:
	if not draws_items:
		return
	FrameProfiler.begin(&"visuals/items")
	var present: Dictionary = {}
	for record: Dictionary in source.call("item_list"):
		var item_id: String = str(record.get("item_id", 0))
		present[item_id] = true
		var view: Node3D = world_items.get(item_id) as Node3D
		if not is_instance_valid(view):
			view = WorldItemView.new()
			item_views_built += 1
			view.name = "WorldItem_" + item_id
			world_parent.add_child(view)
			world_items[item_id] = view
		view.call("present", record)
	for item_id: String in world_items.keys():
		if not present.has(item_id):
			var gone: Node3D = world_items[item_id] as Node3D
			if is_instance_valid(gone):
				gone.queue_free()
			world_items.erase(item_id)
	FrameProfiler.end(&"visuals/items")


## Only the bare scene is built and freed, not a view: a model that carries its own material (the
## molotov's bottle) logs engine errors when it is freed.
func prewarm_item_views(prewarm_enabled: bool) -> void:
	if not prewarm_enabled or not draws_items:
		return
	var models: Array[String] = []
	for weapon_type: Variant in ItemCatalogue.WEAPON_CLASS_BY_TYPE:
		models.append(ItemCatalogue.world_model(str(ItemCatalogue.WEAPON_CLASS_BY_TYPE[weapon_type])))
	models.append(ItemCatalogue.world_model("item_boiler_plate"))
	for dollars: int in ITEM_PREWARM_MONEY:
		models.append(MapItemRules.money_model(dollars))
	var done: Dictionary = {}
	for model_path: String in models:
		if model_path.is_empty() or done.has(model_path):
			continue
		done[model_path] = true
		var record: Dictionary = ContentCatalogue.record_for(WorldItemView.SOURCE_PACKAGE + model_path)
		var glb: Dictionary = ContentCatalogue.glb_for_record(record)
		var fps := float(record.get("fps", 0.0))
		if glb.is_empty() or not is_finite(fps) or fps <= 0.0:
			continue
		var built: Variant = GlbSceneCache.instantiate(str(glb["path"]), fps, str(glb["asset_id"]))
		if built is Node:
			(built as Node).free()


func free_all() -> void:
	for assembly: Node3D in world_gatlings.values():
		if is_instance_valid(assembly):
			assembly.queue_free()
	world_gatlings.clear()
	gatling_gunners.clear()
	for item: Node3D in world_items.values():
		if is_instance_valid(item):
			item.queue_free()
	world_items.clear()

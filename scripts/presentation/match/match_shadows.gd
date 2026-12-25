extends RefCounted
## The match presenter's player shadows: the blob, its world shader hook, the map's live sun-shadow
## node and the hidden bodies drawn for the sun camera alone.

const ParticipantReplica = preload("res://scripts/domain/participants/participant_replica.gd")
const GraphicsSettings = preload("res://scripts/adapters/graphics/graphics_settings.gd")
const WorldCapsuleShadows = preload("res://scripts/presentation/shadows/world_capsule_shadows.gd")
const PlayerBlobShadow = preload("res://scripts/presentation/shadows/player_blob_shadow.gd")
const MapSunShadows = preload("res://scripts/presentation/shadows/map_sun_shadows.gd")
const DeathPresentation = preload("res://scripts/presentation/death/death_presentation.gd")

## The bake holds no entity shadow, so a moving brush entity is new light.
const SUN_SHADOW_MOVERS: Array[String] = ["func_door", "func_door_rotating", "func_plat", "func_train",
	"func_bobbing", "func_rotating", "func_pendulum", "func_button"]

var shadows: String = GraphicsSettings.SHADOWS_DEFAULT
## The hook is made at `configure` and kept to the end; the blob exists only while it is drawn.
var _shadow_hook: Node = null
var _shadow_blob: Node3D = null
## Null unless `live`, not withheld, and the map is admitted with a sun strong enough for the split.
var sun_shadows_node: Node = null
var options_sun_shadows: Dictionary = {}
var live_shadows_withheld: String = ""
var _sun_shadow_owner_root: Node3D = null
var sun_only_views: Dictionary = {}
## Not part of `posed_ids`, which counts the bodies the camera is looking at.
var hidden_bodies_posed: int = 0
var _views: Dictionary
var _pending_views: Array[String]
var _promoted_hidden: Dictionary
var _own_anchors: Dictionary
var _world_nodes: Array[Node]
var _add_world_node: Callable
var _free_world_node: Callable
var _place_anchor: Callable
var _present_body: Callable
var _world_parent: Node3D = null
var _death: DeathPresentation = null


func _init(views: Dictionary, pending_views: Array[String], promoted_hidden: Dictionary, own_anchors: Dictionary,
		world_nodes: Array[Node], add_world_node: Callable, free_world_node: Callable, place_anchor: Callable,
		present_body: Callable) -> void:
	_views = views
	_pending_views = pending_views
	_promoted_hidden = promoted_hidden
	_own_anchors = own_anchors
	_world_nodes = world_nodes
	_add_world_node = add_world_node
	_free_world_node = free_world_node
	_place_anchor = place_anchor
	_present_body = present_body


func attach(world_parent: Node3D, death: DeathPresentation) -> void:
	_world_parent = world_parent
	_death = death


## A `live` chosen mid-match takes effect at the next map load: the node gathers the map with its
## doors shut. Anything unknown is `live`, the default.
func set_shadows(value: String) -> void:
	shadows = shadows_value(value)
	if shadows != "live":
		release_sun_shadows()
	update_blob()


static func shadows_value(value: String) -> String:
	return value if GraphicsSettings.SHADOWS.has(value) else GraphicsSettings.SHADOWS_DEFAULT


func shadow_hook() -> Node:
	return _shadow_hook if is_instance_valid(_shadow_hook) else null


func shadow_blob() -> Node3D:
	return _shadow_blob if is_instance_valid(_shadow_blob) else null


func sun_shadows() -> Node:
	return sun_shadows_node if is_instance_valid(sun_shadows_node) else null


## A live node is kept and its product is on (`cache`, `ready`).
func live_shadows_drawn() -> bool:
	return is_instance_valid(sun_shadows_node) and bool(sun_shadows_node.call("is_drawing"))


## Wherever the live shadows are not drawn, so that a player always has a shadow.
func _draws_blob() -> bool:
	return shadows != "live" or not live_shadows_drawn()


## Safe to repeat.
func update_blob() -> void:
	if not is_instance_valid(_shadow_hook):
		return
	if _draws_blob():
		if not is_instance_valid(_shadow_blob):
			_shadow_blob = PlayerBlobShadow.new() as Node3D
			_shadow_blob.name = "PlayerBlobShadow"
			_shadow_blob.set("world_hook", _shadow_hook)
			_add_world_node.call(_shadow_blob)
	else:
		# Leaving, the blob hands the hook an empty mark list (player_blob_shadow.gd `_exit_tree`).
		_free_world_node.call(_shadow_blob, false)
		_shadow_blob = null


## Before any live node, so that node's receiver variant goes on top of the hook's. Kept to the end
## whatever the value, so a change of it never swaps a shader in play.
func attach_shadow_hook(grid: Variant) -> void:
	var world_parent: Node3D = _world_parent
	if not is_instance_valid(world_parent) or is_instance_valid(_shadow_hook):
		return
	_shadow_hook = WorldCapsuleShadows.new()
	_shadow_hook.name = "PlayerShadowHook"
	_shadow_hook.set("light_grid", grid as RefCounted if grid is RefCounted else null)
	_shadow_hook.set("capsules_enabled", false)
	_add_world_node.call(_shadow_hook)
	_shadow_hook.call("attach", world_parent)


## The node joins the world before `begin`: its pass must hold the global shader parameters before its
## hook converts a material. One with nothing to do (`off`, `not_admitted`, `weak_sun`) leaves at once.
func begin_sun_shadows(arena_value: Variant, owner_actor: Node3D, owner_id: String) -> void:
	var world_parent: Node3D = _world_parent
	if not (arena_value is RefCounted) or not is_instance_valid(world_parent):
		return
	if not live_shadows_withheld.is_empty():
		print("SUN_SHADOWS withheld for this match, the blob is drawn: %s" % live_shadows_withheld)
		return
	var arena: RefCounted = arena_value as RefCounted
	var node: Node = MapSunShadows.new()
	node.name = "SunShadows"
	world_parent.add_child(node)
	var status: Dictionary = node.call("begin", arena, options_sun_shadows)
	var state: String = str(status.get("state", ""))
	if state == MapSunShadows.STATE_OFF or state == MapSunShadows.STATE_NOT_ADMITTED or state == MapSunShadows.STATE_WEAK_SUN:
		world_parent.remove_child(node)
		node.free()
		return
	_world_nodes.append(node)
	sun_shadows_node = node
	node.connect(&"state_changed", _on_sun_shadows_state)
	for id: String in _views:
		node.call("add_caster_root", _views[id] as Node3D)
	if is_instance_valid(_death):
		node.call("add_caster_root", _death, [_death.gore, _death.blood])
	follow_owner_sun_shadow(owner_actor, owner_id)
	for mover: Node3D in _sun_shadow_movers(arena):
		node.call("add_caster_root", mover)


func add_caster_view(view: Node3D) -> void:
	if is_instance_valid(sun_shadows_node):
		sun_shadows_node.call("add_caster_root", view)


func _on_sun_shadows_state(_state: String) -> void:
	# Off for good, the node has dropped the sun-only views.
	if not _live_node_working():
		release_sun_only_views()
	update_blob()


## Draws or may yet draw.
func _live_node_working() -> bool:
	if not is_instance_valid(sun_shadows_node):
		return false
	var state: String = str(sun_shadows_node.call("state"))
	return state == MapSunShadows.STATE_BUILDING or state == MapSunShadows.STATE_STAGING \
		or state == MapSunShadows.STATE_CACHE or state == MapSunShadows.STATE_READY


## Excludes the owner's third-person view (a caster root of its own) and their camera (the gun is drawn in a
## private world). Moves with `set_view_owner`.
func follow_owner_sun_shadow(owner_actor: Node3D, owner_id: String) -> void:
	if not is_instance_valid(sun_shadows_node):
		return
	if is_instance_valid(_sun_shadow_owner_root):
		sun_shadows_node.call("remove_caster_root", _sun_shadow_owner_root)
	_sun_shadow_owner_root = null
	if not is_instance_valid(owner_actor):
		return
	var exclude: Array = []
	if _views.has(owner_id):
		exclude.append(_views[owner_id])
	if owner_actor.has_method("get_camera"):
		var camera: Variant = owner_actor.call("get_camera")
		if camera is Node and is_instance_valid(camera as Node):
			exclude.append(camera)
	if bool(sun_shadows_node.call("add_caster_root", owner_actor, exclude)):
		_sun_shadow_owner_root = owner_actor


## An entity's own subtree is not searched further.
static func _sun_shadow_movers(arena: RefCounted) -> Array[Node3D]:
	var found: Array[Node3D] = []
	var geometry_value: Variant = arena.get("geometry")
	if geometry_value is Node3D and is_instance_valid(geometry_value as Node3D):
		_collect_movers(geometry_value as Node3D, found)
	return found


static func _collect_movers(node: Node, into: Array[Node3D]) -> void:
	for child: Node in node.get_children():
		var fields: Variant = child.get("source_fields")
		if fields is Dictionary:
			if child is Node3D and SUN_SHADOW_MOVERS.has(str((fields as Dictionary).get("classname", "")).to_lower()):
				into.append(child as Node3D)
			continue
		_collect_movers(child, into)


## Disconnected first: its `cancelled` must not bring a blob into a world that is leaving.
func release_sun_shadows(exiting: bool = false) -> void:
	if is_instance_valid(sun_shadows_node) and sun_shadows_node.is_connected(&"state_changed", _on_sun_shadows_state):
		sun_shadows_node.disconnect(&"state_changed", _on_sun_shadows_state)
	release_sun_only_views()
	if is_instance_valid(sun_shadows_node):
		sun_shadows_node.call("release", exiting)
	_free_world_node.call(sun_shadows_node, exiting)
	sun_shadows_node = null
	_sun_shadow_owner_root = null


## `exiting`: a child cannot be removed from a parent that is going too. The live node must be gone
## already: its receiver variant sits on the hook's.
func release_shadow_hook(exiting: bool = false) -> void:
	_free_world_node.call(_shadow_blob, exiting)
	_shadow_blob = null
	if is_instance_valid(_shadow_hook):
		_shadow_hook.call("detach")
	_free_world_node.call(_shadow_hook, exiting)
	_shadow_hook = null


## The original draws the shadow of a body the camera is inside (`CG_Player` runs for that player;
## `RF_THIRD_PERSON` hides only the model), so the shadows read this key, not the node's visibility.
func shadow_when_hidden(id: String, allowed: bool) -> void:
	var view: Node3D = _views.get(id) as Node3D
	if is_instance_valid(view) and bool(view.get_meta(PlayerBlobShadow.META_WHEN_HIDDEN, false)) != allowed:
		view.set_meta(PlayerBlobShadow.META_WHEN_HIDDEN, allowed)


## Dead, the owner's hidden body plays its death clip instead (`advance`).
## `replica` is the frame's one read of the owner: never a read of its own.
func pose_hidden_owner(id: String, elapsed: int, replica: ParticipantReplica, owner_actor: Node3D, spectating: bool) -> void:
	if not _wants_hidden_pose() or spectating or not _hidden_body_ready(id):
		set_sun_only(id, false)
		return
	if replica == null or replica.id != id or not replica.spawned or not replica.alive:
		set_sun_only(id, false)
		return
	_take_owner_stance(replica, owner_actor)
	# Nothing else places a network client's own anchor while the owner lives.
	if _own_anchors.has(id):
		_place_anchor.call(id, replica)
	set_sun_only(id, true)
	_present_body.call(id, _views[id] as Node3D, replica, elapsed)
	hidden_bodies_posed += 1


func _wants_hidden_pose() -> bool:
	return _live_node_working()


func _hidden_body_ready(id: String) -> bool:
	return not _pending_views.has(id) and not _death.is_dead(id) and not _promoted_hidden.has(id)


## `advance` also asks that the player stands in the world and is alive.
func casts_hidden(id: String) -> bool:
	return _live_node_working() and _hidden_body_ready(id)


## A network client's replica of the owner is a round trip behind their own turn, crouch and lean,
## which their shadow must not be. A body that cannot say (a fixture, an observer) leaves it as it is.
func _take_owner_stance(replica: ParticipantReplica, owner_actor: Node3D) -> void:
	if not is_instance_valid(owner_actor) or not owner_actor.has_method("get_aim") or not owner_actor.has_method("is_crouched") \
			or not owner_actor.has_method("get_lean"):
		return
	var aim: Vector2 = owner_actor.call("get_aim")
	replica.yaw = aim.x
	replica.pitch = aim.y
	replica.crouched = bool(owner_actor.call("is_crouched"))
	replica.lean = float(owner_actor.call("get_lean"))
	replica.position = owner_actor.global_position
	if owner_actor is CharacterBody3D:
		replica.velocity = (owner_actor as CharacterBody3D).velocity


## On, the view is made visible: a hidden node is drawn by no camera, the sun's included. Off hides it;
## a caller that wants it drawn says so after. Safe every frame.
func set_sun_only(id: String, on: bool) -> void:
	if sun_only_views.has(id) == on:
		return
	var view: Node3D = _views.get(id) as Node3D
	if on:
		if not is_instance_valid(view) or not is_instance_valid(sun_shadows_node) or not bool(sun_shadows_node.call("set_sun_only_root", view, true)):
			return
		sun_only_views[id] = true
		view.visible = true
		return
	sun_only_views.erase(id)
	if not is_instance_valid(view):
		return
	if is_instance_valid(sun_shadows_node):
		sun_shadows_node.call("set_sun_only_root", view, false)
	view.visible = false


## A ragdoll handed back shows the view it was taken from, whoever's it is; a body a camera is inside
## is hidden again so that no frame draws it for that camera.
func hide_camera_body(id: String, owner_id: String, owner_body_visible: bool, followed_id: String) -> void:
	if id.is_empty() or not _views.has(id) or sun_only_views.has(id):
		return
	if (id == owner_id and not owner_body_visible) or id == followed_id:
		(_views[id] as Node3D).visible = false


## Before the live node goes, before a restart, before anything copies one.
func release_sun_only_views() -> void:
	for id: String in sun_only_views.keys():
		set_sun_only(id, false)

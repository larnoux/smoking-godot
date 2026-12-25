# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Owns the arena and nodes added by a successful build. A refusal frees nothing.
## Preload only dependencies the network client already loads.

const MapCatalogue = preload("res://scripts/domain/maps/map_catalogue.gd")
const MapCatalogueSource = preload("res://scripts/adapters/maps/map_catalogue_source.gd")
const Fixtures = preload("res://scripts/adapters/arenas/diagnostic_fixtures.gd")
const ArenaFactory = preload("res://scripts/adapters/maps/map_arena_factory.gd")
const MapLoadExtension = preload("res://scripts/adapters/maps/map_load_extension.gd")
## The factory preloads these two already.
const Arena = preload("res://scripts/gameplay/contracts/arena.gd")
const MapArena = preload("res://scripts/adapters/maps/map_arena.gd")


class Request extends RefCounted:
	## Must be in the tree.
	var parent: Node3D = null
	var world_id: String = ""
	## "" builds the world straight under `parent`. A name makes a child of that name first and
	## builds under it (the server's `World`).
	var world_parent_name: String = ""
	## How many bodies a box fixture is sized for.
	var roster_size: int = 0
	## A box fixture's meshes and lights; no map reads it. The Western yard is built as
	## collision only and the host that looks at it dresses it afterwards.
	var drawn: bool = false
	## No box reads it.
	var collisions_only: bool = false
	## The sky, the light grid and the speakers, for a host that draws the map. A copy nobody
	## looks at sets none, and its load builds no view.
	var map_load_extension: MapLoadExtension = null
	## Refuse a map the catalogue lists but nothing can build, once the world child exists.
	var require_playable: bool = false
	## Refuse a real map with nobody at the keyboard (`canyon_requires_human`).
	var map_needs_local_human: bool = false
	var has_local_human: bool = false
	## Leaves the map's pool unproven, so the caller can run `MapArena.prove_spawns` in a physics frame.
	var defer_spawn_proof: bool = false


## Empty when the world was built. Otherwise the refusal.
var error: String = ""
var is_map: bool = false
## The request's parent, or the child it named. Null when the catalogue does not hold the id.
var world_root: Node3D = null
## Every child the step added to the request's parent, in tree order, refused build included.
var nodes: Array[Node] = []
## Null for a box fixture and for a map refused before it had one.
var arena: Arena = null
## 0 for a box.
var load_us: int = 0

var _disposed: bool = false


## Never yields, because a client's whole welcome, from the packet to `MSG_WORLD_BUILT`, is one call.
static func build(request: Request) -> RefCounted:
	var world: RefCounted = new()
	world.call(&"_build", request)
	return world


func is_disposed() -> bool:
	return _disposed


## With `release_arena` the arena's own `release` runs first. A node already queued is still
## taken out of the tree, because the arena's `release` queues a map's nodes where they hang
## and a host may build the next world under the same parent in the same names. It is safe to
## call twice, and after the parent was freed.
func dispose(release_arena: bool) -> void:
	if _disposed:
		return
	_disposed = true
	if release_arena:
		_release_arena()
	arena = null
	for index: int in nodes.size():
		_take_out(nodes[index])
	nodes.clear()
	world_root = null


func _build(request: Request) -> void:
	var entry: MapCatalogue.Entry = MapCatalogueSource.shared().entry(request.world_id)
	if entry == null:
		error = "invalid_fixture: %s" % request.world_id
		return
	is_map = entry.is_map()
	var parent: Node3D = request.parent
	var before: Array[Node] = []
	if is_instance_valid(parent):
		before = parent.get_children()
	world_root = _make_root(request)
	error = _build_map(entry, request) if is_map else _build_box(request)
	if is_instance_valid(parent):
		for child: Node in parent.get_children():
			if not before.has(child):
				nodes.append(child)


## Made before anything is checked.
func _make_root(request: Request) -> Node3D:
	if request.world_parent_name.is_empty():
		return request.parent
	var root: Node3D = Node3D.new()
	root.name = request.world_parent_name
	request.parent.add_child(root)
	return root


func _build_box(request: Request) -> String:
	return Fixtures.build(world_root, request.world_id, request.roster_size, request.drawn)


func _build_map(entry: MapCatalogue.Entry, request: Request) -> String:
	if request.map_needs_local_human and not request.has_local_human:
		return "canyon_requires_human"
	if request.require_playable and not entry.playable:
		return "%s: %s" % [entry.reason, entry.id]
	var made: MapArena = ArenaFactory.for_map(entry) as MapArena
	if made == null:
		return ArenaFactory.not_playable_error(entry.id)
	arena = made
	if request.defer_spawn_proof:
		made.prepare_spawns_on_load = false
	if request.map_load_extension != null:
		made.load_extension = request.map_load_extension
	var load_error: String = made.load_into(world_root, request.collisions_only)
	load_us = made.load_us
	return load_error


func _release_arena() -> void:
	if arena != null:
		arena.release()


## Untyped because a node the parent already took with it is a freed instance, and a freed
## instance may not be passed where a `Node` is declared.
func _take_out(candidate: Variant) -> void:
	if not is_instance_valid(candidate):
		return
	var node: Node = candidate as Node
	if node == null:
		return
	if node.get_parent() != null:
		node.get_parent().remove_child(node)
	node.queue_free()

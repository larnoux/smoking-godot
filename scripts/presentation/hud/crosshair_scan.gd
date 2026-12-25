# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed adaptation of Smokin' Guns v1.1 CG_ScanForCrosshairEntity at revision
# 633725a6276cf2ab1be878d37fde0c953e79668a.
# Original notices: Copyright (C) 1999-2005 Id Software, Inc.;
# Copyright (C) 2000-2003 Iron Claw Interactive;
# Copyright (C) 2005-2010 Smokin' Guns.
# Distributed under GPL-2.0-or-later, WITHOUT ANY WARRANTY.
extends RefCounted
## What is under the reticle (`CG_ScanForCrosshairEntity`, `cg_draw.c:2893-2964`), and the
## test that turns a teammate on it into the friend crosshair. Answered fresh every frame.

const SourceSpace = preload("res://scripts/adapters/combat/source_space.gd")
const Gametype = preload("res://scripts/domain/modes/gametype.gd")
const TeamState = preload("res://scripts/domain/modes/team_state.gd")
const CollisionLayers = preload("res://scripts/domain/combat/collision_layers.gd")

## `cg_draw.c:2902`: `VectorMA(start, 131072, viewaxis[0], end)`, in source units.
const TRACE_LENGTH_UNITS: float = 131072.0
const TRACE_LENGTH: float = TRACE_LENGTH_UNITS / SourceSpace.UNITS_PER_METRE
## `CONTENTS_SOLID|CONTENTS_BODY`, as `match_session`'s and `network_client`'s layers.
## Corpses (8) and Gatling columns (4) stay out: `CONTENTS_CORPSE` is not in the source's mask.
const WORLD_LAYER: int = CollisionLayers.WORLD_LAYER
const ACTOR_LAYER: int = 2
const MASK: int = WORLD_LAYER | ACTOR_LAYER
## `network_client._build_proxy_body`'s node name, before the participant id.
const PROXY_PREFIX: String = "ProxyBody_"


## The slot of the participant under the reticle, or -1. Every body the camera hangs from is
## skipped, as the trace skips `cg.snap->ps.clientNum`.
static func slot_under_reticle(space: PhysicsDirectSpaceState3D, camera: Camera3D, roster: Array[String]) -> int:
	if space == null or camera == null or roster.is_empty():
		return -1
	var from: Vector3 = camera.global_position
	var forward: Vector3 = -camera.global_transform.basis.z
	var query: PhysicsRayQueryParameters3D = PhysicsRayQueryParameters3D.create(from, from + forward * TRACE_LENGTH, MASK, own_bodies(camera))
	var hit: Dictionary = space.intersect_ray(query)
	if hit.is_empty():
		return -1
	return participant_slot(hit.get("collider") as Object, roster)


static func own_bodies(camera: Node) -> Array[RID]:
	var found: Array[RID] = []
	var node: Node = camera
	while node != null:
		if node is CollisionObject3D:
			found.append((node as CollisionObject3D).get_rid())
		node = node.get_parent()
	return found


## Only a body on the actor layer counts: a dead, vacant or ghosted player has no layer.
static func participant_slot(collider: Object, roster: Array[String]) -> int:
	var body: CollisionObject3D = collider as CollisionObject3D
	if body == null or (body.collision_layer & ACTOR_LAYER) == 0:
		return -1
	var body_name: String = String(body.name)
	var slot: int = roster.find(body_name)
	if slot < 0 and body_name.begins_with(PROXY_PREFIX):
		slot = roster.find(body_name.substr(PROXY_PREFIX.length()))
	return slot


## `cg_draw.c:2948-2949`. Asked first, so a free-for-all or Duel match casts no ray at all.
static func applies(gametype: int, viewer_team: int) -> bool:
	return Gametype.is_team_gametype(gametype) and viewer_team < TeamState.TEAM_SPECTATOR


## `cg_draw.c:2948-2952`: `team_t` values compared as integers, as
## `cgs.clientinfo[n].team == PERS_TEAM` does.
static func is_friend(gametype: int, viewer_team: int, hit_team: int) -> bool:
	return applies(gametype, viewer_team) and hit_team == viewer_team

# SPDX-License-Identifier: GPL-2.0-or-later
extends "res://scripts/adapters/maps/map_entity_replication.gd"
## The node every match host builds for its map: one entity world per match. A local
## match steps it for the session; a dedicated server steps it with `every_player_equal`;
## a network client holds a replica that only applies what the server publishes. Many
## callers name this path, so the name stays though the work lives in the chain it
## extends: `map_interaction_adapter.gd` (shared queries), `map_entity_host.gd` (the
## world per tick), `map_match_interactions.gd` (turns, doors, shots),
## `map_entity_replication.gd` (records and prediction).

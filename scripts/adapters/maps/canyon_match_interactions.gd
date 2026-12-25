# SPDX-License-Identifier: GPL-2.0-or-later
extends "res://scripts/adapters/maps/map_entity_replication.gd"
## The node every match host builds for its map: one entity world per match. A local match and a
## dedicated server step it; a network client holds a replica that applies the server's records.
## Many callers name this path, so the name stays; the work is in the chain of scripts it extends.

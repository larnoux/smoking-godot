# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived Duel seating arithmetic: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/game/g_main.c -- SetupNextRound's
# session sizes (:3031-3075) and SetupSession's least-used part search (:2950-2975).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2010 Smokin' Guns
# This adaptation is free software under the GNU General Public License as
# published by the Free Software Foundation, version 2 or later. It is
# distributed WITHOUT ANY WARRANTY; see the GPL for details.
extends RefCounted
## How many sessions a wave seats and of what size, and which free parts tie for least
## used. Reads only its arguments; the scheduler picks the players and draws the roll.


## `SetupNextRound`'s sizes, one entry per session in setup order: 3 for a trio, else 2.
static func session_sizes(players: int, part_count: int, enable_trio: int, force_trio: int) -> PackedInt32Array:
	var sessions: int = 0
	var triples: int = 0

	if force_trio == 0:
		if players % 2 != 0:
			sessions = (players - 1) / 2
			# `:3037-3039`: exactly one trio, and only when du_enabletrio is set.
			if enable_trio != 0:
				triples = 1
		else:
			sessions = players / 2
	else:
		# `:3045-3058`, carried as written. `triples` is -1 for one player, which the
		# two-player guard (`:3176`) keeps unreachable.
		if players % 3 != 0:
			if players % 3 == 1:
				sessions = (players - 1) / 3 + 1
				triples = sessions - 2
			else:
				sessions = (players - 2) / 3 + 1
				triples = sessions - 1
		else:
			sessions = players / 3
			triples = sessions

	# `:3061-3062`: one session per part; the unseated are queued for the next wave.
	if sessions > part_count:
		sessions = part_count

	var sizes := PackedInt32Array()
	for _index: int in sessions:
		var numplayers: int = 2
		if triples != 0:
			numplayers = 3
			triples -= 1
		sizes.append(numplayers)
	return sizes


## Zero-based parts not in use whose use count is the lowest, ascending; empty when every
## part is taken.
static func least_used_free_parts(part_count: int, part_inuse: PackedByteArray, part_used: PackedInt32Array) -> PackedInt32Array:
	var min_used: int = 9999
	var candidates := PackedInt32Array()
	for part: int in part_count:
		if part_inuse[part] != 0:
			continue
		if part_used[part] < min_used:
			candidates.clear()
			candidates.append(part)
			min_used = part_used[part]
			continue
		if part_used[part] == min_used:
			candidates.append(part)
	return candidates

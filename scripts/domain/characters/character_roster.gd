# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The character models a roster wears, in slot order, one table for every host and map.
## The server picks from here and puts the index on the wire, so every client shows the
## same face. A headless server only names these, never loads them.

const CHARACTER_IDS: Array[String] = ["wq_male1", "wq_female1", "wq_male2", "wq_male3"]


## Wraps round when the roster outgrows the table.
static func character_for_slot(slot: int) -> String:
	if CHARACTER_IDS.is_empty():
		return ""
	return CHARACTER_IDS[posmod(slot, CHARACTER_IDS.size())]

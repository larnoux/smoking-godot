# SPDX-License-Identifier: GPL-2.0-or-later
## Exposes each account only to its owner. Sandbox matches have no economy.
## The port exists before initialize_match creates the economy. Call [method bind_economy]
## immediately after each assignment or reads will miss the replacement.
extends RefCounted

## Shared and read-only, not a fresh `{}` per read: a sandbox match asks on every owner read.
const NO_ACCOUNT: Dictionary = {}

var _economy: RefCounted = null


func _init(economy: RefCounted) -> void:
	_economy = economy


## Null for a match without an economy.
func bind_economy(economy: RefCounted) -> void:
	_economy = economy


## Empty when the match has no economy or no account for `id`.
func snapshot(id: String) -> Dictionary:
	if _economy == null:
		return NO_ACCOUNT
	var wallet: Variant = _economy.snapshot(id)
	return wallet as Dictionary if wallet is Dictionary else NO_ACCOUNT

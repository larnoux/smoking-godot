extends RefCounted
## A round doctrine of the team planner as data: what each name on a role's menu does is one row of `_ROWS`, and the planner
## reads these traits instead of comparing names. A PORT INVENTION (ADR 0015). Records are shared and built once when the
## script loads, so nothing may write their fields.

const RUSH_A: String = "rush_a"
const RUSH_B: String = "rush_b"
const SPLIT: String = "split"
const READ: String = "read"
const EXIT_FIRST: String = "exit_first"
const ROBBER_MENU: Array[String] = [RUSH_A, RUSH_B, SPLIT, READ, EXIT_FIRST]
const STACK_A: String = "stack_a"
const STACK_B: String = "stack_b"
const SPREAD: String = "spread"
const EXITS: String = "exits"
const DEFENDER_MENU: Array[String] = [STACK_A, STACK_B, SPREAD, EXITS]

const _ROBBER: String = "robber"
## A trait a row leaves out has the value of `NONE`'s.
const _ROWS: Dictionary = {
	RUSH_A: {"fixed_pedestal": 0, "one_bag": true},
	RUSH_B: {"fixed_pedestal": 1, "one_bag": true},
	SPLIT: {"splits_followers": true},
	READ: {"reads_defence": true, "one_bag": true},
	EXIT_FIRST: {"exit_group": true, "one_bag": true},
	STACK_A: {"guard_pedestal": 0},
	STACK_B: {"guard_pedestal": 1},
	SPREAD: {},
	EXITS: {"holds_exits": true},
}

static var NONE = _make("", false, {})
static var _ROBBER_RECORDS: Dictionary = _records(ROBBER_MENU)
static var _DEFENDER_RECORDS: Dictionary = _records(DEFENDER_MENU)

var name: String = ""
var played: bool = false
## A rush: every runner at this pedestal while it is believed in. -1 for none.
var fixed_pedestal: int = -1
## Every runner goes for the one bag chosen, and a breach sends nobody to another.
var one_bag: bool = false
var splits_followers: bool = false
var reads_defence: bool = false
var exit_group: bool = false
## A stack: every guard defends this pedestal's bag. -1 for none.
var guard_pedestal: int = -1
var holds_exits: bool = false


## The doctrine the snapshot's side plays: its `doctrine` when that is on its role's menu (a defender's only with `defend`),
## else `NONE`.
static func of(snapshot: Dictionary):
	var doctrine: String = str(snapshot.get("doctrine", ""))
	if doctrine.is_empty():
		return NONE
	if str(snapshot.get("role", "")) == _ROBBER:
		return _ROBBER_RECORDS.get(doctrine, NONE)
	return _DEFENDER_RECORDS.get(doctrine, NONE) if bool(snapshot.get("defend", false)) else NONE


static func _records(menu: Array[String]) -> Dictionary:
	var out: Dictionary = {}
	for doctrine: String in menu:
		out[doctrine] = _make(doctrine, true, _ROWS[doctrine] as Dictionary)
	return out


static func _make(doctrine: String, is_played: bool, traits: Dictionary):
	var record = new()
	record.name = doctrine
	record.played = is_played
	for field: String in traits:
		assert(field in record, "a doctrine row names no trait %s" % field)
		record.set(field, traits[field])
	return record

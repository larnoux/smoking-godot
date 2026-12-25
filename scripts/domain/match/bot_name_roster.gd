## Deals bot names from one seeded shuffle of `bots.txt`, after G_AddRandomBot (g_bot.c:245-330).
## The port keeps names unique across teams, not per side (g_bot.c:255-260), and numbers the repeats
## after eight bots. The table is here because exports do not contain `bots.txt`.
extends RefCounted

## `bots.txt` `name` values, file order. Do not sort: the order is part of the draw.
const NAMES: PackedStringArray = [
	"Clint", "Sentenza", "Unknown", "ManWithNoName", "Tuco", "TheMexican", "Jane", "Oakley",
]

const SOURCE_FILE: String = "res://assets/_restricted_upstream/sg_pak0/scripts/bots.txt"


static func assign(match_seed: int, count: int) -> PackedStringArray:
	var order: Array[int] = []
	for index: int in NAMES.size():
		order.append(index)
	var rng := RandomNumberGenerator.new()
	rng.seed = match_seed
	# Fisher-Yates: the i-th deal is uniform over the names not yet dealt.
	for index: int in range(order.size() - 1, 0, -1):
		var other: int = rng.randi_range(0, index)
		var held: int = order[index]
		order[index] = order[other]
		order[other] = held
	var names := PackedStringArray()
	for deal: int in maxi(0, count):
		var base: String = NAMES[order[deal % order.size()]]
		var round_number: int = deal / order.size()
		names.append(base if round_number == 0 else "%s %d" % [base, round_number + 1])
	return names

# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Which members of the original game's archive are taken, and where each is written: pure
## functions of member names, kinds and sizes.

## The download adapter declares the same codes as literals, where its reason scan reads them.
const REASON_LACKS_GAME := "download_archive_lacks_game"
const REASON_MEMBER_REJECTED := "download_member_rejected"

## Lower case, as they are written.
const GAME_DIRECTORIES: Array[String] = ["smokinguns", "baseq3"]
const ARCHIVE_EXTENSION := ".pk3"
const NAME_MAX_CHARS := 128
## Windows device names a file cannot carry as its stem (`CON.pk3` would open the console).
const DEVICE_NAMES: Array[String] = ["con", "prn", "aux", "nul", "com1", "com2", "com3", "com4",
	"com5", "com6", "com7", "com8", "com9", "lpt1", "lpt2", "lpt3", "lpt4", "lpt5", "lpt6", "lpt7",
	"lpt8", "lpt9"]


## Shared by both formats. The selected entries come back with `"target"` added. `limits` holds
## the `"member"` and `"total"` caps in bytes.
static func select(entries: Array, limits: Dictionary) -> Dictionary:
	var names: Array[String] = []
	for entry: Dictionary in entries:
		if entry["regular"]:
			names.append(String(entry["name"]))
	var chosen := choose_root(names)
	if not chosen["ok"]:
		return _fail(String(chosen["reason"]), String(chosen["detail"]))
	var root := String(chosen["root"])
	var selected: Array[Dictionary] = []
	var targets := {}
	var total := 0
	for entry: Dictionary in entries:
		var parts := member_parts(String(entry["name"]))
		if parts.is_empty() or parts["root"] != root:
			continue
		var name := String(entry["name"])
		var target := String(parts["target"])
		if not entry["regular"]:
			return _fail(REASON_MEMBER_REJECTED, "'%s' is a link or another entry that is not a plain file" % name)
		var key := target.to_lower()
		if targets.has(key):
			return _fail(REASON_MEMBER_REJECTED, "'%s' and '%s' both unpack to %s" % [targets[key], name, target])
		targets[key] = name
		var size := int(entry["size"])
		if size > int(limits["member"]):
			return _fail(REASON_MEMBER_REJECTED, "'%s' expands to %d bytes; the limit is %d" % [name, size, int(limits["member"])])
		total += size
		if total > int(limits["total"]):
			return _fail(REASON_MEMBER_REJECTED, "the game archives expand to more than %d bytes" % int(limits["total"]))
		var picked := entry.duplicate()
		picked["target"] = target
		selected.append(picked)
	return {"reason": "", "detail": "", "selected": selected, "total": total}


## Where a member would be written were it in the game root; "" when it can never be taken.
static func member_target(member: String) -> String:
	return String(member_parts(member).get("target", ""))


## `{}` for a member that can never be taken. `root` is lower case, "" for the archive's top.
static func member_parts(member: String) -> Dictionary:
	if member.is_empty() or member.contains("\\") or member.contains(":"):
		return {}
	for position in member.length():
		var code := member.unicode_at(position)
		if code < 32 or code > 126:
			return {}
	var parts := member.split("/", true)
	if parts.size() < 2:
		return {}
	for part in parts:
		if part.is_empty() or part == "." or part == "..":
			return {}
	var game_directory := parts[parts.size() - 2].to_lower()
	if not GAME_DIRECTORIES.has(game_directory):
		return {}
	var base := parts[parts.size() - 1]
	if not is_archive_name(base):
		return {}
	return {"root": "/".join(parts.slice(0, parts.size() - 2)).to_lower(), "target": game_directory + "/" + base}


## Several game roots are refused: which one the player meant is not clear.
static func choose_root(names: Array) -> Dictionary:
	var roots := {}
	var order: Array[String] = []
	for name: Variant in names:
		var parts := member_parts(String(name))
		if parts.is_empty():
			continue
		var key := String(parts["root"])
		if not roots.has(key):
			roots[key] = {}
			order.append(key)
		(roots[key] as Dictionary)[String(parts["target"]).get_slice("/", 0)] = true
	var found: Array[String] = []
	var partial := PackedStringArray()
	for key in order:
		var shown := "the top" if key.is_empty() else "'%s'" % key
		if (roots[key] as Dictionary).size() == GAME_DIRECTORIES.size():
			found.append(shown)
		else:
			partial.append("%s has only %s/" % [shown, (roots[key] as Dictionary).keys()[0]])
	if found.is_empty():
		var seen := "" if partial.is_empty() else " (%s)" % ", ".join(partial)
		return {"ok": false, "reason": REASON_LACKS_GAME,
			"detail": "no folder of the archive holds both a smokinguns/ and a baseq3/ archive%s" % seen}
	if found.size() > 1:
		return {"ok": false, "reason": REASON_MEMBER_REJECTED,
			"detail": "the archive holds %d game folders (%s); which one to take is not clear" % [found.size(), ", ".join(found)]}
	for key in order:
		if (roots[key] as Dictionary).size() == GAME_DIRECTORIES.size():
			return {"ok": true, "root": key}
	return {"ok": false, "reason": REASON_LACKS_GAME, "detail": "no game folder"}


static func is_archive_name(base: String) -> bool:
	if base.length() <= ARCHIVE_EXTENSION.length() or base.length() > NAME_MAX_CHARS:
		return false
	if not base.to_lower().ends_with(ARCHIVE_EXTENSION):
		return false
	for position in base.length():
		var code := base.unicode_at(position)
		var letter := (code >= 65 and code <= 90) or (code >= 97 and code <= 122)
		var digit := code >= 48 and code <= 57
		if not (letter or digit or (position > 0 and (code == 95 or code == 45 or code == 46))):
			return false
	return not DEVICE_NAMES.has(base.get_slice(".", 0).to_lower())


static func _fail(reason: String, detail: String) -> Dictionary:
	return {"reason": reason, "detail": detail}

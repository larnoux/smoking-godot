extends RefCounted
## Reads the per-map sun table file for the domain's `sun_edge_table.gd`, which takes text
## and does no file access.

const Table = preload("res://scripts/domain/maps/sun_edge_table.gd")


## A missing or unreadable file gives `ok` false, never a crash, so a build without the
## table runs with the option off.
static func load_table(path: String = Table.PATH) -> Dictionary:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		var records: Array[Dictionary] = []
		return {"ok": false, "error": "table file missing or unreadable: %s" % path, "records": records, "by_sha": {}}
	var text: String = file.get_as_text()
	file.close()
	return Table.parse(text)

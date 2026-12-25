extends RefCounted
## Literal quoted BSP fields. Stable indices include classless/editor records.

static func parse(text: String) -> Array[Dictionary]:
	var tokens: Array[String] = []
	var cursor := 0
	while cursor < text.length():
		var character := text[cursor]
		if character in [" ", "\t", "\r", "\n"] or text.unicode_at(cursor) == 0:
			cursor += 1
			continue
		if text.substr(cursor, 2) == "//":
			var end := text.find("\n", cursor + 2)
			cursor = text.length() if end < 0 else end + 1
			continue
		if text.substr(cursor, 2) == "/*":
			var end := text.find("*/", cursor + 2)
			if end < 0: return []
			cursor = end + 2
			continue
		if character == "{" or character == "}":
			tokens.append(character)
			cursor += 1
			continue
		if character != '"': return []
		var end := text.find('"', cursor + 1)
		if end < 0: return []
		# COM_ParseExt preserves backslashes literally, including sound paths.
		tokens.append(text.substr(cursor + 1, end - cursor - 1))
		cursor = end + 1
	var records: Array[Dictionary] = []
	cursor = 0
	while cursor < tokens.size():
		if tokens[cursor] != "{": return []
		cursor += 1
		var fields := {}
		while cursor < tokens.size() and tokens[cursor] != "}":
			if cursor + 1 >= tokens.size(): return []
			fields[tokens[cursor]] = tokens[cursor + 1]
			cursor += 2
		if cursor >= tokens.size(): return []
		cursor += 1
		records.append({"index": records.size(), "fields": fields})
	return records

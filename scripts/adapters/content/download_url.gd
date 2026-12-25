# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The download's address and redirect rules and its folder rule: pure functions of strings.


## Refuses a user name or password, an IPv6 literal, and a path that is not printable ASCII
## without spaces.
static func parse_url(url: String) -> Dictionary:
	var scheme := ""
	var rest := ""
	for candidate in ["https", "http"]:
		if url.to_lower().begins_with(candidate + "://"):
			scheme = candidate
			rest = url.substr(candidate.length() + 3)
			break
	if scheme.is_empty():
		return {"ok": false, "detail": "'%s' is not an http:// or https:// address" % url}
	var hash := rest.find("#")
	if hash >= 0:
		rest = rest.left(hash)
	var end := rest.length()
	for mark in ["/", "?"]:
		var at := rest.find(mark)
		if at >= 0 and at < end:
			end = at
	var authority := rest.left(end)
	var path := rest.substr(end)
	if path.is_empty():
		path = "/"
	elif path.begins_with("?"):
		path = "/" + path
	for position in path.length():
		var code := path.unicode_at(position)
		if code <= 32 or code > 126:
			return {"ok": false, "detail": "the address path of '%s' holds a space or a character that must be encoded" % url}
	if authority.contains("@") or authority.contains("["):
		return {"ok": false, "detail": "'%s' carries a user name or an IPv6 literal" % url}
	var host := authority
	var port := 443 if scheme == "https" else 80
	var colon := authority.rfind(":")
	if colon >= 0:
		host = authority.left(colon)
		var digits := authority.substr(colon + 1)
		if not digits.is_valid_int() or int(digits) < 1 or int(digits) > 65535:
			return {"ok": false, "detail": "'%s' has an invalid port" % url}
		port = int(digits)
	if host.is_empty():
		return {"ok": false, "detail": "'%s' has no host" % url}
	for position in host.length():
		var code := host.unicode_at(position)
		var allowed := (code >= 48 and code <= 57) or (code >= 65 and code <= 90) or (code >= 97 and code <= 122) or code == 45 or code == 46
		if not allowed:
			return {"ok": false, "detail": "'%s' has an invalid host name" % url}
	return {"ok": true, "scheme": scheme, "host": host.to_lower(), "port": port, "path": path}


static func resolve_location(base: String, location: String) -> String:
	var lower := location.to_lower()
	if lower.begins_with("http://") or lower.begins_with("https://"):
		return location
	var parsed := parse_url(base)
	if not parsed["ok"]:
		return location
	var scheme := String(parsed["scheme"])
	if location.begins_with("//"):
		return scheme + ":" + location
	var default_port := 443 if scheme == "https" else 80
	var origin := scheme + "://" + String(parsed["host"])
	if int(parsed["port"]) != default_port:
		origin += ":%d" % int(parsed["port"])
	if location.begins_with("/"):
		return origin + location
	var base_path := String(parsed["path"])
	var query := base_path.find("?")
	if query >= 0:
		base_path = base_path.left(query)
	return origin + base_path.get_base_dir().path_join(location) if base_path.get_base_dir() != "/" else origin + "/" + location


static func place(folder: String) -> Dictionary:
	var path := folder.replace("\\", "/")
	while path.length() > 1 and path.ends_with("/") and not path.ends_with(":/"):
		path = path.substr(0, path.length() - 1)
	if path.is_empty() or path.contains("://") or not path.is_absolute_path():
		return {"ok": false, "detail": "'%s' is not an absolute folder path" % folder}
	for part in path.split("/"):
		if part == "." or part == "..":
			return {"ok": false, "detail": "'%s' has a . or .. component" % folder}
	var leaf := path.get_file()
	var parent := path.get_base_dir()
	if leaf.is_empty() or parent.is_empty() or parent == path:
		return {"ok": false, "detail": "'%s' is a root, not a folder of its own" % folder}
	for position in leaf.length():
		var code := leaf.unicode_at(position)
		var letter := (code >= 65 and code <= 90) or (code >= 97 and code <= 122)
		var digit := code >= 48 and code <= 57
		if not (letter or digit or (position > 0 and (code == 95 or code == 45 or code == 46))):
			return {"ok": false, "detail": "the folder name '%s' may hold only letters, digits, _, - and ." % leaf}
	return {"ok": true, "folder": path, "parent": parent, "leaf": leaf}

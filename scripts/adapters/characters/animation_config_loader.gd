extends RefCounted
## Reads an `animation.cfg` into AnimationConfig. A legacy lane path goes through the content
## resolver: a dedicated server carries these files, as they pose its hit model. Any other path
## is a raw file. A miss is `ok` false with the reason in `error`; installed, it is also a
## `push_error` with the resolver's reason, since the store was verified at start. Nothing quits
## here, and no hash is checked: an installed store is verified as a whole.

const AnimConfig = preload("res://scripts/domain/characters/animation_config.gd")
const ContentAliases = preload("res://scripts/domain/content/content_aliases.gd")
const ContentServices = preload("res://scripts/adapters/content/content_services.gd")


static func load_file(path: String, for_client: bool = false) -> RefCounted:
	if _is_lane_path(path):
		return _load_through_resolver(path, for_client)
	if not FileAccess.file_exists(path):
		var missing: RefCounted = AnimConfig.new()
		missing.error = "file not found: %s" % path
		return missing
	return AnimConfig.parse(FileAccess.get_file_as_string(path), for_client)


## True for a malformed lane path too: the resolver refuses it itself.
static func _is_lane_path(path: String) -> bool:
	var alias: Dictionary = ContentAliases.asset_id_for_legacy_path(path)
	return bool(alias["ok"]) or alias["reason"] != ContentAliases.NO_LANE


static func _load_through_resolver(path: String, for_client: bool) -> RefCounted:
	var resolver := ContentServices.resolver()
	var location := resolver.resolve_legacy_path(path, ContentAliases.KIND_ANIMATION_CFG)
	if location == null:
		return _missing("file not found: %s" % path, path)
	var bytes: PackedByteArray = resolver.read_bytes(location)
	if bytes.is_empty() and ContentServices.mode() == ContentServices.MODE_INSTALLED:
		# Empty text still parses to a config with an error; installed, it is also reported.
		var reason := resolver.refusal_for(path)
		push_error("ANIMATION_CONFIG installed content: file unreadable or empty: %s [resolver: %s]" % [
			path, reason if not reason.is_empty() else "no reason kept"])
	return AnimConfig.parse(bytes.get_string_from_utf8(), for_client)


static func _missing(message: String, path: String) -> RefCounted:
	var missing: RefCounted = AnimConfig.new()
	if ContentServices.mode() == ContentServices.MODE_INSTALLED:
		var reason := ContentServices.resolver().refusal_for(path)
		missing.error = "%s [resolver: %s]" % [message, reason if not reason.is_empty() else "no reason kept"]
		push_error("ANIMATION_CONFIG installed content: " + missing.error)
	else:
		missing.error = message
	return missing

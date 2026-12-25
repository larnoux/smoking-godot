extends SceneTree
## Run by the editor binary, never packed:
##   <editor> --headless --path <stage> --script build_pack.gd -- --out <worker.pck>
## The sorted order and the absence of any clock make the pack reproducible on one machine.

const SKIP := ["build_pack.gd", "build_worker_pack.py", "README.md", "export_presets.cfg"]
const KEEP_EXTENSIONS := ["gd", "tscn", "godot", "cfg"]
## Without it a release template logs "Could not load global script cache" on every start.
const REMAP := {"global_script_class_cache.cfg": "res://.godot/global_script_class_cache.cfg"}


func _initialize() -> void:
	quit(_build())


func _build() -> int:
	var out_path := ""
	var args := OS.get_cmdline_user_args()
	for i in range(args.size() - 1):
		if args[i] == "--out":
			out_path = args[i + 1]
	if out_path.is_empty():
		printerr("build_pack: --out <worker.pck> is required")
		return 2
	var names: Array = []
	for file_name in DirAccess.get_files_at("res://"):
		if SKIP.has(file_name) or not KEEP_EXTENSIONS.has(file_name.get_extension()):
			continue
		names.append(file_name)
	names.sort()
	if not names.has("project.godot") or not names.has("worker_main.gd"):
		printerr("build_pack: project.godot or worker_main.gd missing in the stage folder")
		return 3
	var packer := PCKPacker.new()
	if packer.pck_start(out_path) != OK:
		printerr("build_pack: pck_start failed for %s" % out_path)
		return 4
	for file_name in names:
		var source := ProjectSettings.globalize_path("res://" + file_name)
		var virtual_path: String = REMAP.get(file_name, "res://" + file_name)
		if packer.add_file(virtual_path, source) != OK:
			printerr("build_pack: add_file failed for %s" % file_name)
			return 5
	if packer.flush() != OK:
		printerr("build_pack: flush failed")
		return 6
	print("build_pack: packed %d files: %s" % [names.size(), ", ".join(names)])
	return 0

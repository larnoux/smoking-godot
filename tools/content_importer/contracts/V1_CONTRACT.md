# Content importer V1 contract

This file is the interface of the content importer, its store and the game code that
reads the store. The release importer is written in Rust. Python module paths and
fixture commands below refer to the frozen reference in the development repository.
A name, shape or reason code written here is fixed. References to
"plan" sections point to an internal design document, and the suites named under
`tests/` belong to the development repository. The rules here stand without either.

Errors: `SourceError`, `StoreError` and every executor or planner failure are
subclasses of `coordinator.events.CommandError` (`exit_code`, `reason`, `message`,
`details`), so the command line reports them all one way.

Standing rules: Python standard library only. Windows only. No Pillow, no numpy, no
network. No absolute path, timestamp, process id or random value inside any record
that is hashed or installed. Every failure has a stable `reason` code and one of the
exit codes of `coordinator/events.py` (`ExitCode`).

## 1. Canonical form and digests (`contracts/canonical.py`)

`sg.canonical/1`. A canonical value is an object, array, string, integer, `true`,
`false` or `null`.

- **No floats.** A float, NaN, Infinity or a `bool` used as a number is rejected. A
  measured quantity is stored as an integer in a named unit (`size` in bytes,
  `duration_ms`), or as a decimal string.
- Integers lie in `-(2**53 - 1) .. 2**53 - 1`.
- Object keys match `^[a-z][a-z0-9_]*$` and are emitted in ascending byte order. A
  logical id is therefore never a key; collections of ids are arrays of objects.
- Array order is meaningful and preserved. A producer sorts where order has no meaning.
- Strings are any Unicode text without lone surrogates. Output is UTF-8, no
  whitespace, separators `,` and `:`. Escapes: `\"`, `\\`, `\b`, `\f`, `\n`, `\r`,
  `\t`, other code points below 0x20 as `\u00xx` (lowercase hex). Everything else is
  literal.

That is exactly `json.dumps(value, sort_keys=True, separators=(",", ":"),
ensure_ascii=False).encode("utf-8")` after the checks above.

```python
class CanonicalError(ValueError): ...          # .reason: str, .path: str (JSON pointer)
def canonical_bytes(value) -> bytes
def digest(domain: str, value) -> str          # sha256(domain.encode() + b"\x00" + canonical_bytes(value)).hexdigest()
def sha256_bytes(data: bytes) -> str           # plain SHA-256 of raw bytes, lowercase hex
def sha256_file(path) -> tuple[int, str]       # (size, sha256); re-export of coordinator.package.sha256_file
DOMAINS: frozenset[str]                        # digest() refuses any other domain
```

Domains: `sg.content.source_snapshot/1`, `sg.content.module/1`, `sg.content.recipe/1`,
`sg.content.build_key/1`, `sg.content.generation/1`. Files (objects, packs,
`registration.json`) are identified by the plain SHA-256 of their bytes.

`contracts/vectors/canonical.v1.json` holds frozen vectors: `{"vectors": [{"name",
"value", "canonical_utf8", "digest_domain", "digest"}], "rejected": [{"name",
"python_repr", "reason"}]}`. Once committed, a vector never changes.

## 2. Records and schemas (`contracts/records.py`, `contracts/schemas/<name>.v1.json`)

```python
class RecordError(ValueError): ...             # .reason, .path
def validate(name: str, document) -> None      # raises RecordError
def schema_id(name: str) -> str                # "sg.content.<name>/1"
SCHEMA_NAMES: tuple[str, ...]
```

Schema files use a small documented subset of JSON Schema (`type`, `required`,
`properties`, `additionalProperties: false`, `items`, `enum`, `pattern`, `minimum`,
`maximum`, `minItems`, `const`), interpreted by `records.py` itself. Every record is
an object whose `schema` field is `sg.content.<name>/<major>`; an unknown name or
major is `unsupported_schema`. Unknown fields are rejected (`unknown_field`). Every
record passes `canonical_bytes`.

Record reason codes, the same in Python and GDScript: `unsupported_schema`,
`missing_field`, `unknown_field`, `wrong_type`, `pattern_mismatch`, `out_of_range`,
`not_sorted`, `duplicate_entry`, `dangling_reference` (an asset output that no file
lists; and, in a `registration` only, an asset `depends_on` naming no asset: an
`artifact` may depend on assets of other nodes), `generation_id_mismatch` and
`source_digest_mismatch` (the recomputed digest differs; Python only, GDScript does
not carry the canonical serializer in V1), `not_canonical`. `contained_asset_invalid`
and `shared_output_not_container` belong to the artifact-record check, which only the
importer runs; the game reads no artifact record (section 13, "Contained assets"). The
map bake record is not one of the five schemas above: it is a file a module installs, with
its own validators and vectors (section 13, "The map bake record"); it reports the
structural codes above and adds `map_file_set_invalid`, `digest_mismatch` and
`count_mismatch`.

Shared record vectors live in `tests/content_importer/vectors/records/<name>/`:
`valid_<label>.json` holds a document; `invalid_<reason>_<label>.json` holds
`{"expect_reason": "<code>", "python_only": false, "document": {...}}`. Both languages
run every vector.

Shared formats: `hex64` = `^[0-9a-f]{64}$`; `rel_path` = a normalized relative path
(section 3); `asset_id` = non-empty string without control characters;
`capability` = `client` or `server`.

### `source_snapshot`

```json
{"schema": "sg.content.source_snapshot/1", "profile_id": "sg11", "profile_version": 1,
 "archives": [{"path": "smokinguns/sg_pak0.pk3", "size": 387526330, "sha256": "<hex64>",
               "member_count": 2419, "members_digest": "<hex64>"}],
 "source_digest": "<hex64>"}
```

`archives` is in profile precedence order, highest first. `members_digest` =
`sha256_bytes` of the lines `<normalized member>\t<size>\t<crc32 as 8 lowercase hex>\n`
sorted by member. `source_digest` = `digest("sg.content.source_snapshot/1",
{"profile_id", "profile_version", "archives": [{"path", "size", "sha256"}]})`.

### `artifact` (`<store>/artifacts/<build_key>.json`)

```json
{"schema": "sg.content.artifact/1", "build_key": "<hex64>", "module_id": "audio",
 "node_id": "weapons", "module_digest": "<hex64>", "output_schema": "audio.wav/1",
 "recipe_digest": "<hex64>", "options": {}, "engine": null, "source_digest": "<hex64>",
 "dependencies": [{"node": "sources/all", "build_key": "<hex64>"}],
 "outputs": [{"path": "sound/x.wav", "kind": "wav", "size": 1, "sha256": "<hex64>"}],
 "assets": [{"id": "pkg:smokinguns/sg_pak0.pk3::sound/x.wav", "kind": "sound",
             "capabilities": ["client"], "outputs": ["sound/x.wav"], "depends_on": []}],
 "reads": ["pkg:smokinguns/sg_pak0.pk3::sound/x.wav"],
 "validation": {"passed": true, "findings": []}, "metrics": {"duration_ms": 12}}
```

`engine` is `null` or `{"version", "hash", "physics", "platform", "arch"}` (strings).
`outputs` and `assets` are sorted by `path` / `id`. `findings` items are
`{"code", "message"}`.

### `registration` (`<store>/generations/<first 16 characters of generation_id>/registration.json`)

```json
{"schema": "sg.content.registration/1", "generation_id": "<hex64>",
 "content_abi": 1, "native_format": null,
 "source": {"profile_id": "sg11", "profile_version": 1, "source_digest": "<hex64>"},
 "profile": "client", "capabilities": ["client", "server"],
 "builds": [{"module_id": "audio", "node_id": "weapons", "build_key": "<hex64>"}],
 "files": [{"path": "files/audio/weapons/sound/x.wav", "kind": "wav", "size": 1, "sha256": "<hex64>"}],
 "assets": [{"id": "...", "kind": "sound", "capabilities": ["client"],
             "outputs": ["files/audio/weapons/sound/x.wav"], "depends_on": []}],
 "unavailable": [{"id": "...", "reason": "optional_input_absent"}]}
```

- `semantic_content_id` is **absent** in V1 (plan 13.4). A V1 reader rejects it.
- `native_format` is `null` when no file is engine-native, else the `engine` object of
  the builds that produced such files (all must agree, else `native_format_conflict`).
- A node output `p` of build `module/node` is installed at
  `files/<module_id>/<node_id>/<p>`. `files`, `assets`, `builds`, `unavailable` are
  sorted (`path`, `id`, `(module_id, node_id)`, `id`). `capabilities` is sorted.
- `generation_id` = `digest("sg.content.generation/1", <the record without generation_id>)`.

### `selection` (`<store>/active.json`, `<store>/previous.json`)

Exactly `{"schema": "sg.content.selection/1", "generation_id": "<hex64>",
"registration_sha256": "<hex64>"}`. `registration_sha256` is the plain SHA-256 of the
bytes of that generation's `registration.json`. The file's bytes are
`canonical_bytes(record) + b"\n"`; `registration.json` is written the same way.

### `source_profile`, `report`, `event`

`source_profile` is section 4. `event` is `coordinator/events.py` as built. An event
line is ordinary JSON, not canonical form (section 1 does not apply to it): keys are in
the order written, a field whose value is None is left out, and the `units_planned` and
`unit` phases (section 7) carry floats (`weight`, `seconds`, `weight_done`,
`weight_total`, `eta_seconds`), written as JSON numbers. `report`
(`sg.content.report/1`) is owned by the CLI worker in the second wave; first-wave
code returns plain dictionaries of integers and strings that the report embeds.

## 3. Paths (`source_profiles/paths.py`)

```python
class PathRejected(ValueError): ...            # .reason
def normalize_member_path(raw: str) -> str
def is_normalized_rel_path(text: str) -> bool
```

`normalize_member_path`: backslashes become `/`; the text is lowercased; then it is
rejected unless every rule holds. Reasons: `empty_path`, `absolute_path` (leading `/`,
drive letter, UNC), `traversal` (a `.` or `..` segment, or an empty segment),
`control_character` (below 0x20, or 0x7f), `non_ascii` (any character above 0x7e; no
Unicode normalization takes part, section 12), `forbidden_character` (any of
`: * ? " < > |`), `trailing_dot_or_space` (any segment), `device_name` (a segment whose
stem, case ignored, is `CON PRN AUX NUL COM1..9 LPT1..9 CONIN$ CONOUT$`),
`path_too_long` (over 240 characters). The original spelling is kept beside the
normalized one, never instead of it.

## 4. Source profile and snapshot (`source_profiles/`)

`source_profiles/sg11.json` (`sg.content.source_profile/1`):

```json
{"schema": "sg.content.source_profile/1", "profile_id": "sg11", "profile_version": 1,
 "title": "Smokin' Guns 1.1",
 "archives": [
  {"path": "smokinguns/sg_pak0.pk3", "size": 387526330, "sha256": "49dbb50da958d910f62d34eba7abb52bbd5c75b7d2ed402a36be8237ed186100"},
  {"path": "smokinguns/included_fanpak0.pk3", "size": 27153817, "sha256": "95c63dc245d0bb3f5af781dc8900270aabe8770ac9ce2f8ca7dd0da91cf7f6de"},
  {"path": "baseq3/pak0.pk3", "size": 865113, "sha256": "6ed732edc06c0d1223422d4f57bd2c33f15d7435faf20d34ee858e69d23ced2c"}],
 "precedence": "first_listed_wins",
 "precedence_evidence": "Quake III search order: the game directory before baseq3, and within a directory the archive later in name order first. Stated from the engine's documented behaviour, not measured against the 1.1 client.",
 "limits": {"max_members_per_archive": 4096, "max_member_bytes": 134217728,
            "max_expanded_bytes_per_archive": 1610612736, "max_compression_ratio": 200},
 "loose_files": "ignored", "unlisted_archives": "ignored_and_reported"}
```

`max_compression_ratio` bounds a whole archive: total expanded bytes over total
compressed bytes. It is not a per-member bound, because two honest members of
`sg_pak0.pk3` exceed 200 on their own (a blank 262,188-byte font image stored in 589
bytes, 445:1), while the three archives as wholes measure 2.1, 2.5 and 3.7.
`member_count` and `max_members_per_archive` count files, not directory entries.

Measured on the real folder (2026-10-06): 66, 185 and 2,419 members; largest member
64,975,397 bytes; largest expansion 830,180,439 bytes; no duplicate or case-colliding
name, no link, no encrypted member, only stored and deflated members. 45 members
exist in both `baseq3/pak0.pk3` and `sg_pak0.pk3`, 4 with different bytes, so
precedence is observable.

```python
class SourceError(Exception): ...              # .exit_code, .reason, .details: dict
def load_profile(profile_id: str) -> SourceProfile
def open_snapshot(root, profile, *, progress=None) -> SourceSnapshot   # context manager
class SourceSnapshot:
    profile; record: dict; source_digest: str; ignored_archives: tuple[str, ...]
    def occurrence(self, archive: str, member: str) -> Occurrence      # exact package-qualified lookup
    def resolve(self, member: str) -> Resolution                       # .chosen: Occurrence | None, .candidates: tuple[Occurrence, ...]
    def members(self, archive: str | None = None) -> Iterable[Occurrence]
    def read(self, occurrence, *, max_bytes: int | None = None) -> bytes   # CRC-checked
    def extract(self, occurrence, destination) -> tuple[int, str]          # chunked, (size, sha256), refuses an existing destination
    def close(self) -> None
@dataclass(frozen=True)
class Occurrence: archive: str; member: str; original_name: str; size: int; crc32: int
    # .asset_id -> "pkg:<archive>::<member>"
```

`open_snapshot`, in order: every profile archive must exist (`archive_missing`, exit
3); it is opened with `winfs.open_deny_write` and the handle is held until `close`
(`source_busy`, exit 6, if a writer holds it); size and SHA-256 are computed under
that handle and must equal the profile's (`unsupported_source`, exit 2, naming the
archive and both hashes); then the central directory is checked. Archive refusals,
all exit 3 with the archive and member named: `archive_unreadable`, `member_path_rejected`
(with the path reason), `duplicate_member` (two entries with one normalized name),
`member_is_link`, `member_encrypted`, `unsupported_compression` (anything but stored
or deflate), `too_many_members`, `member_too_large`, `archive_expands_too_large`,
`compression_ratio_too_high`. Directory entries are skipped. A `.pk3` under the root
that the profile does not list is not read; its relative path goes to
`ignored_archives`. Nothing is ever written under the source root, and no source file
is executed.

## 5. Modules (`coordinator/module_api.py`, `coordinator/registry.py`)

```python
@dataclass(frozen=True)
class ModuleDescription:
    module_id: str; module_version: int; output_schema: str
    implementation_files: tuple[str, ...]      # paths relative to the package's app/ directory
    recipe_ids: tuple[str, ...]; uses_godot_worker: bool; depends_on: tuple[str, ...]   # module ids
@dataclass(frozen=True)
class NodeSpec:
    node_id: str; options: dict; depends_on: tuple[str, ...]   # "<module_id>/<node_id>"
    capabilities: tuple[str, ...]
@dataclass(frozen=True)
class OutputFile: path: str; kind: str
@dataclass(frozen=True)
class AssetEntry: asset_id: str; kind: str; capabilities: tuple[str, ...]; outputs: tuple[str, ...]; depends_on: tuple[str, ...]
@dataclass
class BuildResult: outputs: list[OutputFile]; assets: list[AssetEntry]; metrics: dict[str, int]
@dataclass
class ValidationResult: passed: bool; findings: list[dict]

class Module:                                  # the five operations of plan section 4
    def describe(self) -> ModuleDescription
    def discover(self, ctx) -> Discovery       # V1: Discovery(source_request="profile_archives")
    def plan(self, ctx) -> list[NodeSpec]
    def build(self, ctx) -> BuildResult        # writes only under ctx.staging_dir
    def validate(self, ctx) -> ValidationResult
```

`ctx` for `build` gives: `node: NodeSpec`, `staging_dir: Path` (empty, unique; only
declared outputs may be in it when `build` returns), `scratch_dir: Path` (empty, for
intermediate files and helper logs; never inspected, never published, removed after
the node),
`source` (a recording view of the snapshot: `read`, `extract`, `occurrence`,
`resolve`, `members`; every occurrence touched is written to the artifact's `reads`),
`dependency(ref) -> dict[str, Path]` (output path to read-only file, only for a ref in
`node.depends_on`, else `undeclared_dependency`), `progress(done, total, reason)`,
`cancel.raise_if_cancelled()`, `run_child(argv, ...)`. `validate` gets the same
context plus `outputs: dict[str, Path]`.

`registry.modules() -> tuple[Module, ...]` is a static list of the production
modules (section 13). A package built with `build_package.py --with-fixture-modules` also
carries `app/content_importer_fixtures/`, and only then does the registry add
`content_importer_fixtures.modules()`. In-process tests pass a module list explicitly.

After `build` the executor compares the files under `staging_dir` with
`BuildResult.outputs`: an unlisted file is `undeclared_output`, a listed file that is
absent is `missing_output`, an output path that is not a normalized relative path is
`output_path_rejected`; all exit 4 and nothing is published. A failed `validate` is
`validation_failed`, exit 4.

## 6. Graph, keys and plan (`coordinator/graph.py`, `keys.py`, `planner.py`)

Nodes are `<module_id>/<node_id>`. Refusals, exit 8 (they are packaging bugs, not user
errors): `duplicate_node`, `unknown_dependency`, `dependency_cycle` (naming the
cycle), `dependency_on_undeclared_module` (a node depends on a module its own module
did not list in `depends_on`).

```python
def module_digest(description, files) -> str   # files: Callable[[str], tuple[int, str]]
#   digest("sg.content.module/1", {"module_id", "module_version", "files": [{"path", "size", "sha256"}]})   files sorted by path
def recipe_digest(recipe_ids, recipes, files) -> str  # digest("sg.content.recipe/1", {"recipes": [{"recipe_id", "files": [{"path","size","sha256"}]}]})
def build_key(*, module_id, module_digest, output_schema, recipe_digest, node_id, options,
              engine, source, dependencies) -> str
```

`build_key` = `digest("sg.content.build_key/1", {"cache_schema": 1, "module_id",
"module_digest", "output_schema", "recipe_digest", "node_id", "options", "engine",
"source_digest", "dependencies": [{"node", "build_key"}]})`, dependencies sorted by
`node`. Every field of the key body is also a field of the artifact record, so a
record's key can be recomputed from the record alone (section 12). A
dependency contributes its **build key**, so every key is known at plan time and
`plan` can say what would be built without building. When
`description.uses_godot_worker` is true, `engine` is the worker's identity block and
`module_digest` includes `../runtime/godot/sg-content-worker.exe` and `.pck`; otherwise
`engine` is `null`. A module that uses the worker cannot be planned without an engine
identity (`engine_identity_missing`, exit 8). The source root never enters a key.

Further reason codes, all exit 8 unless noted: `duplicate_module`, `unknown_module`,
`unsupported_source_request`, `invalid_node_options`, `implementation_file_missing`,
`unknown_recipe`, `recipe_index_invalid`, `staging_collision`, `undeclared_dependency`;
`unknown_profile` (exit 2); `validate_modified_output`, `artifact_record_invalid`,
`module_failed` (exit 4).

Capabilities: profile `client` requests `{client, server}`, `server` requests
`{server}`. A node is selected when its capabilities intersect the request, plus
everything it depends on. By default the request is unioned with the active
generation's capabilities; `replace_profile=True` drops the union and the plan lists
the capabilities removed.

`planner.make_plan(modules, snapshot, request, cache, files, recipes, engine) -> Plan`:
`Plan.nodes` in dependency order, each with `ref`, `build_key`, `action` (`reuse` or
`build`), `reason` (`cache_hit`, `no_artifact`, `cache_output_missing`). It calls
`cache.lookup` and nothing that writes.

## 7. Executor and cache (`coordinator/executor.py`, `coordinator/artifacts.py`)

```python
class BuildCache(Protocol):                    # defined in coordinator/cache_api.py, implemented by artifacts.ArtifactCache
    def lookup(self, build_key: str) -> CachedArtifact | CacheMiss
    def open_outputs(self, artifact: CachedArtifact) -> dict[str, Path]     # output path -> object file
    def publish(self, record: dict, staged: dict[str, Path]) -> CachedArtifact
class ArtifactCache:                           # ArtifactCache(store, *, workers=None, cancel=None): section 8, "Parallel file work"
@dataclass(frozen=True)
class CachedArtifact: record: dict
@dataclass(frozen=True)
class CacheMiss: reason: str                   # "no_artifact" | "cache_output_missing"
```

`lookup` is a hit only when the record parses, validates, declares the requested key,
and every output object exists with the recorded size and SHA-256 (it re-hashes).
A record that is malformed or declares another key is `cache_record_corrupt`, and an
object that cannot be read is `cache_object_corrupt`. Both raise `StoreError`, exit
5, naming the paths: V1 refuses and does not quarantine (plan 13.3, 13.5). An object
that is absent, or present with the wrong size or bytes, is a miss: the node is
built again (section 12, "What is promised about links").

`executor.run(plan, ...) -> RunResult` builds only `build` nodes, in order, each in a
fresh `staging/<run_id>/b/<n>/` with its scratch directory at `staging/<run_id>/s/<n>/`
(`n` is the node's index in the plan; no module or node id is part of either name, so
a module may be called anything and the paths stay short), validates, publishes, and
counts `builder_invocations`. A no-change run performs zero. Cancellation between or inside
nodes raises `Cancelled` (exit 7) and publishes nothing for the interrupted node: no
artifact record. Objects of that node that were already stored stay in the object
store, named by no record. `run` takes `workers` (section 8, "Parallel file work").

`run` also takes `store_root` (None: the root of `cache.store` when the cache has one)
and hands it to each module as `BuildContext.store_root`, the one place in the store a
module may keep state of its own (the maps module's unit cache, section 12). A context
without one (a test's own) makes the maps module fall back to finding the store from
the scratch path, and run without its unit cache when it finds none.

**Unit events.** Every piece of work of an import is a unit, listed before any of it starts and counted
by one counter in the executor (`executor.UnitStream`), so the totals are those of the
whole plan. The `progress` and `build` events are unchanged; these two phases are
added.

- **Which units.** A module may list a node's units with
  `Module.planned_units(node) -> [{"unit", "kind", "map", "weight"}]`, in run order, and
  report their states through `BuildContext.units(event)`; its model of how they run is
  `Module.execution_model(node, units)` (`coordinator/estimate.py`). The default (None)
  is one unit per node, of kind the module id, which the executor reports itself: unit
  id `<module_id>`, or `<module_id>:<node_id>` when the module has several nodes in the
  plan, weight the module's `*` row of `modules/maps/costs.json` (else 0). The maps
  module lists `units.plan_units` of its maps (`stage`, `survey`, `collision:<m>`, ...,
  `load`) weighed by `units.unit_weight`. A unit id is unique across the plan: a
  module's id that an earlier node took becomes `<module_id>/<node_id>:<id>`, and its
  events are renamed the same way. A `planned_units` or `execution_model` that raises is
  a line on standard error and the node is counted as one unit: progress never fails a
  build.
- **`units_planned`**, once, before the first `build` event: `units` (every unit of
  the plan, node by node in plan order: `unit` string, `kind` string, `map` string or
  null for a set-wide unit, `weight` the expected seconds, a number >= 0) and
  `weight_total` (their sum, rounded to 3 decimals). No `module_id` or `node`: it covers
  the plan. A module's own `units_planned` (`map_set.build_map_set` sends one) never
  reaches the stream.
- **`unit`**, once per state change of a unit:
  - `unit`, `kind`, `map` (absent for a set-wide unit: a None field is not written);
  - `state`: `running`, `done`, `reused` or `failed`. A unit reaches one final state
    (`done`, `reused`, `failed`) at most; a second one is not sent, nor a second
    `running`. A unit of a reused node is `reused`, every unit of it, without
    `running`. A node the executor counts is `running` from before `build` to after
    `publish`, then `done`, or `failed` when anything raised (a cancel too). A listed
    unit the module left open when its node was published is sent `done` without
    `seconds`;
  - `seconds`: the unit's own wall time, present for `done` and `failed` when known;
  - `units_done`, `units_total`, `weight_done`, `weight_total`: the whole plan's, from
    the executor's counter (a module's own counts are dropped). `units_done` and
    `weight_done` count `done` and `reused`; they never go down;
  - `eta_seconds`: the time left in seconds, a number rounded to 0.1, or absent (no
    estimate);
  - `module_id`, `node`: the node the unit belongs to.
- **The time left** (`coordinator/estimate.py`). Calibration: per kind, an
  exponentially weighted average (alpha 0.3) of `seconds / weight` over the units
  finished `done` in this run; `reused` and `failed` add nothing; a kind with none uses
  the mean of the kinds that have one, else 1.0. Estimate: the execution model of the
  plan (the nodes one after another in plan order; within the maps node, today's step
  order: each step at its pool width, `maps_module.pool_widths`, each waiting for the
  previous one, a map's check and prune back to back in one slot) re-run over the units
  not finished, each at its calibrated cost, a running one less the seconds it has run.
  Gating: absent until 60 s have passed since the first unit event and three units have
  finished `done`, of the one kind running when all running units are of one kind,
  otherwise in total; once given, it keeps being given. Absent when the plan's weight is
  0. One estimate over 300 units takes under 1 ms (measured 0.3 ms median).

## 8. Store (`coordinator/store.py`, `objects.py`, `generation.py`, `selection.py`, `verify.py`, `faults.py`)

```text
<store>/store.lock  objects/sha256/<hex64>  artifacts/<build_key>.json  staging/<run_id>/
        quarantine/  leases/<generation_id>.lock  generations/<generation_dir>/{registration.json, files/...}
        active.json  previous.json  reports/<run_id>.json  .gdignore  README.txt
        checked/<generation_dir>.json     (written by the game only, section 12; the importer never reads it, and removes it only with its generation)
```

**Installed files are hard links.** An installed file
`generations/<generation_dir>/files/<p>` is a hard link to its object
`objects/sha256/<hex64>`: one file with two names, so its bytes are stored once
(541 MB on disk for the 1.1 folder instead of 1170 MB). It is read-only, as its object
is, and its size and modification time are the object's; the game's fast-start stamp
reads them unchanged. A file that cannot be linked (a volume without hard links, the
NTFS limit of 1023 links to one file, any `OSError`) is copied instead and the import
goes on; the report says how many of each. Rules that follow from one file having
several names:

- Nothing in the importer opens an existing object or installed file for writing, sets
  its times, truncates it, or clears its read-only attribute, and no function clears
  the attribute in order to delete. A name is deleted by `winfs.delete_file`
  (`FileDispositionInfoEx` with `IGNORE_READONLY_ATTRIBUTE`), so every other name of
  the file stays read-only with the same bytes and time. Where the volume cannot be
  proved to do that (`winfs.supports_safe_link_delete`, once per assembly), no file is
  linked.
- An object name is only ever created, or replaced by a new file
  (`winfs.replace_file`), never rewritten.
- When an import assembles a generation, an object that is not read-only is set
  read-only again first (set, never cleared; bytes and time unchanged), so a store
  converges after a person has deleted a generation by hand, which clears the
  attribute. A reused generation assembles nothing and re-sets nothing.
- A generation written before this rule (all copies) verifies, is reused and is pruned
  as before. No published generation is converted.

`<generation_dir>` is the first 16 characters of the 64-hex generation id
(`store.generation_dir_name`, `GENERATION_DIR_CHARS`; the game's
`ContentAbi.GENERATION_DIR_CHARS` is the same number). Everywhere else the id is whole:
the lease name, the registration, the selections, the reports and the events. The
directory name alone therefore identifies nothing: every reader finds the directory by
the prefix and then requires the registration inside to carry the full id it asked for
(`generation_id_mismatch` otherwise). Two ids sharing 16 characters cannot be mixed;
the second is refused (below). A store written before this rule, with 64-character
directory names, is not migrated: its generations read as `generation_missing`.

`.gdignore` is an empty file `ensure_layout` creates at the store root. A store placed
inside a Godot project would otherwise be scanned by the editor, which writes
`.import` files beside every image and model it finds, and an unlisted file damages a
generation. It is outside every generation and no check reads it.

```python
class StoreError(Exception): ...               # .exit_code, .reason, .details
class Store:
    def __init__(self, root); root: Path       # path properties: objects_dir, artifacts_dir, staging_dir, quarantine_dir,
                                               # leases_dir, generations_dir, reports_dir, active_path, previous_path, lock_path
    def exists(self) -> bool
    def lock(self) -> ContextManager           # exclusive kernel handle on store.lock; StoreError(6, "store_busy") at once, no waiting
    def ensure_layout(self) -> None            # requires the lock
class ObjectStore:
    def __init__(self, store); def path_of(self, sha256) -> Path
    def has(self, sha256) -> bool; def verify(self, sha256) -> bool
    def store_file(self, source: Path) -> StoredObject      # copy to a unique temp in objects_dir, hash, fsync, no-clobber publish; (size, sha256, published); no fault point, may run on a worker thread
    def put_file(self, source: Path) -> tuple[int, str]     # store_file, then the fault point after_object_publish when this call published the object
def generation_dir_name(generation_id) -> str  # the first GENERATION_DIR_CHARS (16) characters; Store.generation_path uses it
def build_registration(artifacts, *, source, profile, capabilities, content_abi) -> dict   # the registration document; nothing is written
def reuse_published(store, document) -> str | None   # the registration's sha256 when the generation is already published and verifies; None when absent
def assemble_registered(store, run_id, *, cache, artifacts, document) -> StagedGeneration   # links each installed file to its object (copies the one that cannot be linked), writes registration.json last
def assemble_generation(store, run_id, *, cache, artifacts, source, profile, capabilities, content_abi) -> StagedGeneration   # build_registration, then assemble_registered
def publish_generation(store, staged) -> str   # atomic no-clobber directory rename; creates the lease file
# reuse_published, assemble_registered, assemble_generation, publish_generation, activate, verify_generation and
# verify_selection also take the keywords workers=None and cancel=None ("Parallel file work" below)
def read_selection(path) -> dict | None        # None when absent; StoreError(5, "selection_corrupt") when unreadable
def activate(store, generation_id) -> None     # requires the lock
def verify_generation(store, generation_id) -> dict       # read-only; findings, never raises for a damaged generation
def fault(point: str) -> None
```

Rules:

- Every mutation happens under `store.lock()`. `verify` and `plan` take no lock and
  create nothing in the store.
- An object is published by renaming a verified temp file onto its digest name without
  clobbering. If the name exists and verifies it is reused; if it holds other bytes
  the verified file replaces it as a new file (`winfs.replace_file`); if it cannot be
  read it is `cache_object_corrupt`.
- The registration is formed first (`build_registration`), from the artifact records
  alone, so the generation id is known before any file is copied. If
  `generations/<generation_dir>` already exists (`reuse_published`, and again at the
  rename): identical registration bytes and every file verifying is a no-op reuse,
  which creates the lease file if it is missing and copies nothing; a different valid
  registration, which includes another id sharing the 16 characters, is
  `generation_identity_conflict`; a damaged one is
  `generation_corrupt_repair_unavailable`. Both exit 5, nothing overwritten.
- Otherwise the generation is assembled wholly under `staging/<run_id>/g/`
  (`assemble_registered`), each file put in place as a hard link to its object (or
  a copy, below) and hashed through its new name, `registration.json` last. It is published with one directory rename to `generations/<generation_dir>`.
  The lease file `leases/<id>.lock` is created **before** that rename, so no visible
  generation is ever without one; a lease whose generation was never published is
  harmless. With the default run id a staged path is never longer than its final one.
- `activate`: verify the candidate fully; if a valid `active.json` exists whose
  generation verifies, write it to `previous.json` by atomic replace; then atomically
  replace `active.json`. A corrupt current selection is never copied to
  `previous.json`. Replacement uses `winfs.atomic_replace` (bounded retry); exhaustion
  is `activation_io_failed`, exit 6, with the old selection intact.
- `verify_generation` findings use these codes: `generation_missing`,
  `registration_missing`, `registration_unreadable`, `registration_invalid`,
  `registration_hash_mismatch`, `generation_id_mismatch`, `file_missing`,
  `file_size_mismatch`, `file_hash_mismatch`, `unlisted_file`, `lease_missing`.
  `unlisted_file` is any file in the generation directory that is neither
  `registration.json` at its root nor a listed path, hidden files included; the
  GDScript reader applies the same rule.
- `activate` refuses a generation whose lease file is absent (`lease_missing`, exit 5)
  and does not create it.
- `ArtifactCache.lookup` on a store directory that does not exist is
  `CacheMiss("no_artifact")` and creates nothing, so `plan` works before the first
  import. Every other read-only operation on a missing store is `store_missing`, exit 3.
- `ArtifactCache.publish` onto an intact record for the same key compares the whole
  record except `metrics`, not only its outputs: any difference is
  `nondeterminism_conflict`. `metrics` holds measurements (a duration among them), so
  it is the one part of an artifact record that two honest builds may disagree on; it
  enters no key, no digest and no registration.
- Orphaned `staging/<run_id>/` directories are never loaded. An import removes only
  the staging directory it created.
- **Parallel file work** (`coordinator/parallel.py`). The per-file loops run on a few
  threads, because what a file costs is latency (the first read of a new file, a flush,
  a rename), not bytes: the executor's hashing of a node's staged outputs,
  `ArtifactCache.lookup` (re-hashing the objects) and `publish` (copying the staged
  files into the object store), `assemble_registered` (copy, flush, re-read of each
  file), and `verify_generation`, hence also `activate`, `reuse_published` and the reuse
  path of `publish_generation`. Every one of them goes through
  `run_ordered(items, function, *, workers=None, cancel=None, on_result=None) -> list`,
  the only place that creates a pool. For every worker count it gives the result of
  the plain loop, in input order; on a failure it raises the error of the lowest
  index, as the loop would, and only after every thread has stopped, so the caller's
  cleanup runs on a quiet directory. The worker count changes how long a run takes and
  nothing it writes, reports or refuses: the same objects, records, registration bytes,
  generation id, findings in the same order, and the same error. `workers=None` is
  `parallel.DEFAULT_WORKERS = min(8, os.cpu_count() or 1)`; it comes down from
  `importer.Env.workers`, there is no command-line option and nothing reads the
  environment. With one worker no thread is created.
- What runs on a worker thread publishes nothing a later step can see by itself: an
  object is content-addressed and no record names it until the whole loop has
  returned; a staged file lives under `staging/<run_id>/`; verification only reads.
  The directories of a staged generation are created before the loop, by the calling
  thread. Two outputs of one artifact with the same bytes may be stored at the same
  time: one wins the no-clobber rename, the other verifies the winner's object and
  reuses it. Windows may refuse that read for a few milliseconds, so the read of an
  object that already exists retries a `PermissionError` (at most about five seconds);
  any other failure, and a refusal that lasts, is `cache_object_corrupt` as before.
- Fault points fire on the calling thread only. `after_object_publish` fires once for
  each object that the call published, in output order, when that object and all
  before it are published; other outputs of the same artifact may already be in the
  object store at that moment, and with `:kill` up to `workers` temporary files may be
  left in `objects/sha256/` (section 12, "Left over after a kill"). No record names
  any of them.
- `cancel` is polled before each file: after a request no new file starts, the files
  in progress finish, and `Cancelled` is raised. A cancel during an artifact's publish
  leaves its record unwritten (the objects already stored stay, unnamed, and are
  reused by the next import); during assembly the staging directory is removed; during
  the verifications of `activate` nothing has been written yet.
- `fault(point)` does nothing unless the environment variable `SG_CONTENT_FAULT` is
  `<point>:kill` (the process ends at once with `os._exit(99)`), `<point>:raise` or
  `<point>:sleep=<seconds>`, **and** `faults.enable()` was called in this process (the
  CLI calls it only when the fixture module set is present; tests call it directly).
  `<point>:raise` raises `OSError(errno.ENOSPC)`. Points, in
  order: `after_lock`, `after_object_publish`, `after_artifact_publish`,
  `before_generation_publish`, `after_generation_publish`, `after_previous_write`,
  `after_active_write`.

## 9. Runtime side (GDScript)

Pure records in `scripts/domain/content/` (no file, OS or clock access; no
`class_name`; other scripts `preload` them): `content_abi.gd` (`const CONTENT_ABI := 1`
and the schema id strings), `content_selection.gd`, `content_registration.gd`,
`content_compatibility.gd`, `content_capabilities.gd`, `content_location.gd`. Each
record has `static func from_dictionary(data: Dictionary) -> Dictionary` returning
`{"ok": true, "value": <record>}` or `{"ok": false, "reason": "<code>", "path": "<field>"}`.

Adapters in `scripts/adapters/content/`: `content_store_reader.gd` and
`generation_lease.gd`.

```gdscript
static func read_selection(store_root: String, which: String) -> Dictionary      # which: "active" | "previous"
static func validate_generation(store_root: String, selection: Dictionary, runtime: Dictionary, verify_files: bool) -> Dictionary
static func validate_generation_stamped(store_root: String, selection: Dictionary, runtime: Dictionary, stamp_mode: String, now_seconds: int = -1) -> Dictionary
static func acquire(store_root: String, generation_id: String) -> RefCounted     # generation_lease.gd; holds a FileAccess until freed
```

Reason codes match section 8 where the condition is the same, plus `store_missing`,
`selection_missing`, `selection_corrupt`, `selection_busy` (the bounded open retry
ran out), `content_abi_mismatch`, `native_format_mismatch`,
`capability_missing`, `unsupported_schema`, `lease_unavailable`. The reader opens a
selection file with a bounded retry (a replace in progress refuses the open for an
instant). It never falls back to another generation and never picks the newest
directory. It finds the generation at `generations/<first 16 characters of the
selection's id>` and refuses a registration that carries any other id
(`generation_id_mismatch`). `runtime` is `{"content_abi": int, "engine_version": String, "physics":
String, "platform": String, "arch": String, "required_capabilities": Array}`.

**The game runs the importer** through `scripts/adapters/content/importer_process.gd`, which reads the stream with the
pure `scripts/domain/content/content_import_events.gd`.

- **Which program.** `locate(executable_path, user_arguments)`:
  `--content-importer=<absolute path>` among the user arguments (the refusals of
  `--content-store`), otherwise `<game folder>/SmokinGunsContent/SmokinGunsContent.exe`.
  No `PATH`, no environment, no shell. A path that is not a file is `importer_missing`.
- **Arguments.** `inspect_arguments`, `plan_arguments` and `import_arguments` build the
  arrays; each ends with `--control-stdin`. On Windows the engine joins the array into
  one command line, wraps an argument in quotes only when it holds a space or one of
  ``!&'()+,;=[]^`{}~``, and escapes nothing (measured on 4.7.2: a quote is lost, a
  wrapped argument ending in a backslash swallows what follows). `command_line_arguments`
  therefore escapes for the child's parser, on Windows only, and refuses an argument that
  cannot arrive intact (empty, or a tab without wrapping) as `importer_not_started`. The
  suite sends 83 such arguments through a real child and fails if a later engine quotes
  differently.
- **The stream.** `sg.content.event/1` lines: first `sequence` 0, no gap, one `run_id`,
  exactly one terminal `result` event with an integer `exit_code` and a `status` string,
  nothing after it. Unknown fields and phases are accepted. The first fault refuses the
  whole stream (`event_not_json`, `event_not_object`, `event_schema_unknown`,
  `event_field_missing`, `event_run_id_changed`, `event_sequence_gap`,
  `event_after_terminal`, `terminal_event_invalid`).
- **The outcome** is fixed only when both streams have ended and the exit code is known,
  by these rules in order: not started, `failed` / `importer_not_started`; stream refused,
  `failed` with the refusal's reason, whatever the exit code (a stream that cannot be
  trusted is never a success); no terminal event, `failed` / `importer_crashed`; the
  terminal `exit_code` differs from the process's, `failed` / `terminal_event_mismatch`;
  exit 0 `ok`; exit 7 `cancelled`; anything else `failed` with the event's `reason`, or
  its `status`.
- **Pipes.** Opened non-blocking and polled every 10 ms by one reader thread per stream;
  both streams are always drained. In blocking mode a close from the main thread waits
  for the parked read (38 s measured on a silent child). A non-blocking read cannot tell
  the end of a stream from "nothing yet", so a stream has ended when the process has
  exited and the pipe reads empty. Nothing but a queue under a mutex is shared with the
  main thread; `poll()` is the only way out.
- **Cancelling.** `request_cancel()` writes `cancel` to the importer's standard input.
  `close()`, also run when the object is freed, closes the pipes (the importer reads the
  end of its input as the same cancellation), waits 5 s, then kills that pid and waits
  5 s, and joins its threads: no thread and no child outlives the object. `kill()` ends
  the child by pid.
- **Packaged.** `SmokinGunsContent.exe` is a launcher with a `python.exe` child. Driven
  through this runner from a package built in the suite: a completed import (exit 0), a
  failing `inspect` (exit 3: the launcher's exit code is the child's), a held import
  cancelled by the line (exit 7, nothing activated, staging empty), by `close()`, and
  killed. After a kill of the launcher no process of the package is left (the launcher
  holds its child in a kill-on-close job); the listing is by executable path, not by the
  launcher's pid.
- **Not verified:** whether a console window appears when a windowed export starts the
  console launcher (no window was opened); a release package without the fixture
  modules through the runner; a grandchild that keeps the pipes after the child has
  gone; a clean machine.

**The setup flow and its screen** (reached by a start with `--content-setup`, below):
`scripts/domain/content/content_setup_flow.gd` (a pure state machine),
`content_setup_text.gd` (pure: the sentences), `scripts/adapters/content/content_setup_paths.gd`
and `scripts/presentation/content_setup/content_setup_screen.gd`, run on its own as
`scenes/content_setup/content_setup.tscn`.

- **States:** `need_source`, `inspecting`, `planning`, `planned`, `importing`,
  `cancelling`, `done`, `failed`, `cancelled`. Every input returns the effects the
  caller carries out (run a command, request a cancel, leave, restart); the flow starts
  nothing itself. An input that makes no sense in a state changes nothing; the suite
  walks all 90 state and input pairs.
- **Three runs, each with its own run id and report:** choosing a folder runs `inspect`
  and then, without another click, `plan` (neither takes the store lock); `import`
  starts only from `planned`, on the player's action, with `--profile client` and never
  `--replace-profile`. A run id is never reused in a visit.
- **What is shown.** The plan's build and reuse counts are the report's `plan.nodes`.
  Progress is the last event's phase, module, asset and, only when the event carried
  both, `done` of `total`; a bar without both numbers shows activity only. No size is
  ever stated. When the importer sends unit events
  (section 7, "Unit events"), the screen also shows
  - one bar for the share of the weight done (`weight_done / weight_total` of the last
    `unit` event; by count when there is no weight) and that share as a whole-number
    percentage, rounded down, so 100 % only when everything is done;
  - a line of counts per step group ("Map visuals 31/39 · Bot routes 12/39"), up to four
    running units then "+N more", "Resuming: N steps already done" when the first
    finished units were reused, and the failed units;
  - the time left, only while the last `unit` event carries `eta_seconds`: "About N min
    left" to the nearest minute, "Less than a minute left" under 60 s, never a countdown
    in seconds. A shown value changes at most every 10 s; an event without an estimate
    takes the line away at once. The importer sends none for the first 60 s and until
    three units have finished (the rules are section 7's).

  An importer that sends no unit events gets exactly the view of the first paragraph.
- **Cancel** asks the importer through its standard input; the final state is what the
  run's outcome says. An import that completed before the cancel took effect is `done`.
  A finished `inspect` or `plan` that lost that race is `cancelled` and nothing further
  starts.
- **Failure** keeps the reason code, the detail, the exit code, the command and the
  report path, shown selectable. Retry runs the same command with a new run id; it is
  not offered for a reason a second try cannot change (`importer_missing`,
  `store_path_too_long`, `package_modified`, `unsupported_source`, ...). A store path
  over 96 characters fails before any run.
- **"Your installed content is unchanged"** is said only when the plan report showed an
  active generation, the run's ending can be trusted (not a crash or a stream fault) and
  its report does not say it activated anything.
- **`done`** names the generation and asks for a restart; it never says the new content
  is in use. The screen emits `leave_requested` and `restart_requested` and does nothing
  else: it never quits, restarts or changes scene.
- **Paths.** The store is `--content-store` (through `ContentBoot.store_argument`), else
  `<local data dir>/SmokinGunsGodot/content`, where the local data dir is the engine's
  per-user, per-machine folder for data that can be rebuilt (`OS.get_cache_dir()`:
  `%LOCALAPPDATA%` on Windows). On Windows that is
  `C:/Users/<name>/AppData/Local/SmokinGunsGodot/content`: 47 characters plus the user
  name against the importer's 96, where the first default, under the engine's
  `Godot/app_userdata/<project name>` in the roaming profile, left room for a name of
  19. The screen and the host both reach it through `ContentSetupPaths.process_store`,
  so they cannot name different stores. An exported build with no legacy pack beside
  it and no `--content-store` reads this default itself (section 14, "How a start finds
  its store"); the setup's restart still passes `--content-store`, which is the same
  store. A
  run's report is `<user data dir>/content-reports/<run id>.json`, refused when the
  source or the store is or contains that place, when the store lies inside the report
  folder, and when the source is or lies inside the store. Before a run the newest 20
  reports of that folder are kept and the older ones removed (`prune_reports`: regular
  files named `<run id>.json` directly in it, never a directory or a link).
  Measured on Windows 11 and Godot 4.7.2 only; another account, a redirected AppData
  and other platforms are not verified. `--content-source=<absolute path>` prefills the folder.
  Nothing reads the environment or searches the disk for a game folder.
- **No content needed.** The screen and what it preloads name no original art, font or
  sound, no resolver and no private lane (a suite reads the sources); the look is the
  clean menu skin's.
- **Every reason code** a run of `inspect`, `plan` or `import` can end with has a
  sentence; a suite scans the importer's Python sources and fails when a raised code has
  none. An unknown code is shown as itself with the run's detail.
- **Tested** with a stand-in importer, the importer from source and a packaged build
  (fixture source). `tests/content_runtime/setup_screen_capture.gd` renders every state
  off-screen.
- **Layout, held by the suite.** The panel has one size in every state, so the title and
  the button row never move; what a state says sits between them and scrolls inside the
  panel if it ever exceeds it. The first button of the row is the state's primary action
  and has the focus (a refused folder offers "Choose another folder" before "Try again").
  A disabled button keeps its size and holds no focus. Uneditable values are selectable
  text in the skin's text colour and wrap, so a path shows its end. The log appears only
  when it holds a line and is as tall as its lines up to six; Details is as tall as its
  text up to four lines and is hidden when empty; reason code, exit code and report sit
  behind a "Technical details" toggle that every new failure starts closed. The plan's
  sentence carries no number and no path: the counts and the store are said once, on the
  lines under it. The screen sets its anchors in `_init`, so it fills the window whether
  it comes from its scene or from `.new()`.
  **Not verified:** pad navigation, the folder dialog on screen, a real 1.1 folder end
  to end through the screen.

**The start with `--content-setup`**: `content_boot.gd`,
`setup_content_resolver.gd`, `release_data_pack.gd`, `scripts/runtime/content_setup_host.gd`
and one early return in `local_match_app.gd`.

- **The argument** is a flag among the user arguments: no value, given once.
  `--content-setup=<x>` and the flag twice are `invalid_request`.
- **Selection.** `ContentBoot.select` parses the role, `--content-store` and
  `--content-verify` as always and refuses them as always; then the flag. A role without
  `client` (a dedicated server) is `invalid_request`: its operator runs the importer.
  Otherwise the selection is mode `setup`, with a resolver that knows no asset and
  `store_root` "". The store named by `--content-store` is **not opened**: no reader
  call, no lease, no stamp read or written, whatever the path holds.
- **What the process does.** It prints `CONTENT_BOOT mode=setup` on stdout;
  `local_match_app.gd` hands itself to `ContentSetupHost` before building anything (its
  frame and input callbacks are switched off: its `_input` reads a HUD that was never
  built); the host shows the setup scene, unconfigured, so the screen reads
  `--content-importer`, `--content-store` and `--content-source` itself, and prints
  `CONTENT_SETUP_SHOWN store=<store>`.
- **Leave** prints `CONTENT_SETUP_LEAVE` and the process quits with 0.
- **Restart** (a finished setup) prints `CONTENT_SETUP_RESTART <json array>` and asks the
  engine to start a new process when this one ends. Its command line is the engine
  arguments, then `--`, then the user arguments without `--content-setup` and
  `--content-source` and with exactly one `--content-store=<store>`; every other
  argument keeps its place. When the store is not known nothing is restarted:
  `CONTENT_SETUP_RESTART_REFUSED <reason>` on stderr, exit 0.
- **Engine facts, measured on 4.7.2.** `OS.get_cmdline_args()` holds neither the `--`
  nor what follows, nor the options the engine consumed (`--headless`, `--path`,
  `--resolution`, `--rendering-driver`, ...). `OS.set_restart_on_exit(true, arguments)`
  gives the new process exactly `arguments`. So the host rebuilds `--headless` (for a
  process without a display) and `--path <project>` (for a run from a checkout); a
  window mode or a rendering driver given on the command line is not carried.
- **A start without the flag** does not run the setup unless the game chooses it: an
  exported build with no legacy pack and no `--content-store` whose default store cannot
  be used shows the setup by itself (section 14, "How a start finds its store"). An
  editor run, a `--script` run, a start with `--content-store` and a start with a legacy
  pack beside the executable never do.
- **Not verified:** an exported build restarting itself; a windowed start; a restart
  after a real import.

## 10. Where the code is

| Part | Files |
| --- | --- |
| Contracts and schemas | `tools/content_importer/contracts/` |
| Source profiles and snapshots | `tools/content_importer/source_profiles/` |
| Graph, keys, plan and executor | `tools/content_importer/coordinator/{module_api,registry,graph,keys,planner,executor}.py`, `tools/content_importer/recipes/` |
| Store | `tools/content_importer/coordinator/{store,objects,artifacts,cache_api,generation,selection,verify,faults,winfs}.py` |
| Commands | `tools/content_importer/cli/`, `tools/content_importer/coordinator/{importer,report}.py` |
| Packaging and child processes | `tools/content_importer/packaging/`, `tools/content_importer/coordinator/{package,process}.py` |
| Game side | `scripts/domain/content/`, `scripts/adapters/content/` |

## 11. Commands (`cli/`, `coordinator/importer.py`, `coordinator/report.py`)

Every command takes its folders as arguments; nothing is discovered from the
environment or the working directory. `--store` has no default. A report path given
with `--report` must be outside the source folder.

| Command | Lock | Writes |
| --- | --- | --- |
| `inspect --source <dir> [--profile-id sg11] [--report <file>]` | none | the report file only |
| `plan --source <dir> --store <dir> --profile client\|server [--replace-profile] [--report <file>]` | none | the report file only; the store directory is not created |
| `import --source <dir> --store <dir> --profile client\|server [--replace-profile] [--run-id <id>] [--no-prune] [--report <file>]` | store lock for the whole run | the store; `reports/<run_id>.json`; the report file |
| `verify --store <dir> [--generation <id> \| --which active\|previous] [--report <file>]` | none | the report file only |
| `activate --store <dir> (--generation <id> \| --previous)` | store lock | `active.json`, `previous.json` |
| `prune --store <dir> [--dry-run] [--report <file>]` | store lock | removes from the store what it no longer needs (section 12); the report file. `--dry-run` writes nothing |

`import`, in order: verify the package (when packaged); refuse a store path that is
too long (`store_path_too_long`, exit 3, section 12; nothing has been created yet);
open the source snapshot, which pins the archives; take the store lock and
`ensure_layout`; read the active selection for the capability union; `make_plan`;
`executor.run` with `staging_root = store.staging_dir`; `build_registration`;
`reuse_published`, and only when the generation is not already there
`assemble_registered` and `publish_generation`; `activate`; prune the store
(section 12; `--no-prune` skips it); write `reports/<run_id>.json`; remove
`staging/<run_id>/`. The report's `result` and the
terminal event carry `generation_reused`; the `generation` progress event has the
reasons `reused`, or `assemble`, `staged`, `published`. A failure or a
cancellation at any step leaves the old selection, removes `staging/<run_id>/` when
the process is still orderly, and still writes the report when the lock is held. An
import whose generation is already active is exit 0 with `activated: false`.

`plan` runs the same steps up to `make_plan` with no lock. A store that does not
exist plans every node as `build`/`no_artifact`. An active selection that is absent,
corrupt or whose registration does not validate contributes no capability and is
reported under `active`.

`verify` exits 0 when there is no finding, 5 when there is one, 3 for
`store_missing`, for `selection_missing` and for a `--generation` that is not in the
store. For `plan` and `verify`, a `--report` path inside the store is
`report_inside_store`, exit 2: writing it could create a store that does not exist.
A run id is used once: `import` refuses one whose staging directory or report already
exists (`run_id_in_use`, exit 2) and removes nothing.

Cancellation: `SIGINT` and `SIGBREAK` set the run's `CancelToken`; the run ends with
exit 7, reason `cancelled`, nothing activated. The token is polled between steps and,
inside the per-file loops of a step (publishing, assembly, the verifications of
`activate`, `verify`), before each file. A killed process needs no handler: that
is what the store's ordering is for.

Control by standard input (`cli/control.py`): `inspect`, `plan`, `import`, `verify`
and `activate` accept `--control-stdin`. A program that starts the importer with
pipes cannot send it a console signal; with the flag the importer reads its standard
input for the whole run, and a line that is `cancel`, or the end of the input, sets
the same `CancelToken` the signals set. The run ends the same way: exit 7, terminal
event with `status` `cancelled` and `reason` `cancelled`, nothing activated,
`staging/<run_id>/` removed, the report written when the lock is held. The rules:

- The line is compared after stripping ASCII whitespace and must be exactly
  `cancel` in lower case; `CANCEL` and `cancelx` are other lines. Any other line is
  ignored and reading goes on. A line longer than 4096 bytes is dropped whole.
- The end of the input cancels: the starter closed the pipe or died. A standard
  input that is absent, closed, the null device, or that fails to read is an end of
  input and cancels at once: the caller asked for the channel and gave none.
- Without the flag standard input is never read.
- The watcher is stopped before the terminal event: a line or an end of input that
  arrives after the work is done changes nothing, and the run's own result stands.
- The watcher reads the raw descriptor, never the buffered `sys.stdin`: a daemon
  thread parked in a buffered read makes CPython 3.14 abort at exit (measured here:
  30 of 30 runs over an open, silent pipe). A run that finishes on its own over such
  a pipe exits with its own code.
- Every helper process a store command starts goes through `process.run_child`,
  which gives it the null device as standard input, so no helper can take the line.

Run packaged by hand, not by a committed test: a cancellation by the line and one by
closing the pipe (exit 7 both, nothing activated, staging gone), and ten `inspect`
runs over a silent pipe (exit 0). Not tested: a starter that is killed rather than
closing its pipe (Windows closes the pipe with the process, so the end of input
should follow).

Package integrity: when packaged, every command except `identity` first calls
`package.require_intact(info)`; `identity` runs the same check itself and reports
every difference instead of stopping at the first. A listed file that is missing or differs, or a file
under `app/` or `runtime/` that the manifest does not list, is
`CommandError(ExitCode.INTEGRITY, "package_modified", ...)` naming the first such
path. `__pycache__` is not exempt: the launcher must not write bytecode.

Jobs: the real process entry (`cli.__main__.entry()`, which the launcher calls)
enters a kill-on-close job with `process.enter_kill_on_close_job()` before it starts
any child, keeps the handle for the life of the process and never closes it.
`main(argv)` called in-process (tests) does not. `process.run_child(..., cancel=None)`
puts each child in its own nested job, polls the token, and on cancellation or
timeout terminates that child's job only, then raises `Cancelled` or reports
`timed_out`.

Fault injection: `cli.__main__` calls `faults.enable()` only when
`registry.fixtures_present()`.

Report, schema `sg.content.report/1` (ordinary JSON, not canonical: it carries
durations and local absolute paths): `schema`, `command`, `run_id`, `status`
(`ok`, `failed` or `cancelled`), `exit_code`, `reason`, `package` (`packaged`,
`digest`), `python`, `request` (`profile`, `replace_profile`, `source_root`,
`store_root`), `source` (`profile_id`, `profile_version`, `source_digest`, `archives`,
`ignored_archives`), `active_before`, `plan` (`nodes`: `ref`, `build_key`, `action`,
`reason`; `capabilities_requested`, `capabilities_removed`), `result` (`built`,
`reused`, `builder_invocations`, `generation_id`, `registration_sha256`, `activated`,
`previous_generation_id`, `files_linked` and `files_copied`: the installed files put
in place as a hard link or as a copy, both 0 when the generation is reused;
`objects_replaced`: the damaged objects whose name a rebuilt file took),
`verification` (for `verify`: the findings),
`orphaned_staging` (`count`, `bytes`; counted after the prune, so an import that
pruned says 0), `prune` (for `import` and `prune`: `dry_run`, `previous`, `removed`
with a `count` and `bytes` for each of `generations`, `artifact_records`, `objects`,
`staging`, `temporary_files`, `leases`, `stamps`, `reports`, `unit_cache`; `generation_ids_removed`;
`kept` with `generations` as `dir`, `generation_id`, `why` (`active`, `previous`,
`leased`, `unclassified`, `in_use`), `artifact_records`, `objects`, `other`,
`other_count`; and, when they apply, `notes`, `skipped` (`reason`, `message`,
`finding`), `error` (`reason`, `message`, `path`), `cancelled`), `durations_ms`
(`snapshot`, `plan`, `build`, `generation`, `activate`, `prune`, `total`). Fields that do not
apply to a command are absent. `contracts/abi.py` holds `CONTENT_ABI = 1`; a test
compares it with `scripts/domain/content/content_abi.gd`.

## 12. Amendments

Where this section and an earlier one disagree, this one holds.

**Frozen values.** Each digest has a golden test: literal inputs and the literal hex
result, for `module_digest`, `recipe_digest`, `build_key`, `compute_source_digest` and
`compute_generation_id`, and canonical vectors at depth 200 (accepted) and 201
(`too_deep`). A change to a key body's field names, its domain or its layout fails a
test that names the frozen value.

**Paths are ASCII.** A `rel_path` holds only the characters 0x20 to 0x7e. A member
name with any other character is rejected with `non_ascii`; nothing is NFC-normalized
and no Unicode table takes part. The three profile archives are pure ASCII
(checked). Device names also include `conin$` and `conout$`. An `asset_id` may still
hold any text without control characters.

**Identifiers are path segments.** `module_id` and `node_id` match
`^[a-z0-9][a-z0-9_.-]*$` and must also be a valid one-segment `rel_path` (so no
trailing dot, no device name). `records.validate` checks it, the GDScript records
check it, and the planner checks it for every module and node before anything is
keyed or built (`invalid_identifier`, exit 8). `executor.run` checks `run_id` against
`store.RUN_ID` on entry (`invalid_run_id`, exit 2).

**Record rules added.** In a `registration`, every `files[].path` starts with
`files/` (`pattern_mismatch`), and an `unavailable` id that is also an asset id is
`duplicate_entry`. In an `artifact`, `reads` and `dependencies` (by `node`) are
strictly ascending (`not_sorted`, `duplicate_entry`), and `validation.passed` is the
constant `true`: a record exists only for a build that validated. `registration.json`
and an artifact record larger than 16 MiB are refused unread (`registration_invalid`,
`cache_record_corrupt`).

**Key body.** `source_digest` replaces the expanded source block (section 6). Every
`module_digest` also covers `SOURCE_SEMANTICS_FILES` in `keys.py`, the code that
decides which bytes a module sees and what they are called:
`content_importer/source_profiles/{paths,profile,archive,snapshot}.py` and
`content_importer/contracts/canonical.py`. A profile document is part of the source
only through `profile_version`, so a test pins the SHA-256 of `sg11.json` beside its
version: editing the profile without raising the version fails.

**Links.** A reparse point (junction, symbolic link, mount point) anywhere under a
generation directory, a listed file included, is the finding `link_in_generation` in
`verify_generation` and the same reason in the GDScript reader. A directory that
cannot be listed is `unlisted_file` in both.

**Boot order on the game side.** Lease first, then validation, then mounting:
`content_store_reader.open_selected(store_root, which, runtime, verify_files,
stamp_mode := "", now_seconds := -1)` reads the selection, acquires `GenerationLease`
on the generation it names (`lease_unavailable`), validates, and returns `{"ok": true,
"value", "generation_dir", "files_checked", "files_verified", "checked", "stamp_state",
"stamp_note", "selection", "lease"}`; on any failure the lease is released. The
game calls nothing else to open content. `registration.json` bytes that are not valid
UTF-8 are `registration_invalid` in both languages.

**What `verify_files` switches.** `validate_generation` always walks the whole
generation directory and checks, in this order: no link, every listed file present
with the listed size, nothing unlisted. `verify_files` decides only whether each
file's SHA-256 is computed. The result carries `files_checked` (always the number of
listed files) and `files_verified` (the number hashed). With `verify_files` false a
change of bytes that keeps a file's size is not seen; that is the whole difference,
and it is what choosing how often a game start pays for hashing decides
(measured: about 50 ms for 200 files without hashing, about 1.2 s for the
same 200 MB with it). Files are hashed on the engine's worker pool; what is reported
is what hashing in registration order would report first.

**The verified stamp.** It keeps a fast start when possible. `validate_generation` never
reads or writes a stamp. A game start goes through `validate_generation_stamped`, which
does everything above and differs only in the hashing:

- A start that hashed every file of the generation and found it sound writes
  `<store>/checked/<first 16 characters of generation_id>.json`: canonical JSON with
  exactly `schema` (`sg.content.checked/1`), `generation_id`, `registration_sha256`,
  `store` (the store root as the process spelled it), `files` (the count) and
  `stat_sha256`, the SHA-256 of one line per listed file in registration order: path,
  registered size and modified time in whole seconds, separated by tabs, ended by LF.
- A later start in mode `fast` (the default) skips the hashing only when that stamp
  parses, has exactly those fields, names this generation, registration hash, store
  path and file count, and its `stat_sha256` equals the one computed from the files'
  current modified times. Anything else is "no stamp": every file is hashed and the
  stamp is written again. A moved or copied store therefore hashes once at its new
  place.
- The walk, the presence and size of every file and the unlisted-file check always
  run first. A stamp can make a start faster and nothing else: it never turns a
  refusal into an acceptance.
- No stamp is written while any listed file was modified less than 2 seconds before
  the start (a same-second, same-size change would be invisible), or has no known
  modified time. The start is accepted; the next one hashes and tries again.
- A store that cannot be written is accepted too, and the start says so (section 14).
  The write is a unique temporary file renamed over the stamp, so starts that overlap
  (the game and its server child) leave one whole stamp.
- **The limit.** A stamp is a witness of metadata, not of bytes. A file rewritten with
  other bytes of the same size and with its modified time put back is accepted by a
  `fast` start. `--content-verify=full` (section 14), the importer's `verify`, or
  deleting `checked/` finds it. This is the one place where size and modified time
  stand in for a hash, by choice; everywhere else in this contract they
  never do.

Measured on the real 609 MB generation (2706 files, 12 cores, machine under load):
start of the whole process 7.8 to 8.3 s with serial hashing as before, 3.2 to 3.8 s
with pooled hashing, 2.9 to 3.6 s on a stamp; a process with no store starts in 0.7 to
0.9 s. Not measured on fewer cores, where the stamp matters more.

**Where the two verifiers differ, on purpose.** The GDScript reader does not check
that `registration.json` is in canonical form, does not recompute `generation_id`,
and accepts a JSON number written `1.0`. It relies instead on the selection's
`registration_sha256`, which the Python side writes only after its own full
verification. Everything else it refuses, Python refuses, and the reverse.

**Path length.** Windows refuses an absolute path over 259 characters unless long
paths are enabled machine-wide, which the importer neither requires nor changes. Two
checks keep every path the importer writes under that limit.

- At the start of `import`, a store whose absolute root is longer than
  `STORE_ROOT_MAX_CHARS` (96) is refused by name (`store_path_too_long`, exit 3, with
  `path`, `length`, `limit` and `run_id_chars`) before anything is created. The number comes from a
  measurement of the real import: the deepest path it writes is 152 characters below
  the store root (the models node's scratch directory, where the unmodified catalogue
  tools write `assets/_restricted_derivatives/asset_catalogue/models/<64 hex>.json`);
  the deepest installed file is 145, a staged one 143, a node's staging file 122.
  259 less 152, a separator and a margin of 8 is 98, rounded down to 96. A run id
  longer than the default 16 characters lowers the limit by the difference. A module
  that writes deeper than 152 must lower the constant; a test pins the four maxima
  (`tests/content_importer/test_store_path_budget.py`).
- `assemble_registered` still refuses, before copying anything, a generation any of
  whose files would have an absolute path longer than 259 characters either in
  staging or in its final place (`path_too_long`, exit 3, naming the file). It is the
  exact check; the first one is what a person meets.

The first real import found this: with a 64-character directory name per generation
the store root could be at most 64 characters, less than an ordinary per-user data
directory, and the models node's child process wrote longer paths still, which only
worked because the development machine has long paths enabled. Hence the
16-character directory name and the short staging names of sections 7 and 8.

**Publishing under a scanner.** The generation rename retries sharing refusals for
about 30 seconds, since an antivirus or indexer may hold a freshly written file that
long. `verify_generation` returns `registration_sha256` and `activate` uses that
value, not a second read.

**What is promised about durability.** A process killed at any point leaves a
complete, verified selection: tested at seven points. A power cut is not tested and
only this is claimed: every file's bytes are flushed before its name is published,
and each rename is atomic on NTFS. That a reported success survives a power cut, and
anything on FAT, exFAT, ReFS or a network share, is not claimed.

**Pruning the store (`coordinator/prune.py`).** A store must not grow with every import.
Without pruning, every import of a changed source leaves a full generation (609 MB for the 1.1 folder), its objects, its
records and its report for ever. A successful `import` prunes as its last step,
after `activate` and under the same store lock, and `prune` is a command of its own.
This replaces the sentence of plan 13.3 that V1 never moves a published generation,
for one case only: a generation nothing needs is removed. Nothing is repaired.

- **Precondition.** `active.json` is valid and its generation verifies in full;
  otherwise nothing is removed and the block says why (`skipped.reason`
  `active_not_verified`, with the finding). An import's prune is the one caller that
  does not hash the generation a second time: `activate` has just verified it
  completely under the same lock (published now, reused, or already active), so the
  import passes that id and the precondition is that `active.json` is valid and names
  exactly it (`active_changed` otherwise). The `prune` command always verifies in
  full. A corrupt or absent `previous.json` does not stop a prune; the block says it.
- **Kept, always.** The active generation; the previous one; every generation whose
  lease file a live process holds open right now; whatever cannot be classified (a
  directory name that is not 16 hex digits, a registration that cannot be read, a
  lease that cannot be probed, a record that does not validate). `store.lock`,
  `active.json`, `previous.json`, `.gdignore`, `README.txt`, `quarantine/` and every
  name the layout does not define are never touched. Neither selection is ever
  written.
- **Removed.** Every other generation, with its lease and its `checked/` stamp;
  artifact records no kept generation and no node of this run's plan names; objects
  no kept record names (none at all when a kept record or a kept generation's
  registration cannot be read); `staging/` directories of other runs; the temporary
  files a kill leaves (`objects/sha256/.tmp-*`, `.<name>.<16 hex>.tmp` beside a
  selection, a record or a report); leases and stamps of generations that are not
  there; reports beyond the newest 20, this run's own among the 20.
- **The unit cache** (class `unit_cache`, `<store>/cache/units/<64 hex>/`,
  written by the maps module, `modules/maps/unit_cache.py`): the units of a node that was
  being built, so that a rerun of an interrupted import restores them. Each entry names
  its node as `{module_id, node_id, options_sha256}` (`prune.unit_node_digest` of the
  node's options) in its `unit.json`. Removed: every entry of a node that has an artifact
  record (the node cache serves a rerun then); of the nodes without one, every entry but
  those of the newest (the latest `unit.json` modification time; a tie keeps every tied
  node), which is the plan an unfinished import will resume; an entry that was never
  committed (no readable `unit.json`) and a temporary commit folder. A name that is not 64
  hex digits, or not a real directory, is unclassified and kept. An entry's `unit.json`
  is removed first, so a kill in the middle leaves an uncommitted folder the next prune
  removes. The report counts it under `removed.unit_cache`.
- **How a lease is told held.** The game holds `leases/<id>.lock` open for reading.
  An exclusive open (share mode 0) fails exactly while another handle is open: that
  is the probe. To remove a generation the prune keeps that exclusive handle across
  the rename of the directory, so a game that tries to take the lease in that instant
  is refused (`lease_unavailable`) instead of leasing a generation that is going.
- **Order, which is what makes a kill safe.** A generation directory is renamed, in
  one rename, into `staging/<run_id>/t/<n>` and only then deleted; its lease and
  stamp go after it; records go before the objects only they name. A kill at any of
  nine points (`faults.PRUNE_FAULT_POINTS`) leaves selections untouched, both
  generations verifying, no half-deleted directory under `generations/`, and
  leftovers the next prune removes.
- **Never outside the store, never through a link.** Every class directory must be a
  real directory that resolves to its place under the store root, and every removed
  entry is checked to lie inside it. A link, junction or other reparse point is never
  followed: at the top of a class directory it is left and reported, inside a removed
  tree it is unlinked as the link. `shutil.rmtree` is not used.
- **An import never fails because of its prune.** The content is installed and active
  by then: an error is the report's `prune.error` and a line on standard error, a
  cancel is `prune.cancelled`, and the import ends `ok`, exit 0. The reason codes
  `prune_precondition_failed` (exit 5), `prune_failed` (exit 6) and
  `prune_path_outside_store` (exit 5) are the `prune` command's only; an explicit
  list in `tests/content_runtime/setup_flow_test.gd` (`PRUNE_ONLY_REASONS`) holds
  that, and a fourth `PruneError` code that is not listed fails that suite.
- **Tested with a real game.** `tests/content_runtime/store_prune_lease_test.gd`: a
  Godot process starts on the active generation through
  `ContentStoreReader.open_selected` and holds its lease across two later imports, an
  import's prune, a `prune` and a dry run; the generation stays, reported `leased`,
  and the next prune after the game ends removes it. A game start on the active and
  on the previous generation while a prune is held half way succeeds and changes
  nothing.
- **Cost, measured on the real 1.1 folder.** An import with nothing to do: 8.3 s, of
  which the prune 0.9 s (12.1 s and 3.5 s before the second hash was dropped). The
  `prune` command alone: 2.7 s. A first import: 115.6 s, the prune 0.9 s of it.
- **What the byte counts mean.** In `removed.<class>`, `bytes` is the sum of the
  sizes of the names removed, not the space freed: an installed file shares its
  bytes with its object, so removing a generation frees almost nothing by itself
  and the space returns when the objects only it named go. The classes must not be
  added up to get space freed.
- **What it gives up.** Returning to a source older than the previous one rebuilds
  it: its cache went with it.
- **Not verified.** The instant between the probe and the rename against a real game
  (the handle is held across it by design; the suite checks the overlap with a
  sleeping prune, not that instant); a power cut; a packaged build's `prune`; a file
  system other than NTFS.

**What is promised about links.** Because an installed file and its
object are one file, damage to either is damage to both and to every generation that
names the object. `verify` fails with the same finding codes for each such generation,
and a prune refuses to run while the active generation is damaged. Damage never
spreads silently, and this is where one rule of sections 7 and 8 changed: a cache
lookup that finds an object of the wrong size or bytes no longer refuses with
`cache_object_corrupt`. It is a miss (`cache_output_missing`): the node is built
again and `publish` puts the verified new file under the object's name in one call
(the report's `result.objects_replaced` counts these). Without that, one damaged
installed file would have refused every later import for good. The damaged file is
never written, so the other names keep the damaged bytes until their generation is
removed. A replacement refused because a process holds the damaged file through the
object's own name is `artifact_publish_failed` (exit 6) and leaves the object as it
was; a process holding an installed name does not block it. An object that cannot be
read at all is still `cache_object_corrupt`. An import of the same source whose
generation is damaged is still `generation_corrupt_repair_unavailable` (the damaged
object has been replaced by then; the generation is left as it is). After the damaged
generation is removed, by prune or by hand, and its source is imported again, the
result verifies and every object and installed file of the new generation is
read-only. Measured on the real 1.1 folder: a first import 90.5 s with 2705 files linked
and none copied, an import with nothing to do 7.6 s. Not promised: a file system other
than NTFS, a store on a second volume, a real game holding a file while its object is
replaced (tested with a stand-in process), a power cut, Windows before 10 1809 (the
probe falls back to copies).

**The note in the store.** `ensure_layout` writes `README.txt` at the store root when
it is absent (ASCII, LF): what the folder is, that it can be deleted while the game is
not running, and that its files must not be edited. It is outside every generation,
no check reads it, and an edited one is left alone.

**A damaged generation.** `generation_corrupt_repair_unavailable` carries in
`details["remedy"]` what can be done. An import cannot repair the generation: it stops
before it prunes. If the generation is neither the active nor the previous one, the
`prune` command removes it, when its registration can be read and no game holds it,
and a fresh import then builds it again. If it is the active or the previous
generation, or its registration cannot be read, prune does not remove it, and the two
paths (`generations/<first 16 characters of the id>` and `leases/<id>.lock`) must be
deleted by hand with the game closed.
`activate --previous` swaps the two selections: the generation left behind becomes
`previous`.

**Left over after a kill.** `objects/sha256/.tmp-*`, `.<name>.*.tmp` beside a
selection and `staging/<run_id>/` are never loaded; the next prune removes them
(above), and an import run with `--no-prune` only counts the staging directories. Since the per-file loops run on threads
(section 8), one kill can leave as many `.tmp-*` files as there are workers.

## 13. Production modules and the legacy alias rule

`modules/lanes.py` implements this section, and `tests/content_importer/alias_vectors/`
holds its shared vectors.

### One file, one asset, one rule for its name

A production module installs **one asset for every file it copied or made, and one file
for each such asset**. The asset id says what the file is, and the output path follows
from the id:

| File | Asset id | Output path under the node |
| --- | --- | --- |
| a source member copied unchanged | `pkg:<archive>::<member>`, the occurrence's own `asset_id` | `<lane>/<member>` |
| a file the importer made | `derived:<lane>/<path>` | `<lane>/<path>` |

Lanes: `smokinguns/sg_pak0.pk3` is `sg_pak0`, `smokinguns/included_fanpak0.pk3` is
`included_fanpak0`, the model catalogue is `asset_catalogue`, and the map set is `maps`.
`baseq3/pak0.pk3` has no lane: no member of it is copied, as the checkout never extracted
it. An installed file is therefore `files/<module_id>/<node_id>/<lane>/<path>`.

**Contained assets.** One exception to "one asset per file". A file of a *container kind*
may also be named by further assets, one for each thing inside it. V1 has one container
kind, `map_pack`, and one contained kind, `map`. The maps module installs two files and
their two own assets, and one contained asset for each map in the pack:

| Asset id | Kind | Outputs | Capabilities |
| --- | --- | --- | --- |
| `derived:maps/mapdata.pck` | `map_pack` | `maps/mapdata.pck` | client, server |
| `derived:maps/bake_record.json` | `map_record` | `maps/bake_record.json` | client, server |
| `map:<map_id>`, one for each map | `map` | exactly the one output of the pack | those of the pack |

The pack and the record follow the rule above. A contained asset has these further rules:

- Its map id matches `^[a-z0-9_]+$`; `map:` is the whole prefix.
- Its `outputs` are exactly one path, the output of a `map_pack` file of the same artifact,
  its `depends_on` is empty, and its capabilities equal those of the asset that owns that
  file (the one asset naming it that is not of kind `map`).
- An asset whose id starts with `map:` is of kind `map`.
- A file named by more than one asset is a `map_pack` file, with exactly one owner and
  otherwise `map` assets.
- It has no file of its own, no output path derived from its id and no alias from a legacy
  path. The lane functions refuse `map:<map_id>` as an output path and as a legacy path, in
  Python (`modules/lanes.py`) and in the game (`content_aliases.gd`); both run the same
  vectors (`output_only` holds the `maps` lane: an output path, no legacy path).
- The installed file is one file. It is listed once in the registration's `files`, and
  everything that counts files counts it once, however many assets name it: the importer's
  verification (`files_checked`, `bytes_checked`) and the game's reader and verified stamp.

The pack is `mapdata.pck` in lower case: an output path never carries upper case (section
3), so the file a build calls `MapData.pck` cannot be installed under that spelling. Its
installed path is `files/maps/set/maps/mapdata.pck` for module `maps`, node `set`.

The artifact-record check (section 2, `contracts/records.py`) refuses a contained asset that
breaks the rules above, as `contained_asset_invalid` with the pointer at the asset, and an
output named by more than one asset that is not a `map_pack` file with one owner and `map`
assets besides, as `shared_output_not_container` with the pointer at the second asset
naming it. The registration-record check and the game's check of a registration do not
repeat it: they require only that every output an asset names is a listed file, so they
accept any number of outputs on one asset. The game's resolver refuses an asset without
exactly one output when it is resolved (`asset_not_single_file`). The coordinator still
refuses an asset id provided twice, an output path installed by two artifacts and an asset
naming an output that is not listed.

This is the layout the developer checkout already keeps under `assets/`, so a fixed
table turns a legacy path into an asset id (plan section 8, "exact existing pack paths
behind the resolver without renaming"):

| Legacy prefix | Asset id prefix |
| --- | --- |
| `res://assets/_restricted_upstream/asset_catalogue/textures/` | `derived:asset_catalogue/textures/` |
| `res://assets/_restricted_upstream/included_fanpak0/` | `pkg:smokinguns/included_fanpak0.pk3::` |
| `res://assets/_restricted_upstream/sg_pak0/` | `pkg:smokinguns/sg_pak0.pk3::` |
| `res://assets/_restricted_derivatives/asset_catalogue/` | `derived:asset_catalogue/` |

The rest of the path is lowercased and must then be a normalized relative path
(section 3), else `invalid_alias`; a path under no prefix is `no_lane`. The table lives
twice, in `modules/lanes.py` and in `scripts/domain/content/content_aliases.gd`, and
both run `tests/content_importer/alias_vectors/legacy_aliases.v1.json`. No other legacy
lane has an alias: the OGG lanes (`weapon_audio`, `music_audio`) are replaced by the
original WAV members (plan 13.6), and the map lanes have none.

**Letter case.** An asset id never carries upper case, but 146 files of the two
archive lanes do (`.import` sidecars not counted; 111 of them of a kind in the table
below, among them one sound, `sound/donut/Gate_Squeak.wav`). A store is lowercase by
construction. The development resolver reaches such a file by its lowercase id: it
asks the lowercase path first and, on a miss, finds the real spelling by matching each
path component below the lane directory against the directory's listing without regard
to ASCII case. That works on loose files and in a mounted pack, where a lookup is
case-sensitive and a lowercased one would miss (a build's `Content.pck` stores a lane
file under the checkout's spelling). A directory is listed once for the life of the
resolver. Two files that differ only by case, neither being the lowercase name, are
the refusal `ambiguous_case`; none is picked. A legacy path that names an existing
file as the caller spelled it reaches that file first, so what a consumer opens today
it still opens through the resolver.

No file may be produced by two modules. A JSON file the importer installs unchanged
from a developer tool (the model manifest, the GLB index) keeps the `res://assets/...`
strings that tool wrote; they are aliases the resolver translates, not paths anyone
opens.

### Kinds

| Kind | What |
| --- | --- |
| `sound_wav` | a `.wav` member |
| `image` | a `.tga`, `.jpg`, `.jpeg`, `.png`, `.pcx` or `.bmp` member, and a catalogue texture |
| `shader_script` | a `.shader` member |
| `skin` | a `.skin` member |
| `text` | a `.txt` or `.cfg` member the images module carries, and a `*.cfg` member under `maps/` of `smokinguns/sg_pak0.pk3`, which the actor_facts module carries |
| `font_table` | a `.dat` member under `fonts/` |
| `hit_volumes` | a `.hit` member |
| `animation_cfg` | an `animation.cfg` member under `models/wq3_players/` |
| `model_manifest` | `asset_catalogue/manifest.json` |
| `model_index` | `asset_catalogue/glb/glb-index.json` |
| `model_glb` | `asset_catalogue/glb/<name>.glb` |
| `model_payload` | `asset_catalogue/models/<name>.json` |
| `map_pack` | `maps/mapdata.pck`, the container of the `map` assets |
| `map_record` | `maps/bake_record.json` |
| `map` | a contained asset: one map inside the pack, `map:<map_id>`; it has no file of its own |

### The modules

| Module | Node | Capabilities | Rule |
| --- | --- | --- | --- |
| `audio` | `wav` | client | recipe `audio_members` |
| `images` | `members` | client | recipe `image_members` |
| `actor_facts` | `members` | client, server | recipe `actor_fact_members` (hit volumes, animation tables, map info files) |
| `models` | `catalogue` | client | recipe `model_catalogue` |
| `maps` | `set` | client, server | recipe `navgraph_spacing`; it wraps `map_set.build_map_set` |

`audio`, `images`, `actor_facts` and `models` do not use the Godot worker, so they carry no
engine identity. `maps` declares `uses_godot_worker`, so its node carries one and its build
key covers the worker files, and it bakes with the map kit (`runtime/maps/kit/`) and the
release template (`runtime/godot/sg-content-worker.exe`) of the package, found through
`toolchain.packaged`. Where there is no map toolchain (a checkout, a package built without
a kit) `maps` plans no node and says `maps_toolchain_absent` in one line on stderr; the
line is not in the event stream or the report. A package that claims a kit it does not
have is a failed command (`maps_toolchain_unusable`), never the same as no toolchain. A
`server` import builds `actor_facts` and `maps`.

`actor_facts` also installs every `*.cfg` member under `maps/` of `smokinguns/sg_pak0.pk3`
(kind `text`, client and server, not required): the per-map info files (long name, author,
description) the map catalogue takes its display names from. A server names its maps from
the same catalogue, which is why they are not in the client-only `images` module. On the
original game that is 5 files, 8566 bytes. The `maps/*.cfg` of `included_fanpak0` are not
selected, because the game does not read them. The game does not read any of these from
the store yet: `map_catalogue_source.gd` still lists the developer lane.

The `maps` node's options are the sorted map ids, `kit_identity` and `template_sha256`.
`build` recomputes the kit's identity and refuses another kit (`maps_kit_mismatch`) or
another template (`maps_template_mismatch`); it refuses before staging anything when the
deepest path it would create passes 259 characters (`maps_path_budget`; with a store root
of 96 characters about 3 characters are left). A failed step of the set is
`maps_step_failed` with the step and its failures; a cancelled set ends as `cancelled`
(exit 7). `validate` is read-only and starts no process: the record is valid and names the
node's maps and kit, and the pack's file table has the record's entry count and digest
and the seven files of every map. The maps are those `inputs.select_maps` finds in
`smokinguns/sg_pak0.pk3` and `smokinguns/included_fanpak0.pk3` (39 on the original game;
`dm_xmas` is in neither archive, so it is never selected).

A rebuild of the map set is not byte-reproducible (Godot assigns ids when it saves a
scene). A re-import reuses the artifact and builds nothing. When a cached pack is damaged
the node is rebuilt, the same build key then names other bytes, and the generation id
changes. `nondeterminism_conflict` is raised only when an intact record exists for the key
and a build publishes other bytes, which the import lock prevents in a normal run.

**A production module plans nodes only for source profile id `sg11`.** For any other
profile id its `plan` returns no node. The fixture profile (`sgtest`, reachable only
through `--profile-file` in a package that carries the fixture modules) therefore still
exercises the fixture modules alone, and a test of a production module builds its own
small archives under a profile whose id is `sg11`.

**Member recipes** (`recipes/<recipe_id>.json`, schema `sg.content.recipe.members/1`):

```json
{"schema": "sg.content.recipe.members/1", "module_id": "audio",
 "provenance": "<where the list comes from>",
 "selections": [{"archive": "smokinguns/sg_pak0.pk3", "root": "sound",
                 "extensions": ["wav"], "required": true}]}
```

A member is selected when its archive is the selection's, its normalized path starts
with `root` + `/` (every member when `root` is empty) and its extension, without the
dot, is listed. Selections name occurrences, not resolved names: the same path in two
archives is two files, as it is two lane files in the checkout. A member selected twice
is installed once. A `required` selection that selects nothing fails the build with
`required_members_missing` (exit 3). An archive the profile does not list is
`recipe_archive_unknown` (exit 8), raised when the plan is made. The three member
recipes are derived from `tools/release/demo_content.json`, the tested statement of
what a build carries; a test in the developer checkout holds them to it.

As built (`modules/members.py`):

- A selection may carry `"names"`, a non-empty list of lowercase file names. It narrows
  the extension rule to members whose last path segment is listed; it never widens it.
  `actor_fact_members` uses it for `animation.cfg`.
- A recipe file that is unreadable, repeats a key, has another schema or module id,
  names an archive with no lane, a root or extension that is not normalized, an
  extension the module has no kind for, or the same selection twice is
  `recipe_invalid` (exit 8).
- `audio_members` also selects the `music` directory of `sg_pak0`, which the release
  declaration does not sweep: the developer music lane is converted from it
  (`tools/music/convert_private_music.py`), and plan 13.6 keeps the WAVs.
  `actor_fact_members` is `required` although the release marks its tree optional: a
  server without hit volumes cannot place a shot.
- `build` refuses an extraction whose size is not the archive directory's
  (`member_size_mismatch`, exit 4). `validate` findings: `member_not_installed`,
  `output_not_selected`, `size_mismatch`, `output_unreadable`, and for `audio`
  `wav_not_riff` (not RIFF/WAVE, cut short, or no `fmt `/`data` chunk), `wav_not_pcm`,
  `wav_unsupported_layout` (anything but 8 or 16 bits in 1 or 2 channels).
- Node options are `{"profile_id": "sg11", "recipe_id": "<id>"}`. Implementation files
  are the module's own `__init__.py`, `modules/members.py` and `modules/lanes.py`.

**Models.** The module runs the existing `tools/asset_catalogue/catalogue.py` and
`export_glb.py` (through `workers/python/export_runner.py`) over every model member of
the three profile archives, in a scratch directory, and installs what a release
carries today: `manifest.json`, `glb/glb-index.json`, every GLB the index names, every
extracted texture, and every `models/<name>.json` payload cut down to `schema_version`,
`format`, `name` and `tags`, except the payloads the recipe lists, which are installed
whole (the map item models). The kept text of a cut payload is a verbatim slice of the
source text, never a re-serialisation, exactly as `tools/release/md3_payload_slimmer.gd`
does it. No output holds a path of the machine that made it.

### The map bake record (`maps/bake_record.json`, `sg.maps.bake_record/2`)

The record tells the game what the one pack of the `maps` module holds and how it was
baked, so that a start can REFUSE a foreign or incomplete bake loudly (plan 13.4).
`map_set.make_bake_record` writes it. The record is **closed**: an unknown field anywhere
is `unknown_field`, and any change to it is another schema name, which a game that does
not know the name refuses (`unsupported_schema`). The validators read data and do not care
about the order of keys.

**Two schemas.** `/1` was the first published shape: six files
a map. `/2` adds ONE thing: each map owns a seventh file, its visibility sidecar
`map_bundles/<id>.mapvis` (below), listed in `files` and counted in `pack.entries`. No
field was added, removed or renamed, and every other rule is the same.

- The importer always WRITES `/2` (`bake_record.check_written`, which
  `map_set.check_record` and `MapsModule.validate` use, is `check` plus "the schema is
  `/2`"; a valid `/1` record is `unsupported_schema` at `/schema` there).
- A game of this version READS both and nothing else: `/1` with exactly the six files and
  `6 * len(maps)` in the count, `/2` with exactly the seven and `7 * len(maps)`. A `/1`
  store therefore starts and plays as it did, without sidecars (`map_vis_source.gd` then
  answers no hull and prints `MAP_VIS missing map=<id> reason=mapvis_absent` once a map).
  A `/1` record that lists a `.mapvis`, and a `/2` record in which a map lacks its own,
  are `map_file_set_invalid` at that map's `files`.
- A game built BEFORE `/2` refuses a `/2` store by name (`map_record_invalid`, the detail
  `unsupported_schema at /schema`), as this section has always said of any record change:
  a store re-imported by the new importer needs the new game.
- `bake_record.py` `problems` and `check` read both as the game does, so that the two
  validators run one set of vectors. No importer path validates the record of an older
  generation: `executor.py` calls a module's `validate` only on the outputs of the node it
  has just built, and `verify`, `prune` and a no-op import never open the record.

**The visibility sidecar.** `<id>.mapvis` is a Tech 3 BSP container (`IBSP`, version 46,
seventeen directory rows) that holds only the six lumps the game's visibility reader uses
(planes 2, nodes 3, leafs 4, leaf-faces 5, models 7, visdata 16), each byte for byte from
the map's BSP and 4-aligned; every other lump has length 0. `modules/maps/vis_sidecar.py`
writes it in the `visibility` step of the set, from the staged BSP the manifest hashes;
`scripts/adapters/maps/map_visibility.gd` `parse` reads it unchanged, and
`scripts/adapters/maps/map_vis_source.gd` gives a caller the hull of the `.bsp` in a
checkout and of the sidecar in an installed store. 67 KB to 2.3 MB a map, 36.3 MB for the
39 maps. A map compiled without visibility data still gets a file (`has_vis()` false).

Two validators, one set of vectors: `modules/maps/bake_record.py` (`check`, `problems`,
`required_paths`, `bake_sources_digest`, `table_digest`; pure, no import of `map_set` or
`staging`) and `scripts/domain/content/map_bake_record.gd` (`from_dictionary`,
`required_paths`, `compatibility`). `tests/content_importer/vectors/map_bake_record/` holds
`valid_<label>.json` (a record), `invalid_<reason>_<label>.json` (`{"expect_reason",
"expect_path", "document"}`: the reason AND the JSON pointer of the first failure are
pinned) and `compat_<label>.json` (`{"record", "expected", "differences"}`).
`vectors/make_map_bake_record_vectors.py` writes them, deterministically. Both languages
run every vector.

| Field | Value | Game |
| --- | --- | --- |
| `schema` | `"sg.maps.bake_record/2"` (written), or `"sg.maps.bake_record/1"` (still read) | |
| `bundle_schema` | integer >= 1: the bundle format of every `.mapbundle` | compared |
| `godot` | non-empty string: the engine version string the bundles carry | compared |
| `physics` | non-empty string: the physics engine the bundles carry | compared |
| `tool_commit` | 40 lower-case hex: the pin of the vendored reader | compared |
| `pipeline_sha256` | `hex64`: the bundles' own pipeline digest | provenance |
| `bake_sources` | non-empty list of `{path, sha256}`; `path` starts `res://`; sorted by path, no path twice | provenance |
| `bake_sources_sha256` | `hex64`, the digest of the rows (below) | provenance |
| `movement_cfg_sha256` | `hex64`: `config/movement.cfg` | compared |
| `kit_identity` | `hex64`: the deterministic identity of the kit that baked | provenance |
| `lightgrid` | `{magic, version}`: four ASCII upper-case letters, an integer >= 1 | compared |
| `navgraph` | `{schema, builder_version, builder_digest}`: integers >= 1, a `hex64` | the two integers compared; the digest provenance |
| `sharing` | `{enabled: bool, keys: integer >= 0}` | provenance |
| `store` | `{files, bytes}`: integers >= 0, the shared texture store | provenance |
| `pack` | `{entries: integer >= 1, table_sha256: hex64}` | provenance |
| `manifest` | `{path, size, sha256}`: `path` is exactly `res://assets/_restricted_derivatives/reference_maps/manifest.json`, `size` >= 1 | provenance |
| `code_dependencies` | list of strings, sorted, no string twice (may be empty) | provenance |
| `maps` | non-empty list sorted by `id`, no id twice (below) | the ids; the rest provenance |

A map is `{id, bsp_sha256, tex_sha256, profiles, bundles, spawns, files}`:

- `id` matches `^[a-z0-9_]+$` (a trailing newline does not match); `bsp_sha256` and
  `tex_sha256` are `hex64`; `spawns` is an integer >= 0; `profiles` is exactly
  `["collision", "play"]` (`out_of_range` otherwise).
- `bundles` has exactly the keys `collision` and `play`, each `{payload_bytes: integer >= 1,
  payload_sha256: hex64, shared_textures, embedded_textures, layered_uniforms_preserved:
  integers >= 0}`. These are the header values `map_bundle_format.gd` `_bake_packed`
  writes: the size and SHA-256 of the `.scene.res` file and three counts.
  Since 2026-10-10 `layered_uniforms_preserved` counts frame stacks whose frames are
  really stored (66 over the 29 maps that have a flame surface, `dm_xmas` among them): a
  bake that cannot get a frame writes no bundle, and a load refuses a bundle with a
  missing frame by name (`mapbundle_layered_frames_*`) rather than draw the map without
  its fire.
- `files` is a list of `{path, size: integer >= 1, sha256: hex64}` sorted by path, no path
  twice, each `path` starting `res://`, and its paths are EXACTLY the seven of the map
  (`required_paths(id)`, in this order), under `res://assets/_restricted_derivatives/`:
  `map_bundles/<id>.collision.mapbundle`, `map_bundles/<id>.collision.scene.res`,
  `map_bundles/<id>.lightgrid`, `map_bundles/<id>.mapvis`,
  `map_bundles/<id>.play.mapbundle`, `map_bundles/<id>.play.scene.res` and
  `map_navigation/<id>.navgraph`. Under `/1` they are exactly the six without the
  `.mapvis` (`required_paths(id, "sg.maps.bake_record/1")`).

All integers are JSON integers from 0 or 1 up to 2^53 - 1. Python refuses `2.0` as
`wrong_type`; GDScript reads every JSON number as a float and so accepts an integral one
(as the registration reader does), which is why the shared vectors pin only fractions
(`1.5`), strings and booleans. A bool is never an integer, nor an integer a bool.

**Cross-field rules.** `pack.entries` equals `7 * len(maps) + store.files + 1` (the seven
files of each map, the store textures, the manifest); under `/1`, `6 * len(maps) +
store.files + 1`. Each bundle's `payload_bytes` equals
the `size`, and its `payload_sha256` the `sha256`, of the `.<profile>.scene.res` row of
that map. `bake_sources_sha256` is the SHA-256 (hex) of the UTF-8 text
`"\n".join(sorted(lines))`, one line `<path>:<sha256>` for each row of `bake_sources`, the
LINES sorted as strings (not the rows by path: `res://a.b:...` sorts before `res://a:...`),
no newline after the last: the digest `map_set._digest_lines` computes.
`pack.table_sha256` is the SHA-256 (hex) of the UTF-8 text of one line
`<path>:<size>:<md5 hex>\n` for each entry of the pack's file table, the lines sorted as
strings and every line, the last too, ending in a newline (`bake_record.table_digest`; the
md5 is the one the table stores, so the pack is read without mounting it).

**Reasons and the order of the first failure.** The record-level reasons of section 2
(`unsupported_schema`, `missing_field`, `unknown_field`, `wrong_type`, `pattern_mismatch`,
`out_of_range`, `not_sorted`, `duplicate_entry`) and three that the cross-field rules need:

| Reason | Where |
| --- | --- |
| `map_file_set_invalid` | `/maps/<i>/files`: the paths are not exactly the seven of the map (the six under `/1`) |
| `digest_mismatch` | `/bake_sources_sha256`, or `/maps/<i>/bundles/<profile>/payload_sha256` differing from the scene row |
| `count_mismatch` | `/pack/entries`, or `/maps/<i>/bundles/<profile>/payload_bytes` differing from the scene row |

Both validators report the first of: the document is an object, then `schema`
(`missing_field`, `wrong_type`, `unsupported_schema` at `/schema`); then the structure,
depth first in the order of the table above (per object the missing fields in table order,
then the unknown ones in ascending order, then each field in table order, descending into
it first; per field `wrong_type` before `pattern_mismatch` or `out_of_range`, an empty
`bake_sources` or `maps` being `out_of_range` at the list); then the cross-field rules:
the order of `bake_sources`, of `code_dependencies` and of `maps`; then for each map in
turn the order of its `files`, its file set, and for `collision` then `play` its
`payload_bytes` and then its `payload_sha256`; then `bake_sources_sha256`; then
`pack.entries`. An order check reports `not_sorted` for a descent and `duplicate_entry` for
a repeat, at the index of the second item.

**What the game compares.** `MapBakeRecord.compatibility(record, expected)` takes a valid
record and the game's own values and returns one `{"field", "baked", "game"}` for each
difference, in a fixed order, and nothing when all agree. `expected` carries every one of
`bundle_schema` (`MapBundleFormat.SCHEMA_VERSION`), `godot` and `physics` (the running
engine), `tool_commit` (`MapArena.EXPECTED_TOOL_COMMIT`), `movement_cfg_sha256`,
`lightgrid_magic` and `lightgrid_version` (`MapLightGrid.SIDECAR_MAGIC`,
`SIDECAR_VERSION`), `navgraph_schema` (`NavgraphNavigation.SCHEMA_VERSION`) and
`navgraph_builder_versions` (an array of integers, `SUPPORTED_BUILDER_VERSIONS`: the
record's `navgraph.builder_version` must be IN it), compared in that order. A key of
`expected` that is missing or of the wrong type is itself a difference, with `field`
`expected.<key>`: a caller that forgot a constant never looks like agreement. The function
reads no game class; the caller fills `expected`.

The rest is **provenance only**: recorded so that a refusal can say what differs and a
human can audit a bake, and not compared by the game. A build cannot recompute
`pipeline_sha256` or the `bake_sources` hashes (a script is compiled in an export). The
`files` hashes serve the importer's own `validate` and the checks the game makes after it
has mounted the pack (a file that another pack shadowed has another hash); the record's
validator compares none of them with a file, and the bundle loader already checks each
`.scene.res` against its header's `payload_sha256`. That the files of each map exist
after the mount belongs to the code that mounts the pack, not to this record.

### How the map set is built (`modules/maps/map_set.py`)

`build_map_set` runs twelve steps in this order, and a failed step stops the set with
`<step>:<first failure>`:

1. `stage`: the root, from the original archives, always WITH the dependency subtrees
   (the function has no argument to skip them).
2. `survey`, `collision`, `play`, `light_grid`: the texture survey, the two bakes of each
   map, the light grids. Then `visibility`: the `<id>.mapvis` sidecar of each map, beside
   its light grid, copied in the importer's own process from the staged BSP (no child;
   a source that cannot be read is `visibility:<map>:<reason>`).
3. `navigation`: one graph per map (`nav_pipeline.build_graphs`: trace, the engine check
   in the template, prune), written where the game reads it. A graph's failure is
   `navigation:<map>:<step>:<reason>`.
4. `pack`: `mapdata.pck`, holding the manifest, both bundles and scenes of each map, the
   light grids, the visibility sidecars, one `map_navigation/<id>.navgraph` per map and
   the shared textures. A map without its `.mapvis` fails the pack by the path's name, as
   one without its light grid does.
5. `verify`: the pack read back without mounting it; exactly the expected files, by size,
   md5 and SHA-256.
6. `spawn_survey`: a consumer root (no `editor` feature, no lane file) mounts the pack and
   loads every map in the collision profile, with no record. It gives the spawn counts the
   record needs and the game's own read of each graph (`navgraph=ok`).
7. `record`: `bake_record.json`, held to `bake_record.check_written` before it is written.
8. `load`: the consumer root mounts the pack again and runs the three checks of a game
   start on the record just written (`MapPackChecks.read_record`, `probe`, `compatible`
   against `map_game_format.gd`), then loads every map in both profiles. A check that
   fails is `record:<the game's reason>`; a spawn count that differs from the record is
   `<map>.collision:spawns_differ_from_record:<got>/<recorded>`.

A step after the pack that fails moves the pack (and the record, once written) to
`rejected/`: `out/maps/` holds a pack only when every step passed.

Measured, one run of all 39 maps with real graphs (the worker's run, not rerun): 1956 s in
total, of which navigation 1226 s, play bakes 299 s, survey 229 s, collision bakes 140 s,
the final load 30 s and the spawn survey 17 s. The pack is 629,398,596 bytes in 1362
entries (6 × 39, 1127 shared textures, the manifest). All 39 graphs equal the developer
lane's after the clock fields of the header.

Measured, the first full import by a package (2026-10-10, one run, a client profile, all
five modules, a warm operating-system cache): 2105 s, of which the `maps` node 2018 s
(navigation 1267 s, play bakes 308 s, survey 233 s, collision bakes 146 s) and `models`
62 s; `images`, `audio` and `actor_facts` together under 6 s. The same pack size and
entry count. The generation holds 2707 files and 2746 assets; the store is 1.17 GB on
disk (2.43 GB when a hard link is counted once per name). `verify` took 2.8 s with no
finding, a second import 10.1 s with no builder started and the same generation id. The
deepest path of the map work was 164 characters at a store root of 62.

Not checked by the game's `probe`: `pack.table_sha256` (the importer's `validate` checks
it).

### The map toolchain a package carries

A packaging option and the code that finds what it shipped; the `maps` module uses both.

- **What ships.** `build_package.py --map-kit-editor <Godot editor exe>` (only with
  `--godot-exe` and `--worker-pack`, else `maps_kit_requires_template`) builds the
  map-worker kit from the repository into `runtime/maps/kit/` (about 125 files and
  1.6 MB). The kit holds no engine: the engine that runs it is the release template the
  package already ships, `runtime/godot/sg-content-worker.exe`. The vendored BSP parser
  (`app/content_importer/modules/maps/vendor/tech3bsp/`, every file) and its MIT licence
  (`licenses/TECH3BSP-LICENSE.txt`) ship in every package, kit or not. A package that
  ships the engine (`--godot-exe`) also carries the engine's two notices,
  `licenses/GODOT-LICENSE.txt` and `licenses/GODOT-COPYRIGHT.txt`, copied from
  `tools/release/notices/`. Before it writes anything the build compares each notice's
  `Engine version:` header with that engine's own `--version` line and refuses on a
  difference (`godot_notices_engine_mismatch`; also `godot_notices_missing`,
  `godot_notices_unreadable`, `godot_notices_no_version_header`,
  `engine_version_unavailable`). The comparison sees the header, not the body.
- **One engine build.** The editor that builds the kit and the template must print the
  same `--version` line. The build compares the two lines before it writes anything and
  the kit's own `engine_editor` after (`maps_kit_engine_mismatch`).
- **The manifest's claim.** `manifest.json` carries `"maps_kit": {"included": false}`, or
  `{"included": true, "dir", "template", "engine_editor", "kit_identity", "files",
  "bytes"}`. Every kit file is also a row of the manifest, so `require_intact` holds the
  kit to its bytes at every command, as it does the template.
- **Finding it.** `modules/maps/toolchain.py`: `packaged(info)` returns None for a
  checkout or a package without a kit, and otherwise a `MapsToolchain(kit_dir,
  template_exe, editor_version, kit_identity, template_sha256)` after it has checked that
  the kit matches its own `kit.json`, serves the five entry points (`bake`, `light_grid`,
  `pack`, `load`, `nav_check`), and has the identity and the engine line the manifest
  claims. A package that claims a kit it does not have is a `ToolchainError` with a
  reason, never None: `package_manifest_unreadable`, `package_claim_invalid`,
  `package_kit_missing`, `package_template_missing`, `kit_unusable`,
  `kit_identity_refused`, `kit_identity_mismatch`, `kit_engine_mismatch`.
  `from_paths(kit_dir, template_exe)` is the same for a checkout (`template_missing`,
  `template_unreadable`).
- **What `template_sha256` is.** In a package it is the manifest's row for the template,
  not a measurement: `require_intact` has already hashed the file in the same command.
  `from_paths` measures it.
- **Proven from a package.** `packaging/prove_full_import.py` builds a package with the
  kit, runs the package's own `SmokinGunsContent.exe` on the original folder (`plan`,
  `import`, `verify`, a second `import`, `plan`), then runs the kit's `load` entry in the
  packaged template on the pack and record inside the installed generation, which it
  finds through `registration.json`. It stops at the first step that fails and writes
  `result.json`. It takes about 40 minutes and is run by hand.
- **Not verified.** A package built with `--without-openssl` and a kit. The server
  profile through that script. A clean machine.

## 14. The game on an installed store

**One selection per process.** The `ReleaseDataPack` autoload
(`scripts/adapters/release/release_data_pack.gd`) calls
`ContentBoot.select(OS.get_cmdline_user_args(), ContentRuntime.role_for(...),
ContentRuntime.describe())` once and hands the result to `ContentServices.install`.
It does so in `_init`, not `_ready`: in a `--script` run an autoload is constructed
before the script's `_initialize` but gets its `_ready` after it, and in the game the
main scene is constructed before any autoload's `_ready`. The selection needs nothing
the data packs carry, so it does not wait for them.

- `--content-store <absolute path>` or `--content-store=<path>` selects an installed
  store. Without it the rules in "How a start finds its store" below decide: an editor or
  `--script` run, or an exported build with a legacy pack beside it, runs on the
  development resolver, as every run did before; an exported build with none uses the
  default store. A named store is never replaced by another, and the default store never
  falls back to development.
- `--content-verify=fast|full` (or as two words). `fast`, the default, trusts a
  matching verified stamp (section 12). `full` hashes every file whatever the stamp
  says and writes the stamp again. Any other value, no value, or the argument given
  twice refuses the start with `invalid_content_verify`; it is checked even without a
  store, so a typing error is never ignored. There is no way to skip hashing without
  a matching stamp. The server child is given only `--content-store`, so it runs
  `fast` and finds the stamp its parent just wrote.
- `ContentRuntime.role_for`: `["server"]` when the user arguments carry
  `--dedicated-server` (`ServerProcess.BOOT_SERVER_FLAG`), otherwise
  `["client", "server"]`. The server console is a window that loads menu sounds and
  runs the server in its own process, so it has both. A server started by the
  developer launcher with `--scene` and no flag also has both.
- `ContentRuntime.describe` spells the engine exactly as the Godot worker records it
  in `native_format` (`workers/godot/worker_main.gd`, `_engine_block`):
  `Engine.get_version_info()["string"]` (`4.7.2-stable (official)`),
  `physics/3d/physics_engine` (`Jolt Physics`), `OS.get_name()` (`Windows`),
  `Engine.get_architecture_name()` (`x86_64`). The reader compares by exact text and
  nothing is normalised.
- `ContentServices` (`scripts/adapters/content/content_services.gd`) holds the result
  for the process: `install(chosen) -> bool` (a second call changes nothing),
  `is_selected()`, `resolver()` (never null), `mode()`, `store_root()` and `refusal()`.
  Every consumer asks
  `ContentServices.resolver()`; none builds a resolver or chooses a fallback.

**What a start prints and returns.**

- Installed: one line on stdout,
  `CONTENT_BOOT mode=installed generation=<64 hex> checked=<hashed|stamp> store=<path>`.
  `hashed`: every installed file was hashed at this start. `stamp`: a verified stamp
  let the start skip that. `store=` is last because the path may hold spaces. A start
  that hashed but could not leave a stamp adds one line on stderr,
  `CONTENT_BOOT_NOTE <why the next start will hash again>`.
- Development: nothing for an editor or `--script` run. It is every ordinary run and many
  suites read stdout. An exported build that runs on its legacy packs prints
  `CONTENT_BOOT mode=development route=legacy_packs`.
- Refused: one line on stderr, `CONTENT_BOOT_REFUSED reason=<code> detail=<text>`
  (the reader's own reason: `selection_missing`, `file_hash_mismatch`,
  `invalid_request`, ...), and the process exits with 5
  (`ReleaseDataPack.EXIT_CONTENT_REFUSED`). The engine still runs the rest of that
  frame after a quit request, so during it `ContentServices.resolver()` is a resolver
  that refuses every lookup; nothing is read, no pack is mounted and the asset audit
  is not started. The autoload asks for the quit again in `_ready` and sets the exit
  code again when the tree is torn down, so a script's own `quit(0)` cannot turn a
  refused start into a success.

**How a start finds its store.** `ContentBoot.select` stays pure: the facts
come in as a dictionary (`exported`, `legacy_packs`, `default_store`) that
`ReleaseDataPack._start_facts` gathers; only that autoload asks the engine
(`OS.has_feature("editor")`, a file test for `Content.pck` and `MapData.pck` beside the
executable, `ContentSetupPaths.default_store(OS.get_cache_dir())`). The rules apply in
this order and the first that holds decides.

1. `--content-setup`: setup mode, as above.
2. `--content-store=<path>`: that store, or `CONTENT_BOOT_REFUSED` and exit 5. It is
   never replaced by another store and never turned into setup.
3. No store argument and an editor or `--script` run: development, nothing printed.
4. No store argument, an exported build and a legacy pack beside the executable:
   development, printing `CONTENT_BOOT mode=development route=legacy_packs`. The default
   store is not looked at.
4b. No store argument, an exported build, no legacy pack and
   a `content` folder (or file) beside the executable: that store, opened like an explicit
   one and printed with `route=beside_store` and a `CONTENT_STORE_CHOSEN` line naming it and
   any default store it left aside; when it does not open, `CONTENT_BOOT_REFUSED` and exit 5
   for every role, naming the folder, never the default store or the setup.
5. No store argument, an exported build and no legacy pack: the default store
   (`<local data folder>/SmokinGunsGodot/content`).
   - It opens: mode installed, printing `CONTENT_BOOT mode=installed generation=<id>
     checked=<hashed|stamp> route=default_store store=<path>`. The maps are mounted and
     checked as for an explicit store, and `ContentServices.store_root()` answers the
     default store.
   - It does not open (no folder, no active generation, a refusal of the reader, a
     refusal of the map checks) and the process has a screen: setup mode. stdout gets
     `CONTENT_BOOT mode=setup route=default_store reason=<reason>`, where the reason is
     `content_absent` for a missing folder or a missing active generation and the
     reader's or the map check's own reason otherwise. The host prints `CONTENT_SETUP_SHOWN
     because=<reason> store=<store>` and the screen says one sentence before its first
     message. Nothing is deleted or repaired.
   - It does not open and the process is a dedicated server: `CONTENT_BOOT_REFUSED`, exit
     5, the detail naming the importer command and the expected store path.
   - The local data folder is unknown: `CONTENT_BOOT_REFUSED reason=invalid_request`, the
     detail saying to pass `--content-store`.

Rule 5 never falls back to development. The map checks run on the opened resolver before
`ContentServices.install`, so a refusal of them reaches the setup with nothing installed:
the refused resolver is dropped, which frees its generation lease, and no selection
records it. The engine cannot unmount a pack, so a pack mounted before such a refusal
stays mounted in that process; the setup mode reads no asset from it.

**The server child.** `ServerProcess.arguments(config, project_path, content_store)`
puts `--content-store=<path>` on the dedicated server's command line, after the boot
flag, exactly when the parent runs on an installed store (`start` passes
`ContentServices.store_root()`). The child selects for itself, with the server role.
The server's own argument parsers ignore the word.

**Maps from the generation.**

- `resolver.map_set()` answers for the whole map product (section 13, "Contained
  assets"). The base, development and setup resolvers answer `{"ok": true, "installed":
  false}`. The installed resolver answers the same when the registration names no map
  pack, no map record and no map; otherwise `{"ok": true, "installed": true, "pack_path",
  "record_path", "map_ids"}` (absolute paths; the sorted ids of the maps this process's
  role can use), or a refusal: `map_set_invalid` when the pack or the record is missing,
  unavailable, of another kind or without exactly one output, when a second asset has
  their kind, when no asset is of kind `map`, or when a map is not named `map:<id>` or
  does not name exactly the pack's one output; `capability_mismatch` when the pack, the
  record or every map serves no capability of the role. An unavailable `map:<id>` beside
  an installed pack is allowed and is not listed. The game does not repeat the importer's
  rules that a map's capabilities and dependencies equal the pack's.
- `map_capabilities(map_id)` is the empty set, with a `map_not_installed` diagnostic, also
  when the asset's outputs are not exactly the pack's one output.
- An installed start whose generation has maps mounts the pack in the autoload's `_init`
  (a mount made in `_ready` is not seen by the main scene's `_init`), with `replace_files`
  false, and, once the checks of the mounted pack below have passed, prints `CONTENT_MAPS
  source=generation maps=<n> probed_files=<k> hashed_mb=<x.y> probe_ms=<t> pack=<absolute
  path>` on the line after `CONTENT_BOOT` (the path last: it may hold spaces; the three
  numbers are what those checks looked at and cost). A generation without maps prints
  `CONTENT_MAPS source=none`. A development or setup start prints neither.
- A legacy `MapData.pck` beside the executable is not mounted when the maps come from the
  generation (`RELEASE_DATA_PACK skipped MapData.pck (maps come from the content
  generation)`); `Content.pck` still is. When the generation has no maps the legacy pack
  is mounted as before: a transitional state, which `source=none` makes visible.
- A refused map set, a pack the engine will not mount (`map_pack_mount_failed`, the
  detail is the path) and an editor or `--script` run of a generation that has maps
  (`map_pack_unmountable_here`: loose lane files would win over the pack silently, and the
  mount would index the project) are content refusals like the ones above: the
  `CONTENT_BOOT_REFUSED` line, exit 5, no `CONTENT_BOOT` and no `CONTENT_MAPS` line, and
  `ContentServices.refuse(reason, detail)` leaves a resolver that refuses every lookup
  (it returns false and changes nothing when a refusal is already recorded).
- The mounted pack is not trusted on the registration's hash of the pack file alone.
  Right after the mount, still in the autoload's `_init`, these checks run in this order
  (`map_pack_checks.gd`); each is a content refusal like the ones above:
  1. The bake record named by `record_path` is read. `map_record_unreadable`: the file is
     missing, unreadable, not JSON or not a JSON object (the detail is `<path>: <why>`).
     `map_record_invalid`: `MapBakeRecord.from_dictionary` refuses it (the detail is
     `<reason> at <JSON pointer>`).
  2. The record holds every id of `map_ids`: `map_record_mismatch`. It may hold more maps:
     `map_ids` lists only the maps this process's role can use, and the files of the
     others are not looked at.
  3. The manifest and the files the record lists for each listed map (seven; six in a
     `/1` record) exist in the mounted file system:
     `map_pack_incomplete` (the first missing path and the count).
  4. The file each path reads is the recorded one: `map_pack_shadowed` (the detail is
     `<path> size recorded=<n> found=<n>` or `<path> sha256 recorded=<hex> found=<hex>`).
     With `replace_files` false the pack mounted first wins a shared path silently, and
     the game's own pack is mounted first. The size is compared for every file. The
     SHA-256 is taken only of the manifest and of the `.navgraph` files, so another file
     of the same size in place of one of the five other files of a map is NOT detected.
     Since `ff57a36d` the export preset keeps the manifest and the graphs out of the
     game's own pack, so today this check answers a regression of that preset or an
     older build.
  5. The record agrees with this build: `MapBakeRecord.compatibility` against
     `MapGameFormat.expected()` (the bundle schema, the engine version, the physics
     engine, the tool commit, the SHA-256 of `config/movement.cfg` as shipped, the light
     grid's magic and version, the navigation schema and the supported builder versions).
     `map_format_mismatch`: the detail lists every difference as `field=<name>
     baked=<value> game=<value>`, joined by `; `. `map_game_format.gd` references the map
     scripts, so the autoload `load`s it on this path only and never preloads it. A
     script that is missing or does not compile in the build (the engine's `load` returns
     an object for a script that failed to parse, so `can_instantiate()` is asked), or
     whose `expected()` does not answer a Dictionary, is refused with the same reason and
     a detail that says the format did not answer; it is never a comparison against
     nothing.

  Fail closed: an installed start whose map step comes back with neither a `CONTENT_MAPS`
  line nor a refusal, or with a refusal that names no reason, is refused as
  `map_checks_incomplete`. A refusal by 1 to 5 cannot unmount the pack: the main scene's `_init` may still read
  its files in the frame before the process exits 5. Measured on 2026-10-10 with a
  synthetic pack of 40 graphs: hashing 133.5 MiB took 0.56 to 0.70 s with a warm
  operating-system cache; a cold disk was not measured. On the store of the first full
  import (39 maps, 2026-10-10) the same hashing of 132.8 MiB took 0.53 to 0.55 s, and the
  whole start 2.2 s with a stamp and 4.9 s when every installed file is hashed.
  `tests/content_runtime/installed_maps_boot_test.gd` starts a copy of the release
  template on such a store with the real `map_game_format.gd` and its code closure of 76
  files packed (`map_pack_boot_test.gd` packs a stand-in): the script compiles and answers
  inside the build, its answer agrees with the importer's record, and one changed field
  of the record is refused as `map_format_mismatch`. The suite needs the store
  (`SG_REAL_CONTENT_STORE`) and is a counted skip without it. Not verified: an exported
  game, as opposed to a template with a small project, on an installed store.

**Asking quietly, and from threads.** `has_asset(id, kind)` and
`has_legacy_path(path, kind)` answer exactly what the matching resolve would answer at
that moment, through the same lookup, but record no diagnostic and issue no location.
They are for a consumer that probes (`.tga`, then `.jpg`) or decides what to draw by
whether a file exists; the diagnostics list is capped at 64 and is for refusals nobody
expected. `refusal_for(id_or_legacy_path)` answers the latest recorded refusal of an
asset as `reason: detail` ("" when none is kept), for the message a consumer prints when
the store lacks it. One resolver may be called from worker threads and the main thread at once:
a single lock in the base class guards its tables, and `read_bytes` reads the file
outside it.

**Listing a folder.** `list_legacy_folder(folder, kind) ->
PackedStringArray` answers the legacy `res://assets/...` paths of the assets of kind `kind`
that lie directly in the legacy folder `folder` (not in its subfolders), or an empty array.
It exists because a reader that enumerates a folder of the checkout (the sky's
`scripts/*.shader`) has nothing to enumerate in a game without the lanes. The hook a
resolver overrides is `_list_folder(folder, kind)`; the public call takes the lock.

- *What it lists.* Only a path that `resolve_legacy_path(path, kind)` resolves at that
  moment: an asset the store does not hold, one of another kind, one this process's role
  may not use (`capability_mismatch`), an unavailable one and one with other than one
  output are not listed. The paths are spelled as the resolver spells them: the installed
  resolver's are the alias table's own, lowercase after the lane prefix; a development
  resolver's keep the case the disk gives the file name (the folder's own components are
  found without regard to case, as the lookups find them), and two files that differ only
  by case are both listed. A folder spelled in another case, with a trailing slash or
  under the derivatives root for `asset_catalogue/textures` (the table gives those to the
  upstream root) asks the same question as its canonical spelling. The `maps` lane has no
  legacy path and is in no folder.
- *Order.* One total order that depends on the names only, not on the file system or the
  registration: the path with its ASCII letters lowercased first, ties (case-only
  differences) by the exact characters (`_sort_listing` of the base class, used by both
  resolvers). So `weapon_fx.shader` comes before `weapons.shader` (`_` is below the
  letters), although an NTFS directory listing gives the reverse.
- *Quiet.* Like `has_asset`: an unknown, empty or out-of-table folder, an unknown kind or
  a folder with nothing in it answers empty and records no diagnostic and issues no
  location. The base class (no selection) and the setup resolver list nothing.
- *Where it reads.* The installed resolver answers from the registration's asset ids
  turned into legacy paths by the alias table (`ContentAliases.legacy_path`, checked to
  turn back into the same id), never by listing a directory of the store. The development
  resolver lists the real folder (through its cached directory listings) and takes only
  names whose kind (`ContentAliases.kind_for_asset_id`) is the kind asked and that its own
  lookup finds.
- *Cost.* The installed resolver compares the prefix of every asset id once for a
  (folder, kind) it has not been asked before, and keeps the answer for the life of the
  resolver (the registration cannot change under a lease; at most 256 answers are kept).
  On the store of the first full import (2746 assets) the first call, for `sg_pak0/scripts`
  (22 scripts), took 3.0 to 4.4 ms in the release template (two runs) and about 3.5 ms in the editor; a
  repeat is a dictionary read of tens of microseconds. The development resolver adds
  nothing to the directory listings it already caches.

**The material bridge of an installed game.**
`MapDressing.material_bridge()` (the script a bundle load builds the sky's resolver and the
bundle reader's `resolver` from) answers `installed_map_materials.gd` exactly when
`ContentServices.mode()` is `installed`, and `map_materials.gd` itself, the same script
object as before, in every other case: development, setup, and a process with no
selection at all (the importer's map worker runs this code in a project without the
autoload; `mode()` is "" there and reports nothing, where `ContentServices.resolver()`
would print an error). The subclass serves one root, `MapMaterials.PAK_ROOT`
(`res://assets/_restricted_upstream/sg_pak0`), from the resolver, through the three seams
the base class has for it: the shader scripts are
`list_legacy_folder(PAK_ROOT/scripts, "shader_script")` read with `read_bytes` and parsed
by the base class's own parser, and an image is the `file_path` of the location of
`PAK_ROOT/<relative>.<ext>` (asked first with `has_legacy_path`, so the probe `.tga`, then
`.jpg` records nothing), which the base class's own `Image.load_from_file` then reads. Every
other root keeps the base behaviour. The base class is a bake source and was not edited.
One difference is deliberate: the base reads `scripts/` in directory order, where a later
definition of a name wins; the subclass reads the sorted listing. In the 22 `sg_pak0`
scripts no shader name is defined in more than one file (the one repeated "name", `map`,
is a parsing artifact of three files and the last of them wins in both orders), so both
orders pick the same definition for every name. In a build, the sky of `dm_canyon`,
`br_newtown` and `dm_station`, loaded by the real arena from the maps pack, has its
shader, its six faces and its cloud stages with no private asset folder in the project
(`tests/content_runtime/installed_maps_boot_test.gd`; without the bridge every
one prints `map_sky_shader_missing`). `map_dressing.gd` and `content_resolver.gd` are in
the map-worker kit's code closure, so the kit identity of the next package changes.

**Consumers that use the resolver today.**

| Consumer | Development | Installed |
| --- | --- | --- |
| `private_weapon_audio.gd` | source WAV verified through the resolver against its pinned SHA-256; plays the verified WAV in every mode (the OGG derivative is the fallback outside installed mode) | same verification; plays the verified WAV, decoded by `AudioStreamWAV.load_from_buffer`; derivative fields are not read |
| `playtest_weapon_audio.gd` | needs the derivative manifest, as before | configures every row of `private_sound_sources.json`; no manifest |
| `private_music_audio.gd` | `music_audio/<name>.ogg`, as before | `pkg:smokinguns/sg_pak0.pk3::music/<name>.wav`; when a match sting starts the following track is decoded too, so the hand-over mid-match reads nothing |
| `hit_model_loader.gd` (`shared()`, `load_from(DEFAULT_ROOT)`) | the three `.hit` lane files; a miss is one warning and box hits, as before | the store's copies; a miss is a `push_error` naming the file and the resolver's reason, then box hits |
| `animation_config_loader.gd` (`load_file` of a lane path) | the lane's `animation.cfg`; a miss is silent, as before | the store's copy; a miss is a `push_error` |
| `glb_scene_cache.gd`, `registered_weapon_model.gd`, `breakable_debris.gd`, through `content_catalogue.gd` | the catalogue index and GLBs of the lane; cache valid while the file's modified time holds | the store's index and GLBs; cache keyed on generation and asset id; a file the index names and the store lacks is a `push_error`, once |
| `kill_feed.gd`, `weapon_inventory_hud.gd`, `pickup_notice.gd`, `original_hud.gd`, `match_hud.gd`, `scope_overlay.gd`, `buy_menu.gd`, `gun_smoke.gd`, `muzzle_flash.gd`, `gatling_muzzle.gd`, `missile_blast_effects.gd`, `molotov_fire_view.gd`, `molotov_materials.gd`, `weapon_impact_view.gd`, through `content_image.gd` | the lane image, decoded from bytes; silent on a miss, as before | the store's image; a miss on a named image is a `push_error`, once; optional art (the HUD's medal skin and escape arrows) is quiet |
| `quake_bitmap_font.gd` | the lane's font table (`font_table`) and its atlas through `content_image.gd`; null and the engine font on a miss, as before | the store's copies; a missing table is a `push_error`, once per size; a process of the server role is refused client art by design (`capability_mismatch`) and logs nothing |
| `loading_screen.gd` | a lane picture through `content_image.gd`; when the resolver has nothing, the import cache, as before | the store's picture, and nothing else; the two backgrounds are named once when missing, a levelshot never |

A loader given a directory or file of its own (a suite's fixture, `user://`, an
absolute path) reads it raw and never asks the resolver.

`content_catalogue.gd` is the one reader of the model catalogue. It resolves on the
main thread only and refuses a call from another thread by name; the scene cache hands
its worker plain file paths. The debris loader no longer lists a directory: it asks the
index for each gib by source id. All 193 exported models and the 32 debris meshes
build the same scene from the real store as from the lanes (vertices, animation
tracks and decoded pixels compared).

`content_image.gd` is the one image loader: `has_image` and `first_existing` (quiet),
`load_image` (a new `Image`), `load_texture` (one cached `ImageTexture` per asset, no
mipmaps, main thread). It decodes from bytes and chooses the decoder by the file's
first bytes. A consumer that used an imported texture passes `fix_alpha_border`: the
importer ran `Image.fix_alpha_edges()` on this art, and without it 23 of the 24 images
checked differ from the imported pixels. Every consumer shows exactly the pixels it
showed before, on the lanes and on the real store (hashes captured through the old
routes: the three first consumers, 66 HUD images, 110 effect reads, 3 fonts and 39
loading-screen pictures).

The texture cache is for small fixed sets (icons, HUD art, effect sprites). A consumer
that shows one of many large pictures takes `load_image` and makes its own texture, so
the picture is freed when it is dropped: the loading screen does this for levelshots
(about 100 MB decoded over all maps) and keeps only its two backgrounds in the cache.
A 3D material that wants mipmaps does the same and generates them (the impact marks).

A looping voice gets `StreamLoop.looping_copy(stream)`
(`scripts/presentation/audio/stream_loop.gd`): a duplicate that loops over its whole
length, by loop mode for a WAV and by `loop` for an OGG. The converters pass no gain,
rate or channel option to the encoder, so the WAV is the same sound as the OGG before
lossy encoding; all 91 weapon sounds and all 12 music tracks have the same rate,
channel count and length either way (measured against the developer lanes).

**Character and held-weapon parts** (`scripts/presentation/characters/character_glb_part.gd`,
since a refactor took it out of the map bundle key's closure). The
manifest and the GLB index come from `content_catalogue.gd`, read once per resolver
and no longer once per part; the GLB from `glb_for_record`; the MD3 tag payload from
the resolver as a `model_payload` asset; a skin texture from `content_image.gd`
(`load_image`, no alpha-border fix: it was a path read). A catalogue file a caller
names instead of the default for that role is read from disk in development and is
absent on an installed store. The tag-frame cache is keyed by the source hash, which
does not identify the bytes a store holds, so it is dropped when the resolver changes
(`ContentCatalogue.epoch()`). A payload the store lacks is one `push_error`
`CHARACTER_PART <asset id> (model_payload) ...` per asset and resolver. The 95 asks
the game can make (72 player parts over six skins, 15 held models, 8 refusals) give
the same geometry, tag poses, texture pixels and status as the old path reads, from
the lanes and from the real store (`tests/content_runtime/character_part_content_test.gd`).

**The sound bank** (`scripts/presentation/audio/private_sound_bank.gd` and its eight
banks: footsteps, pickups, deaths, map speakers, breakables, water, centre print,
molotov). `_prepare` asks the resolver for the legacy path a key names
(`sound_wav`), verifies the bytes against the expected SHA-256 and decodes the WAV
from memory; a path the resolver does not give is `missing_private_source`, as a
missing lane file was. The bank says nothing more on a miss: the resolver's
diagnostics hold the reason, and a dedicated server, which is refused client sounds,
stays quiet. The file is inside the map bundle key's closure, so the six scripts of
the resolver chain it preloads are named in `tools/maps/map_bundle_format.gd`
`BAKE_EXCLUDED` (they decide only where a speaker's WAV is read from, on both load
paths, after the bundle is adopted). That file is itself a bake source: a change to
it moves the key of every baked map and requires a full re-bake.

**The hit feedback and the menu sounds**, the last two WAV readers outside the sound
bank. `scripts/presentation/match/actor_hit_feedback.gd` (five verified PCM
WAVs) does what the sound bank does: the bytes of the legacy path its table names
(`sound_wav`), verified against the table's SHA-256 and decoded from memory; a path
the resolver does not give is `private_file_missing`, as a missing lane file was.
`scripts/presentation/menu/menu_audio.gd` (the click and focus sounds a skin names)
decides by the alias table: a path under a lane is looked for with the resolver's
quiet query (`has_legacy_path`, which records nothing) and decoded from the bytes
the resolver gives; any other path (a test's own file, `user://`) is read as itself,
as before, and the resolver is not asked. A sound that is not there is null, listed
once in `missing`, and nothing is printed. Neither file is inside the map bundle
key's closure.

**The pickup models of a map.** `map_items.gd`
(`catalogue_index`, `load_payload`) reads the model catalogue through
`content_catalogue.gd`'s manifest and the resolver's `model_payload` assets when the
process has a content selection, and the lane files raw when it has none (the importer's
map worker, whose kit holds this file) or when a caller names a file of its own.
`payload_refusal(path)` gives the resolver's reason for a payload an installed store did
not serve, and `--asset-audit` appends it to its `item_model` event. Only the capture
tool (`map_capture_driver.gd`) and the asset audit reach this file: a live match draws
its pickups from the catalogue's GLBs (`world_item_view.gd`, `registered_weapon_model.gd`).

**The map picker's names and pictures.**
`scripts/adapters/maps/map_catalogue_source.gd` reads two folders: the `maps/*.cfg`
info files (long name, author, description) and the levelshots. In an installed
process, for its default roots, the info files are `list_legacy_folder(<root>, "text")`,
the names ending `.cfg`, each resolved and read with `read_bytes` and decoded as UTF-8;
the listing is sorted, and a later file wins for a map two files name, as before. A
picture exists when the quiet `has_legacy_path(<path>, "image")` says so, and
`levelshot_path` stays the legacy path, which every consumer loads through the
resolver. A caller that hands `build` its own `cfg_roots` or `levelshot_roots` keeps
the raw folder reads for that input, and a development process or one with no
selection reads as before. `dm_xmas_source/maps` has no alias lane and lists nothing.
A dedicated server gets the names and no picture, without a diagnostic (it is refused
client images, and the server-config rows carry no picture). A store with no info
files gives a menu of bare ids, which is silent by itself, so the first shared
catalogue of an installed process prints one line:
`MAP_CATALOGUE_INFO source=store cfg_files=<n> named=<n> of <maps> levelshots=<n> of <maps>`
(on a dedicated server `levelshots=0` is the rule above, not a fault). Measured on a
store that holds the info files: 5 files, 36 of 39 maps named, 39
of 39 pictures; the three maps of the fan pack have no name because only
`sg_pak0/maps/*.cfg` is installed. The file is not inside the map bundle key's closure.

**What the picker lists.** The three box worlds (`covered`, `open`,
`western`), which are built from code and need nothing from the store, and then exactly
the maps of the manifest in the mounted map pack. So an installed game on a store of 39
maps logs `MAP_CATALOGUE playable=42 of 42 boxes=3`, while `MAP_CATALOGUE_INFO ... of
<maps>` counts the 39. A map is playable only when its manifest row is available, both of
its bundles exist and its mode is implemented, and the manifest and bundles come from the
store's map pack, so that cannot be true for a map the store does not hold. Such a map has
no row, and a server asked for one exits 1 with `invalid_fixture`.

**An audit that cannot run, and a refused start.** A process started with
`--asset-audit` that cannot audit prints one line `ASSET_AUDIT_FAILED <reason>` on stderr,
writes the `--audit-out` file (when one is named) in the shape of an audit that found
nothing to audit (empty `maps`, a top-level `error` equal to the line's text), and ends at
once. A process that is showing the content setup (`--content-setup`, or the game's own
choice of the setup, whose reason is then in the text as `because=<reason>`) exits 3. A
process whose content start was refused keeps its own exit code 5 and its
`CONTENT_BOOT_REFUSED` line; it audits no map and prints and writes the failure as well.
A refused start builds nothing of the game: no `SPAWN_FILTER`,
`LOCAL_MATCH_APP_READY` or `MAP_CATALOGUE` line follows `CONTENT_BOOT_REFUSED`, where all
three used to be printed in the frame before the exit.

**Not through the resolver yet.**

- `map_materials.gd` reads a map's own roots raw (the bundle path hands it none in a
  build). Its `PAK_ROOT`, and so the sky, is served from the resolver in an installed
  game by `installed_map_materials.gd` (above); `map_sky.gd` reads through that bridge.
  The store does not carry the data read by `menu_skin_source.gd`.
- Maps: plan 13.7.

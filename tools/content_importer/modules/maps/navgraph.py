"""The Python half of the navigation-graph build (plan 13.12 "Navigation graphs (slice 4)", I06 slice 4a).

A map's navigation graph is four steps (`planning/research/20261009-i06-navgraph-pipeline-trace.md` section 1):
a spacing probe, the trace, an engine check (Godot) and a prune. This module runs the two Python steps that are
not the probe: **the trace** (`build_navgraph.py`) and **the prune** (`prune_navgraph.py`). The probe is not run
at all: it reads the wall clock and chose a coarser step for 14 of 40 maps on a busy machine (trace section 3),
so the spacing is a pinned input, `recipes/navgraph_spacing.json`, one row per V1 map and BSP hash. The engine
check is Godot and belongs to a later slice.

**The tools travel as five files.** `build_navgraph.py`, `navgraph_spacing.py`, `prune_navgraph.py`,
`bsp_trace.py` and `audit_map_inventory.py` are developer tools of the checkout (`tools/maps`,
`tools/reference_validation`); a package has no `tools/`. `stage_tools` copies the five byte for byte into ONE flat
folder, and every child runs from that folder: the tools find each other beside themselves (their own folder is first
on `sys.path`, which a `-I` child needs), and read the movement numbers from the file named by the environment
variable `SG_NAV_MOVEMENT_CONFIG` (`MOVEMENT_CONFIG_ENV`), the game's `config/movement.cfg` in a checkout.

**Nothing of the tool is imported here.** `build_navgraph` loads the movement configuration when it is imported, and
a second copy of the builder's parser would be a second place for the seven numbers to live (MOVE-ALIGN-001 S0-B);
so the numbers are read by a child that imports the builder (`movement_numbers`), and the traces and prunes are
children too, every one started by `coordinator.process.run_child` (the numbers child included, which writes its answer to
a file). This module is standard library plus `coordinator.process`, `coordinator.prune` (the removal of a private folder) and
`coordinator.parallel` (`run_traces` runs its jobs through `parallel.run_ordered`, the importer's one pool). Every child run takes the caller's
`cancel` (`process.Cancellation`): a cancelled run is `ok=False` with reason `cancelled`, and a run that is already cancelled starts no child.

**What a graph depends on** (trace section 6), i.e. what `trace_key` hashes for a raw graph: the BSP's bytes
(`bsp_sha256`); the seven movement numbers; `spacing`, `max_drop`, `allow_crouch`; the builder (its source, as
`builder_digest`, because `BUILDER_VERSION` stayed 1 across two incompatible generations); and the map id, which the
header carries and the conditional and door sections (added by the engine step) embed in their entity ids.

**Reproducible bytes.** Every trace runs with `--reproducible`, which leaves out the two wall-clock header values
(`stats.seconds_floor`, `stats.seconds_links`) and, outside the file, `build_seconds`; the prune adds no clock value.
The BSP file given to a trace must be named `<map id>.bsp`: its file name is written to the header (`bsp_name`).

**The movement path in a flat copy.** In the checkout layout the tools' default movement file is `<checkout>/config/movement.cfg`.
In a flat copy `REPOSITORY` is the folder's grandparent when one exists (the folder itself otherwise), so that default points
outside the copy and nothing the importer ships; every importer child therefore sets `SG_NAV_MOVEMENT_CONFIG` (which
`child_environment` does, and `run_prune` refuses to run without).

**A run's output is its own.** `run_trace` and `run_prune` remove any file already at `out_path` (and the prune's `report_path`)
before the child starts, and hold the written header against the request, so `ok` means this run wrote the graph asked for.
"""
from __future__ import annotations

import hashlib
import json
import math
import os
import re
import struct
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable, Mapping, Sequence

from content_importer.coordinator import parallel, process, prune
from content_importer.modules.maps import concurrency

__all__ = [
    "MOVEMENT_CONFIG_ENV",
    "NavgraphError",
    "PruneRun",
    "TOOL_FILES",
    "TraceRun",
    "builder_digest",
    "load_spacing_table",
    "movement_numbers",
    "pinned_spacing",
    "read_header",
    "run_prune",
    "run_trace",
    "run_traces",
    "size_gate",
    "stage_tools",
    "trace_key",
]

APP = Path(__file__).resolve().parents[3]  # `app/` in a package, `tools/` in a checkout
SPACING_RECIPE_PATH = APP / "content_importer" / "recipes" / "navgraph_spacing.json"
SPACING_SCHEMA = "sg.content.recipe.navgraph_spacing/1"

# The five files, repository-relative. Their file names are unique, which `stage_tools` relies on.
TOOL_FILES: tuple[str, ...] = (
    "tools/maps/build_navgraph.py",
    "tools/maps/navgraph_spacing.py",
    "tools/maps/prune_navgraph.py",
    "tools/reference_validation/bsp_trace.py",
    "tools/maps/audit_map_inventory.py",
)
BUILDER = "build_navgraph.py"
PRUNER = "prune_navgraph.py"

MOVEMENT_CONFIG_ENV = "SG_NAV_MOVEMENT_CONFIG"  # read by build_navgraph.py at import
PY_FLAGS = ("-I", "-B", "-X", "utf8")  # the flags the models module gives its Python children
DEFAULT_MAX_DROP = 4.0  # build_navgraph.py --max-drop default
TRACE_CHILD_PEAK_BYTES = 160 * 1024**2  # measured 2026-11-07: the largest working set of a python child (trace or prune) sampled every 0.15 s while build_graphs ran br_cobber, br_alamo_2, br_hangemhigh and dm_hangemhigh at 1, 2 and 4 side by side: 127-134 MB; rounded up

# tools/maps/build_all_navgraphs.ps1:102-104: a graph with fewer waypoints than this, or whose largest island is
# smaller than that, "is not a graph": the batch deletes the final file and records `withheld_too_small`.
MIN_WAYPOINTS = 64
MIN_LARGEST_ISLAND = 32

MAP_ID = re.compile(r"^[a-z0-9_]+$")
SHA256 = re.compile(r"^[0-9a-f]{64}$")
REMOVED_ENVIRONMENT_PREFIXES = ("PYTHON", "SMOKING_")  # removed from every child's environment


class NavgraphError(Exception):
    """A refusal of this module. `reason` is the short name a caller or a log can match on."""

    def __init__(self, reason: str, message: str = "") -> None:
        super().__init__(f"{reason}: {message}" if message else reason)
        self.reason = reason


# -- the tools ---------------------------------------------------------------------------------------------------


def _sha256_file(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def stage_tools(target_dir: str | os.PathLike[str], *, repo_root: str | os.PathLike[str]) -> dict[str, str]:
    """Copy the five tool files, byte for byte, into the one flat folder `target_dir`; `{file name: sha256}`.

    The folder must be absent or empty (`tool_dir_not_empty` otherwise); each file is created exclusively, so a file
    that is already there is never overwritten. A tool missing under `repo_root` is `tool_missing`.
    """
    target = Path(target_dir)
    root = Path(repo_root)
    sources = []
    for relative in TOOL_FILES:
        source = root / relative
        if not source.is_file():
            raise NavgraphError("tool_missing", f"{relative} is not under {root}")
        sources.append(source)
    if target.exists() and (not target.is_dir() or any(target.iterdir())):
        raise NavgraphError("tool_dir_not_empty", f"{target} is not an empty folder")
    target.mkdir(parents=True, exist_ok=True)
    staged: dict[str, str] = {}
    for source in sources:
        data = source.read_bytes()
        with open(target / source.name, "xb") as handle:
            handle.write(data)
        staged[source.name] = hashlib.sha256(data).hexdigest()
    return staged


def builder_digest(tool_dir: str | os.PathLike[str]) -> str:
    """sha256 over the sorted `name:sha256` lines (LF-ended) of the five tool files in `tool_dir`.

    It replaces `BUILDER_VERSION` (1 for two generations of graph in the developer lane) as the identity of the
    builder. Other files in the folder, such as `__pycache__`, are not part of it.
    """
    folder = Path(tool_dir)
    lines = []
    for name in sorted(Path(relative).name for relative in TOOL_FILES):
        path = folder / name
        if not path.is_file():
            raise NavgraphError("tool_missing", f"{name} is not in {folder}")
        lines.append(f"{name}:{_sha256_file(path)}\n")
    return hashlib.sha256("".join(lines).encode("ascii")).hexdigest()


def _default_tool_folders() -> list[Path]:
    """The checkout layout (`tools/maps`, `tools/reference_validation`), for a caller that staged nothing."""
    folders = [APP / "maps", APP / "reference_validation"]
    if not (folders[0] / BUILDER).is_file():
        raise NavgraphError("tool_dir_required", "no tool_dir given and this is not a checkout")
    return folders


def child_environment(movement_config: str | os.PathLike[str] | None = None) -> dict[str, str]:
    """The caller's environment minus every `PYTHON*` and `SMOKING_*` variable, plus the movement file's path.

    `process.child_environment` removes `PYTHON*`; `SMOKING_*` are the project's own switches (a map-bundle bake, the
    navgraph engine check's `SMOKING_NAV_DOORS`), none of which a trace may read. The inherited
    `SG_NAV_MOVEMENT_CONFIG` is dropped and replaced, never passed through.
    """
    env = process.child_environment()
    env = {key: value for key, value in env.items()
           if not key.upper().startswith(REMOVED_ENVIRONMENT_PREFIXES) and key != MOVEMENT_CONFIG_ENV}
    if movement_config is not None:
        env[MOVEMENT_CONFIG_ENV] = os.path.abspath(os.fspath(movement_config))
    return env


def default_python() -> Path:
    """The interpreter a child runs in: the private one of the package when this code runs from one, else
    `sys.executable` (the interpreter running the importer). The rule of `models_module.child_interpreter`."""
    from content_importer.coordinator import package

    info = package.locate_package(package.__file__)
    return info.interpreter if info.packaged else Path(sys.executable)


def _stderr_text(path: Path | None, limit: int = 4000) -> str:
    return process.tail_text(path, limit)


def _movement_reason(stderr: str) -> str:
    return "movement_config_refused" if "MovementConfigError" in stderr else "movement_numbers_failed"


def movement_numbers(config_path: str | os.PathLike[str], *, tool_dir: str | os.PathLike[str] | None = None,
                     python: str | os.PathLike[str] | None = None, timeout: float = 120.0,
                     work_dir: str | os.PathLike[str] | None = None, cancel: process.Cancellation | None = None) -> dict[str, float]:
    """The seven numbers the builder reads from the movement configuration at `config_path`.

    They are read by the builder itself: a child imports `build_navgraph` (from `tool_dir`, else from the checkout's
    `tools/maps` and `tools/reference_validation`) with `SG_NAV_MOVEMENT_CONFIG` set, and prints its `MOVEMENT` dict,
    the dict whose copy the graph's header carries. A missing or malformed file is `movement_config_refused`.

    The child is started by `process.run_child`, like every other child, and writes its output to files. With `work_dir` the
    files are `movement_numbers.out` and `movement_numbers.err` there: the folder is created when absent, a file of either
    name left by an earlier call is removed before the child starts (a file that cannot go is `stale_output_not_removable`),
    and both stay afterwards. Without it the files are in a private folder that is removed before the call returns, whatever
    its outcome. A child that outlives `timeout` is `movement_numbers_failed` naming the timeout; one stopped by `cancel` is
    `cancelled`.
    """
    if work_dir is not None:
        folder = Path(work_dir)
        try:
            folder.mkdir(parents=True, exist_ok=True)
        except OSError as error:
            raise NavgraphError("movement_numbers_failed", f"cannot create {folder}: {error}") from error
        return _movement_numbers_in(folder, config_path, tool_dir, python, timeout, cancel)
    try:
        private = Path(tempfile.mkdtemp(prefix="sg-nav-mv-"))
    except OSError as error:
        raise NavgraphError("movement_numbers_failed", f"cannot create a private folder: {error}") from error
    try:
        return _movement_numbers_in(private, config_path, tool_dir, python, timeout, cancel)
    finally:
        prune.remove_tree(private)


def _movement_numbers_in(folder: Path, config_path: str | os.PathLike[str], tool_dir: str | os.PathLike[str] | None,
                         python: str | os.PathLike[str] | None, timeout: float, cancel: process.Cancellation | None) -> dict[str, float]:
    folders = [Path(tool_dir)] if tool_dir is not None else _default_tool_folders()
    code = (
        "import json, sys\n"
        "sys.path[:0] = sys.argv[1:]\n"
        "import build_navgraph\n"
        "sys.stdout.write(json.dumps(build_navgraph.MOVEMENT, sort_keys=True))\n"
    )
    argv = [os.fspath(python if python is not None else default_python()), *PY_FLAGS, "-c", code,
            *[os.fspath(folder) for folder in folders]]
    stdout, stderr = folder / "movement_numbers.out", folder / "movement_numbers.err"
    stuck = _clear(stdout, stderr)  # a file found afterwards was written by this call
    if stuck:
        raise NavgraphError("stale_output_not_removable", stuck)
    try:
        done = process.run_child(argv, cwd=folders[0], timeout=timeout, env=child_environment(config_path),
                                 stdout_path=stdout, stderr_path=stderr, cancel=cancel)
    except OSError as error:
        raise NavgraphError("movement_numbers_failed", str(error)) from error
    if done.timed_out:
        raise NavgraphError("movement_numbers_failed", f"timeout: the child outlived {timeout:g} seconds")
    if done.cancelled:
        raise NavgraphError("cancelled", "the child was stopped by the cancellation")
    if done.returncode != 0:
        text = _stderr_text(stderr)
        raise NavgraphError(_movement_reason(text), text.strip().splitlines()[-1] if text.strip() else f"exit {done.returncode}")
    try:
        numbers = json.loads(stdout.read_bytes().decode("utf-8"))
    except OSError as error:
        raise NavgraphError("movement_numbers_failed", f"unreadable answer: {error}") from error
    except ValueError as error:
        raise NavgraphError("movement_numbers_failed", f"unreadable answer: {error}") from error
    return {str(key): float(value) for key, value in sorted(numbers.items())}


# -- the pinned spacing ------------------------------------------------------------------------------------------


def _table_invalid(why: str) -> NavgraphError:
    return NavgraphError("spacing_table_invalid", why)


def load_spacing_table(path: str | os.PathLike[str] | None = None) -> dict[str, Any]:
    """Read and validate `recipes/navgraph_spacing.json` (or `path`).

    Returns `{"max_drop": float, "allow_crouch": bool, "maps": {map_id: {"bsp_sha256": str, "spacing": float}}}`.
    Any defect (schema, key set, types, a spacing that is not a positive finite number, a hash that is not 64 lower-case
    hex digits, rows that are not sorted and unique by map id) is `spacing_table_invalid`.
    """
    where = Path(path) if path is not None else SPACING_RECIPE_PATH
    try:
        document = json.loads(where.read_bytes().decode("utf-8"))
    except (OSError, ValueError) as error:
        raise _table_invalid(f"{where.name} is unreadable: {error}") from error
    if not isinstance(document, dict) or set(document) != {"schema", "provenance", "max_drop", "allow_crouch", "maps"}:
        raise _table_invalid("expected an object with exactly schema, provenance, max_drop, allow_crouch and maps")
    if document["schema"] != SPACING_SCHEMA:
        raise _table_invalid(f"schema is {document['schema']!r}, not {SPACING_SCHEMA!r}")
    if type(document["provenance"]) is not str or not document["provenance"].strip():
        raise _table_invalid("provenance must say where the values come from")
    max_drop = document["max_drop"]
    if type(max_drop) not in (int, float) or not math.isfinite(max_drop) or max_drop <= 0:
        raise _table_invalid("max_drop must be a positive number")
    if type(document["allow_crouch"]) is not bool:
        raise _table_invalid("allow_crouch must be true or false")
    rows = document["maps"]
    if not isinstance(rows, list) or not rows:
        raise _table_invalid("maps must be a non-empty list")
    maps: dict[str, dict[str, Any]] = {}
    previous = ""
    for row in rows:
        if not isinstance(row, dict) or set(row) != {"map_id", "bsp_sha256", "spacing"}:
            raise _table_invalid("every row is exactly map_id, bsp_sha256 and spacing")
        map_id, digest, spacing = row["map_id"], row["bsp_sha256"], row["spacing"]
        if type(map_id) is not str or not MAP_ID.match(map_id):
            raise _table_invalid(f"unsafe map id {map_id!r}")
        if map_id <= previous:
            raise _table_invalid(f"rows are not sorted and unique at {map_id}")
        previous = map_id
        if type(digest) is not str or not SHA256.match(digest):
            raise _table_invalid(f"{map_id}: bsp_sha256 is not 64 lower-case hex digits")
        if type(spacing) not in (int, float) or not math.isfinite(spacing) or spacing <= 0:
            raise _table_invalid(f"{map_id}: spacing must be a positive number")
        maps[map_id] = {"bsp_sha256": digest, "spacing": float(spacing)}
    return {"max_drop": float(max_drop), "allow_crouch": document["allow_crouch"], "maps": maps}


def pinned_spacing(table: Mapping[str, Any], map_id: str, bsp_sha256: str) -> float:
    """The pinned spacing for `map_id`, provided the BSP is the one the row was pinned for.

    An id the table lacks is `spacing_not_pinned`; a hash that differs from the row's is `spacing_bsp_mismatch`
    (a spacing is a property of one BSP's bytes, not of a name).
    """
    row = table["maps"].get(map_id)
    if row is None:
        raise NavgraphError("spacing_not_pinned", f"no pinned spacing for map {map_id!r}")
    if row["bsp_sha256"] != bsp_sha256:
        raise NavgraphError("spacing_bsp_mismatch", f"map {map_id!r}: the BSP is {bsp_sha256}, the pin is for {row['bsp_sha256']}")
    return float(row["spacing"])


def trace_key(*, map_id: str, bsp_sha256: str, spacing: float, max_drop: float, allow_crouch: bool,
              movement: Mapping[str, float], builder: str) -> str:
    """The cache key of a raw graph: sha256 of the canonical JSON of exactly these fields.

    Every field is something the trace's output depends on (module docstring); `builder` is `builder_digest`.
    Numbers are normalised to floats, so `1` and `1.0` give one key; the JSON has sorted keys and no spaces.
    """
    if type(map_id) is not str or not MAP_ID.match(map_id):
        raise NavgraphError("trace_key_invalid", f"unsafe map id {map_id!r}")
    for name, value in (("bsp_sha256", bsp_sha256), ("builder", builder)):
        if type(value) is not str or not SHA256.match(value):
            raise NavgraphError("trace_key_invalid", f"{name} is not 64 lower-case hex digits")
    if type(allow_crouch) is not bool:
        raise NavgraphError("trace_key_invalid", "allow_crouch must be a bool")
    numbers = {"spacing": spacing, "max_drop": max_drop, **{f"movement.{key}": value for key, value in movement.items()}}
    for name, value in numbers.items():
        if type(value) not in (int, float) or not math.isfinite(value):
            raise NavgraphError("trace_key_invalid", f"{name} is not a finite number")
    document = {
        "map_id": map_id,
        "bsp_sha256": bsp_sha256,
        "spacing": float(spacing),
        "max_drop": float(max_drop),
        "allow_crouch": allow_crouch,
        "movement": {str(key): float(value) for key, value in sorted(movement.items())},
        "builder": builder,
    }
    return hashlib.sha256(json.dumps(document, sort_keys=True, separators=(",", ":")).encode("ascii")).hexdigest()


# -- the children ------------------------------------------------------------------------------------------------


@dataclass
class TraceRun:
    """The outcome of one child. `ok` means the child exited 0 and wrote, in THIS run, a file at `out_path` whose
    header is the one asked for (a trace: map id, BSP hash, spacing, max_drop, allow_crouch, no clock value; a prune:
    map id and BSP hash of its raw graph). Any file at `out_path` before the run was removed first, so a file found
    afterwards was written by this run. Otherwise `reason` names why not (`header_mismatch:<field>` for a wrong graph)."""

    ok: bool
    reason: str
    exit_code: int | None
    timed_out: bool
    seconds: float
    out_path: Path
    stdout_path: Path
    stderr_path: Path
    waypoints: int = 0  # waypoint_count of the written header
    links: int = 0  # link_count of the written header (a bidirectional link is one record)


@dataclass
class PruneRun(TraceRun):
    report_path: Path | None = None


def read_header(path: str | os.PathLike[str]) -> dict[str, Any]:
    """The JSON header of a `.navgraph` file (`SGNV`, u32 schema, u32 header length, header). Nothing else is read."""
    with open(path, "rb") as handle:
        prefix = handle.read(12)
        if len(prefix) != 12 or prefix[:4] != b"SGNV":
            raise NavgraphError("graph_unreadable", f"{Path(path).name} is not a navgraph file")
        _schema, length = struct.unpack_from("<II", prefix, 4)
        body = handle.read(length)
    if len(body) != length:
        raise NavgraphError("graph_unreadable", f"{Path(path).name}: the header is truncated")
    try:
        header = json.loads(body.decode("utf-8"))
    except ValueError as error:
        raise NavgraphError("graph_unreadable", f"{Path(path).name}: the header is not JSON") from error
    if not isinstance(header, dict):
        raise NavgraphError("graph_unreadable", f"{Path(path).name}: the header is not an object")
    return header


def size_gate(header: Mapping[str, Any]) -> str:
    """`""` for a graph worth keeping, `"withheld_too_small"` for one the batch would delete.

    `build_all_navgraphs.ps1:102-104`: fewer than 64 waypoints (`waypoint_count`) or a largest island under 32
    (`largest_component`) "is not a graph", though the loader would accept it. Both fields are those of the final
    (pruned) header. A header without them is `header_incomplete`.
    """
    for name in ("waypoint_count", "largest_component"):
        if type(header.get(name)) is not int:
            raise NavgraphError("header_incomplete", f"the header has no integer {name}")
    if header["waypoint_count"] < MIN_WAYPOINTS or header["largest_component"] < MIN_LARGEST_ISLAND:
        return "withheld_too_small"
    return ""


def _failed(reason: str, out: Path, stdout: Path, stderr: Path, factory: type = TraceRun, **extra: Any) -> Any:
    return factory(False, reason, None, False, 0.0, out, stdout, stderr, **extra)


def _logs(out: Path) -> tuple[Path, Path]:
    return out.with_name(out.name + ".stdout.txt"), out.with_name(out.name + ".stderr.txt")


def _clear(*paths: Path) -> str:
    """Remove each existing file at exactly these names (one `os.unlink` each); the name of one that cannot go, else ""."""
    for path in paths:
        try:
            os.unlink(path)
        except FileNotFoundError:
            pass
        except OSError:
            return path.name
    return ""


def _run(tool_dir: Path, script: str, arguments: Sequence[str], movement_config: Path | str, out: Path, timeout: float,
         python: str | os.PathLike[str] | None, refusals: Sequence[tuple[str, str]], factory: type,
         expected: Mapping[str, Any], clear: Sequence[Path] = (), cancel: process.Cancellation | None = None, **extra: Any) -> Any:
    stdout, stderr = _logs(out)
    interpreter = os.fspath(python if python is not None else default_python())
    argv = [interpreter, *PY_FLAGS, str(tool_dir / script), *arguments]
    out.parent.mkdir(parents=True, exist_ok=True)
    # Presence of `out` afterwards must mean this run wrote it: nothing the caller left there survives to be accepted.
    for path in clear:
        path.parent.mkdir(parents=True, exist_ok=True)
    stuck = _clear(out, *clear)
    if stuck:
        return _failed(f"stale_output_not_removable:{stuck}", out, stdout, stderr, factory, **extra)
    try:
        result = process.run_child(argv, cwd=tool_dir, timeout=timeout, env=child_environment(movement_config),
                                   stdout_path=stdout, stderr_path=stderr, cancel=cancel)
    except OSError as error:
        stderr.write_text(f"{type(error).__name__}: {error}\n", encoding="utf-8")
        return _failed("start_failed", out, stdout, stderr, factory, **extra)
    text = _stderr_text(stderr)
    if result.cancelled:
        reason = "cancelled"  # whatever else is missing is a consequence of the cancellation
    elif result.timed_out:
        reason = "timeout"
    elif result.returncode is None:
        reason = "no_exit_code"
    elif result.returncode != 0:
        reason = next((name for marker, name in refusals if marker in text), "child_failed")
    elif not out.is_file():
        reason = "no_output"
    else:
        reason = ""
    waypoints = links = 0
    if reason == "":
        try:
            header = read_header(out)
            waypoints, links = int(header["waypoint_count"]), int(header["link_count"])
        except (NavgraphError, KeyError, TypeError, ValueError):
            reason = "output_unreadable"
        else:
            wrong = _mismatch(header, expected)
            if wrong:
                reason = f"header_mismatch:{wrong}"
    if reason == "" and any(not path.is_file() for path in clear):
        reason = "no_report"
    return factory(reason == "", reason, result.returncode, result.timed_out, result.seconds, out, stdout, stderr,
                   waypoints=waypoints, links=links, **extra)


def _mismatch(header: Mapping[str, Any], expected: Mapping[str, Any]) -> str:
    """The first field of `expected` the written header disagrees with, else "". `"stats.seconds_*"` stands for the
    clock values a `--reproducible` trace must not write."""
    for name, value in expected.items():
        if name == "no_clock_values":
            if any(str(key).startswith("seconds_") for key in (header.get("stats") or {})):
                return "stats.seconds_*"
        elif header.get(name) != value:
            return name
    return ""


TRACE_REFUSALS = (
    ("MovementConfigError", "movement_config_refused"),
    ("NavGraphError", "navgraph_error"),
    ("AuditError", "bsp_refused"),
)
PRUNE_REFUSALS = (
    ("MovementConfigError", "movement_config_refused"),
    ("produced against a different graph", "rejects_for_another_graph"),
    ("produced against a different bsp", "rejects_for_another_bsp"),
    ("NavGraphError", "prune_refused"),
)


def run_trace(tool_dir: str | os.PathLike[str], *, bsp_path: str | os.PathLike[str], map_id: str, spacing: float,
              movement_config: str | os.PathLike[str], out_path: str | os.PathLike[str],
              max_drop: float = DEFAULT_MAX_DROP, allow_crouch: bool = False, timeout: float = 3600.0,
              python: str | os.PathLike[str] | None = None, cancel: process.Cancellation | None = None) -> TraceRun:
    """Trace one map's raw graph (`build_navgraph.py`) in one child process, and read the written header.

    The child runs from `tool_dir` with an argument list (never a shell), `--reproducible`, and an environment of
    the caller's minus every `SMOKING_*` and `PYTHON*` variable plus `SG_NAV_MOVEMENT_CONFIG`. `bsp_path` should be
    named `<map_id>.bsp` (its name goes into the header). A refusal of the movement file is `movement_config_refused`.
    `python=None` is `default_python()`. `cancel` is passed to the child: a run stopped by it is `cancelled`.

    `out_path` must not be `bsp_path` (the same file, compared as absolute paths without regard to case): that is `output_is_input`, and nothing
    is removed or started.

    A file already at `out_path` is removed (that one name) before the child starts, so a file there afterwards was
    written by this run. The BSP is hashed here, and the written header must carry the requested `map_id`,
    `bsp_sha256`, `spacing`, `max_drop` and `allow_crouch` and no `stats.seconds_*` key; a difference is a failed run
    with reason `header_mismatch:<field>`.
    """
    if type(map_id) is not str or not MAP_ID.match(map_id):
        raise NavgraphError("trace_invalid", f"unsafe map id {map_id!r}")
    folder, out = Path(tool_dir).absolute(), Path(out_path).absolute()
    stdout, stderr = _logs(out)
    if not (folder / BUILDER).is_file():
        return _failed("tool_missing", out, stdout, stderr)
    if not Path(bsp_path).is_file():
        return _failed("bsp_missing", out, stdout, stderr)
    if os.path.normcase(os.path.abspath(bsp_path)) == os.path.normcase(os.path.abspath(out)):
        return _failed("output_is_input", out, stdout, stderr)
    arguments = ["--bsp", os.path.abspath(bsp_path), "--map-id", map_id, "--spacing", repr(float(spacing)),
                 "--max-drop", repr(float(max_drop)), "--out", os.fspath(out), "--reproducible"]
    if allow_crouch:
        arguments.append("--allow-crouch")
    expected = {"map_id": map_id, "bsp_sha256": hashlib.sha256(Path(bsp_path).read_bytes()).hexdigest(),
                "spacing": float(spacing), "max_drop": float(max_drop), "allow_crouch": bool(allow_crouch),
                "no_clock_values": True}
    return _run(folder, BUILDER, arguments, movement_config, out, timeout, python, TRACE_REFUSALS, TraceRun, expected, cancel=cancel)


def run_traces(tool_dir: str | os.PathLike[str], jobs: Sequence[Mapping[str, Any]], *, workers: int | None = None,
               cancel: process.Cancellation | None = None,
               on_complete: Callable[[int, TraceRun], Any] | None = None) -> list[TraceRun]:
    """Run several traces, each in its own child process, at most `workers` at a time (`coordinator.parallel.run_ordered`); results in job order.

    A job is the keyword arguments of `run_trace` (without `tool_dir`). A job that cannot be started, or whose
    arguments are refused, gives a failed `TraceRun` (`reason` starting `job_invalid:`) and the others carry on.
    `workers` defaults to `concurrency.child_workers(TRACE_CHILD_PEAK_BYTES)`: every logical core, as far as the free memory holds one
    trace child each (four children ran 3.1 times faster than one, trace section 4.3); a count below 1 is `workers_invalid`.

    `cancel` is handed to every child (a job that names its own `cancel` keeps it). Once it is set, a running child is ended and a job not yet started
    starts nothing: its result is a failed `TraceRun` with reason `cancelled`, so the list always has one result per job, in order. (The pool's own
    `cancel`, which raises, is not used: a caller that is cancelled still wants to know which jobs finished.)
    `on_complete(index, result)` runs once per job on its worker thread as it finishes (including refused or cancelled jobs), without waiting for earlier
    jobs. Calls may overlap; an exception from the callback ends the batch after the workers stop. Returned results remain in job order.
    """
    count = workers if workers is not None else concurrency.child_workers(TRACE_CHILD_PEAK_BYTES)
    try:
        count = parallel.resolve_workers(count)
    except ValueError as error:
        raise NavgraphError("workers_invalid", "workers must be at least 1") from error

    def failed(job: Any, reason: str) -> TraceRun:
        out = Path(job.get("out_path", "navgraph.raw")).absolute() if isinstance(job, Mapping) else Path("navgraph.raw").absolute()
        stdout, stderr = _logs(out)
        return _failed(reason, out, stdout, stderr)

    def one(job: Mapping[str, Any]) -> TraceRun:
        if cancel is not None and cancel.is_cancelled():
            return failed(job, "cancelled")
        try:
            return run_trace(tool_dir, **(dict(job, cancel=cancel) if cancel is not None and "cancel" not in job else job))
        except (NavgraphError, TypeError, ValueError, OSError) as error:
            return failed(job, f"job_invalid: {type(error).__name__}: {error}")

    def completed(item: tuple[int, Mapping[str, Any]]) -> TraceRun:
        index, job = item
        result = one(job)
        if on_complete is not None:
            on_complete(index, result)
        return result

    return parallel.run_ordered(list(enumerate(jobs)), completed, workers=count)


def run_prune(tool_dir: str | os.PathLike[str], *, raw_path: str | os.PathLike[str],
              engine_json_path: str | os.PathLike[str], out_path: str | os.PathLike[str],
              report_path: str | os.PathLike[str], timeout: float = 600.0,
              movement_config: str | os.PathLike[str] | None = None,
              python: str | os.PathLike[str] | None = None, cancel: process.Cancellation | None = None) -> PruneRun:
    """Prune a raw graph with the engine check's reject list (`prune_navgraph.py`) in one child process.

    The prune imports the builder, which reads the movement configuration at import, so `movement_config` is needed
    wherever the tools are not in a checkout (`movement_config_missing` without it). The prune writes no clock value;
    given a `--reproducible` raw graph its output is reproducible. A reject list made for another graph or BSP is
    `rejects_for_another_graph` / `rejects_for_another_bsp`. `cancel` is passed to the child: a run stopped by it is `cancelled`.

    Files already at `out_path` and `report_path` are removed (those two names) before the child starts, so a file
    there afterwards was written by this run (`no_report` if the report is missing). The written header must carry the
    `map_id` and `bsp_sha256` of the raw graph's header, else `header_mismatch:<field>`.
    """
    folder, out = Path(tool_dir).absolute(), Path(out_path).absolute()
    report = Path(report_path).absolute()
    stdout, stderr = _logs(out)
    if movement_config is None:
        return _failed("movement_config_missing", out, stdout, stderr, PruneRun, report_path=report)
    if not (folder / PRUNER).is_file():
        return _failed("tool_missing", out, stdout, stderr, PruneRun, report_path=report)
    for needed, reason in ((raw_path, "raw_graph_missing"), (engine_json_path, "engine_json_missing")):
        if not Path(needed).is_file():
            return _failed(reason, out, stdout, stderr, PruneRun, report_path=report)
    outputs = {os.path.normcase(os.path.abspath(path)) for path in (out, report)}
    if any(os.path.normcase(os.path.abspath(path)) in outputs for path in (raw_path, engine_json_path)):
        return _failed("output_is_input", out, stdout, stderr, PruneRun, report_path=report)
    try:
        raw_header = read_header(raw_path)
    except NavgraphError:
        return _failed("raw_graph_unreadable", out, stdout, stderr, PruneRun, report_path=report)
    expected = {"map_id": raw_header.get("map_id"), "bsp_sha256": raw_header.get("bsp_sha256")}
    arguments = ["--graph", os.path.abspath(raw_path), "--rejects", os.path.abspath(engine_json_path),
                 "--out", os.fspath(out), "--report", os.fspath(report)]
    return _run(folder, PRUNER, arguments, movement_config, out, timeout, python, PRUNE_REFUSALS, PruneRun, expected,
                clear=(report,), cancel=cancel, report_path=report)

"""Pruning the content store: what a store no longer needs, and removing it (V1 contract sections 8, 11 and 12).

An import only ever adds: a full generation, new objects and artifact records, a report. `prune` is the one place that
takes things away, and the whole of its design is that it cannot take away anything a person or a running game still
needs, and that a kill at any instant leaves a store that verifies.

Two functions do the work.

- `plan_prune(store, ...) -> PrunePlan` only reads. It says what would be removed, what is kept and why, and whether the
  precondition holds at all. It takes no lock itself (the caller holds it) and writes nothing.
- `execute_prune(store, plan, ...) -> Outcome` removes what the plan lists, under the store lock, in an order that keeps
  every intermediate state valid. `prune_store` runs both and returns the report's `prune` block.

What stays, always. The precondition is that `active.json` is valid and its generation verifies in full; otherwise nothing is
removed and the block says why (`skipped`). A corrupt or absent `previous.json` does not stop a prune (there is then no
previous to keep) but is said. Kept generations: the active one, the previous one, and every generation whose lease file is
held open by a live process right now. A generation that cannot be classified (a name that is not 16 lowercase hex digits, a
registration that cannot be read or does not name the directory, a lease that cannot be probed) is kept and reported, never
removed. `quarantine/`, `store.lock`, `active.json`, `previous.json`, `.gdignore`, `README.txt` and any name the layout does
not define are never touched.

How a lease is told held. The game holds `leases/<id>.lock` as an open read handle that others may read and write but
not delete or rename (`GenerationLease`, a Godot `FileAccess` read: the C runtime's `_SH_DENYNO`). An exclusive open
(`winfs.open_exclusive`, share mode 0) fails with a sharing violation exactly while any other handle to the file is open, so
that is the probe. To remove a generation the executor keeps that exclusive handle open across the rename of the directory:
a game that tries to take the lease in that instant is refused cleanly (`lease_unavailable`) rather than ending up with
a lease on a generation that is going away.

Removal order, which is what makes a kill safe. A generation directory is first renamed, in one atomic rename, into this
run's own trash directory `staging/<run_id>/t/<n>`, and only then deleted, so no half-deleted directory ever sits under
`generations/`; its lease and its game-written stamp go after it. Artifact records go before the objects only they name.
Orphaned staging directories, leftover temporary files, orphaned leases and stamps, and old reports follow. A kill leaves at
worst a trash directory (an orphaned staging directory that the next prune removes), a lease or a stamp with no generation
(removed by the next prune), or objects named by no record (the same). `active.json` and `previous.json` are never written.

Never outside the store, never through a link. Every class directory must be a real directory that resolves, through
`realpath`, to its place under the store root; every entry removed is checked to lie inside it; a symbolic link, a junction or
any other reparse point is never followed. At the top of a class directory a link is left alone and reported; inside a tree that
is being removed it is unlinked as the link it is (`rmdir` for a directory link, `unlink` for a file link), never its target.
The removal of a tree is written here (`remove_tree_safely`) and does not use `shutil.rmtree`.

Names, not files. An installed file is a hard link to its object (V1 contract section 8), so a generation and the objects its records name
are one set of files with two sets of names. Every name goes through `winfs.delete_file`, which deletes a read-only name without touching the
attribute or the times of the file: the surviving name (a kept generation's installed file, or the object) stays read-only with the same bytes
and the same modification time. The `bytes` of a `removed` class are the sizes of the names removed, summed: removing a generation whose files
are all shared with objects frees almost nothing by itself, and the space comes back when the objects only it named are removed (the `objects`
class). The numbers are therefore not "space freed" and must not be added across classes to get it.

The unit cache (`cache/units/`, written by the maps module: `modules/maps/unit_cache.py`) is the one class kept by a rule of its own: an entry is
removed once the node it was made for has an artifact record (the node cache then serves a rerun), and of the entries whose node has none only those of
the newest such node stay (the plan an unfinished import will resume). An entry that was never committed (no readable `unit.json`) and a temporary
commit folder go too. Each entry names its node as `{module_id, node_id, options_sha256}` (`unit_node_digest`).

Cancellation is polled between items (one generation, one record, one object, one directory, one file), never inside one.
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import stat
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Iterable

from content_importer.contracts.records import RecordError, validate
from content_importer.coordinator import faults, winfs
from content_importer.coordinator.artifacts import ArtifactCache
from content_importer.coordinator.events import CommandError, ExitCode
from content_importer.coordinator.module_api import Cancelled
from content_importer.coordinator.parallel import Cancellable
from content_importer.coordinator.selection import read_selection
from content_importer.coordinator.store import GENERATION_DIR_CHARS, MAX_RECORD_BYTES, RUN_ID, Store, StoreError
from content_importer.coordinator.verify import REGISTRATION_NAME, verify_selection

KEEP_REPORTS = 20  # the newest reports kept, this run's among them
TRASH_NAME = "t"  # staging/<run_id>/t/<n>: short, so a trashed file's path is never longer than its installed one
CHECKED_NAME = "checked"  # <store>/checked/<generation dir>.json: written by the game only (V1 contract section 12)
REPARSE_POINT = getattr(stat, "FILE_ATTRIBUTE_REPARSE_POINT", 0x400)
DIRECTORY = getattr(stat, "FILE_ATTRIBUTE_DIRECTORY", 0x10)
REMOVE_ATTEMPTS = 20  # a sharing refusal of a delete is retried this many times, 50 ms apart (an indexer or a scanner holding a file)
REMOVE_DELAY = 0.05
RENAME_ATTEMPTS = 20  # about a second; a generation that cannot be renamed by then has something open in it and is kept
RENAME_DELAY = 0.05
LISTED_LIMIT = 100  # the longest list of names the report block carries (a count is always exact)

CLASSES = ("generations", "artifact_records", "objects", "staging", "temporary_files", "leases", "stamps", "reports", "unit_cache")
UNIT_CACHE_PARTS = ("cache", "units")  # <store>/cache/units: the maps module's unit cache
UNIT_ENTRY = re.compile(r"[0-9a-f]{64}")
UNIT_TEMP = re.compile(r"\.tmp-[0-9a-f]{64}-[0-9a-f]{16}")
UNIT_FILE = "unit.json"
UNIT_FILE_MAX = 16 * 1024 * 1024
WHY_ACTIVE = "active"
WHY_PREVIOUS = "previous"
WHY_LEASED = "leased"
WHY_UNCLASSIFIED = "unclassified"
WHY_IN_USE = "in_use"

GENERATION_DIR = re.compile(r"[0-9a-f]{16}")
LEASE_NAME = re.compile(r"([0-9a-f]{64})\.lock")
RECORD_NAME = re.compile(r"([0-9a-f]{64})\.json")
OBJECT_NAME = re.compile(r"[0-9a-f]{64}")
STAMP_NAME = re.compile(r"([0-9a-f]{16})\.json")
REPORT_NAME = re.compile(r"(" + RUN_ID.pattern + r")\.json")
# The temporary names `store.write_file_replacing` and `ObjectStore.store_file` use (`store.unique_name` is 16 hex digits).
TEMP_OBJECT = re.compile(r"\.tmp-[0-9a-f]{16}")
TEMP_ROOT = re.compile(r"\.(?:active|previous)\.json\.[0-9a-f]{16}\.tmp")
TEMP_RECORD = re.compile(r"\.[0-9a-f]{64}\.json\.[0-9a-f]{16}\.tmp")
TEMP_REPORT = re.compile(r"\." + RUN_ID.pattern + r"\.json\.[0-9a-f]{16}\.tmp")

PRUNE_REFUSED = "prune_precondition_failed"
PRUNE_INCOMPLETE = "prune_failed"
PRUNE_OUTSIDE = "prune_path_outside_store"


class PruneError(CommandError):
    """A prune failure: `exit_code`, a stable `reason`, a message and `details`. It is raised only by the `prune` command and by this module's own guards;
    an `import` turns it into the `prune.error` of its report and goes on."""


# -- links, sizes ---------------------------------------------------------------------------------


def _attributes(path: Path | str) -> int:
    return os.lstat(path).st_file_attributes


def is_link(path: Path | str) -> bool:
    """True if `path` itself is a reparse point (symbolic link, junction, mount point). It is never followed. A path that cannot be inspected is not claimed to be one."""
    try:
        return bool(_attributes(path) & REPARSE_POINT)
    except OSError:
        return False


def measure_tree(path: Path | str) -> tuple[int, int]:
    """`(files, bytes)` under `path` without following a link; a link counts for nothing and is not entered. Best effort: an entry that cannot be inspected counts for nothing."""
    try:
        info = os.lstat(path)
    except OSError:
        return 0, 0
    if info.st_file_attributes & REPARSE_POINT:
        return 0, 0
    if not info.st_file_attributes & DIRECTORY:
        return 1, info.st_size
    files = size = 0
    try:
        with os.scandir(path) as scanner:
            children = list(scanner)
    except OSError:
        return 0, 0
    for child in children:
        count, total = measure_tree(child.path)
        files += count
        size += total
    return files, size


def _retry(action: Any, path: Path | str) -> None:
    """Call `action(path)`, retrying a sharing refusal a few times; an absent path is fine."""
    for attempt in range(REMOVE_ATTEMPTS):
        try:
            action(path)
            return
        except FileNotFoundError:
            return
        except PermissionError:
            if attempt == REMOVE_ATTEMPTS - 1:
                raise
            time.sleep(REMOVE_DELAY)


def _unlink_file(path: Path | str) -> None:
    """Remove the NAME `path`, a file that may be read-only and may share its bytes with other names, without touching the file itself.

    Published objects are read-only, and an installed file is a hard link to its object (V1 contract section 8): the read-only attribute and the
    times belong to the file, not to the name. Clearing the attribute to be able to delete one name (what this function used to do) would leave
    every other name, the surviving object or the installed file of a kept generation, writable. `winfs.delete_file` deletes the read-only name
    directly (`FILE_DISPOSITION_FLAG_IGNORE_READONLY_ATTRIBUTE`), so no instant exists in which any name of the file is writable.
    """
    _retry(winfs.delete_file, path)


def _remove_link(path: Path | str, attributes: int) -> None:
    """Remove a link as the link it is: `rmdir` for a directory link (a junction or a directory symbolic link), `unlink` for a file link. The target is never opened."""
    _retry(os.rmdir if attributes & DIRECTORY else os.unlink, path)


def remove_tree_safely(path: Path | str) -> tuple[int, int]:
    """Remove `path` and everything under it, returning `(files, bytes)` removed. A reparse point anywhere in it, `path` itself included, is removed as a link and never entered or followed.

    `files` and `bytes` count NAMES: a file with several names (an installed file and its object) is counted once per name removed, and removing
    one of them frees the bytes only when it was the last. Every file name goes through `_unlink_file`, which leaves the file's attributes alone.
    """
    info = os.lstat(path)
    attributes = info.st_file_attributes
    if attributes & REPARSE_POINT:
        _remove_link(path, attributes)
        return 0, 0
    if not attributes & DIRECTORY:
        _unlink_file(path)
        return 1, info.st_size
    files = size = 0
    with os.scandir(path) as scanner:
        children = list(scanner)
    for child in children:
        count, total = remove_tree_safely(child.path)
        files += count
        size += total
    _retry(os.rmdir, path)
    return files, size


def remove_tree(path: Path | str) -> None:
    """Remove the directory tree `path` (absent is fine) with `remove_tree_safely`: the removal of an import's own staging directory, or of a staged generation.

    It replaces `store.remove_tree` for these trees, whose files are hard links to objects: that function clears the read-only attribute of
    every file it deletes, which would make the objects writable.
    """
    if os.path.lexists(path):
        remove_tree_safely(path)


def unit_node_digest(options: Any) -> str:
    """The sha256 of a node's options as a unit-cache entry names them: canonical JSON (sorted keys, no spaces, ASCII). The same for an artifact record's
    `options` and for the options the module planned."""
    return hashlib.sha256(json.dumps(options, sort_keys=True, separators=(",", ":"), ensure_ascii=True).encode("ascii")).hexdigest()


# -- containment ----------------------------------------------------------------------------------


def _key(path: Path | str) -> str:
    return os.path.normcase(os.path.realpath(os.fspath(path)))


def resolves_inside(path: Path | str, root: Path | str) -> bool:
    """True if the directory that holds `path` is, once every link on the way is resolved, `root` or something below it."""
    root_key = _key(root)
    try:
        return os.path.commonpath([_key(Path(path).parent), root_key]) == root_key
    except ValueError:  # another drive
        return False


def root_is_real(store: Store, root: Path) -> bool:
    """True if `root` (the store root or one of its class directories) is a real directory that resolves to its own place under the store root, not through a link to somewhere else."""
    expected = os.path.join(os.path.realpath(store.root), *Path(root).relative_to(store.root).parts)
    return not is_link(root) and os.path.isdir(root) and os.path.normcase(os.path.realpath(root)) == os.path.normcase(expected)


def guard(store: Store, roots: Path | Iterable[Path], path: Path, *, direct: bool = True) -> None:
    """Refuse (`prune_path_outside_store`, exit 5) a path that is not inside one of `roots` once every link on the way is resolved, or whose root is not itself at its own place in the store.

    `direct` (the default) asks for more: the directory holding `path` must be one of the roots itself, not something below it,
    and `path` must not be a link (links are never removed at the top of a class directory; below it, in a tree being removed, they are
    unlinked as links by `remove_tree_safely`). `direct=False` is for the paths below a trash directory.
    """
    candidates = [roots] if isinstance(roots, Path) else list(roots)
    candidates = [root for root in candidates if root_is_real(store, root)]  # a root that is a link, or resolves elsewhere, admits nothing
    if not any(resolves_inside(path, root) for root in candidates):
        raise PruneError(ExitCode.INTEGRITY, PRUNE_OUTSIDE, f"{path} does not resolve inside {[str(root) for root in candidates]}; it was not touched", path=str(path))
    if direct:
        if not any(_key(Path(path).parent) == _key(root) for root in candidates):
            raise PruneError(ExitCode.INTEGRITY, PRUNE_OUTSIDE, f"{path} is not directly inside {[str(root) for root in candidates]}; it was not touched", path=str(path))
        if is_link(path):
            raise PruneError(ExitCode.INTEGRITY, PRUNE_OUTSIDE, f"{path} is a link (reparse point); it was not followed or removed", path=str(path))


# -- the plan -------------------------------------------------------------------------------------


@dataclass
class Entry:
    """One thing a prune removes (or would). `generation_id` is set for a generation and for the lease and the stamp that go with it."""

    cls: str
    name: str
    path: Path
    bytes: int = 0
    files: int = 0
    generation_id: str | None = None


@dataclass
class PrunePlan:
    run_id: str
    skipped: dict[str, Any] | None = None
    previous: str = "absent"
    removals: dict[str, list[Entry]] = field(default_factory=lambda: {name: [] for name in CLASSES})
    kept_generations: list[dict[str, Any]] = field(default_factory=list)
    kept_other: list[dict[str, Any]] = field(default_factory=list)  # everything else that was left alone and why (unclassified, leased, in use)
    kept_records: int = 0
    kept_objects: int = 0
    notes: list[str] = field(default_factory=list)
    refused_dirs: set[str] = field(default_factory=set)  # class directories that were links or resolved elsewhere: left alone whole, said once

    def total(self) -> int:
        """The items a run goes through: a lease and a stamp that go with their generation are part of its item."""
        return sum(1 for items in self.removals.values() for entry in items if entry.cls not in ("leases", "stamps") or entry.generation_id is None)

    def empty(self) -> bool:
        return all(not items for items in self.removals.values())


def _skip(plan: PrunePlan, reason: str, message: str, **details: Any) -> PrunePlan:
    plan.skipped = {"reason": reason, "message": message, **details}
    return plan


def _unclassified(plan: PrunePlan, cls: str, name: str, detail: str, why: str = WHY_UNCLASSIFIED) -> None:
    plan.kept_other.append({"class": cls, "name": name, "why": why, "detail": detail})


def _read_registration(directory: Path, name: str) -> tuple[dict[str, Any] | None, str]:
    """The validated registration inside `directory`, or `(None, why not)`. The registration's id must start with the directory's name."""
    path = directory / REGISTRATION_NAME
    try:
        if is_link(path):
            return None, "registration.json is a link"
        if os.stat(path).st_size > MAX_RECORD_BYTES:
            return None, "registration.json is over the size limit"
        document = json.loads(winfs.read_bytes_retrying(path).decode("utf-8"))
        validate("registration", document)
    except FileNotFoundError:
        return None, "there is no registration.json"
    except (OSError, ValueError, RecursionError, RecordError) as error:
        return None, f"registration.json cannot be used: {error}"
    if document["generation_id"][:GENERATION_DIR_CHARS] != name:
        return None, "registration.json names another generation"
    return document, ""


def probe_lease(path: Path) -> tuple[str, winfs.Handle | None]:
    """`("absent" | "free" | "held" | "unprobeable", handle)`. A `free` result carries the exclusive handle that proved it: the caller closes it (or keeps it across a rename)."""
    try:
        return "free", winfs.open_exclusive(path)
    except winfs.WinFsError as error:
        if error.code in (winfs.ERROR_FILE_NOT_FOUND, winfs.ERROR_PATH_NOT_FOUND):
            return "absent", None
        if error.code in (winfs.ERROR_SHARING_VIOLATION, winfs.ERROR_LOCK_VIOLATION):
            return "held", None
        return "unprobeable", None


def _lease_state(path: Path) -> str:
    state, handle = probe_lease(path)
    if handle is not None:
        handle.close()
    return state


def _entries(directory: Path) -> list[os.DirEntry[str]] | None:
    """The sorted entries of a class directory, None when it is absent."""
    try:
        with os.scandir(directory) as scanner:
            return sorted(scanner, key=lambda entry: entry.name)
    except FileNotFoundError:
        return None


def _usable_class_dir(store: Store, plan: PrunePlan, name: str, path: Path) -> bool:
    """True if `path` exists and is a real directory at its place under the store root. A class directory that is a link, or that resolves anywhere else, is left alone whole and said."""
    if not os.path.lexists(path):
        return False
    if not root_is_real(store, path):
        if name not in plan.refused_dirs:
            plan.refused_dirs.add(name)
            _unclassified(plan, name, name, "is a link, or resolves outside the store: left alone whole")
        return False
    return True


def _real_file(entry: os.DirEntry[str]) -> bool:
    try:
        return not entry.stat(follow_symlinks=False).st_file_attributes & (REPARSE_POINT | DIRECTORY)
    except OSError:
        return False


def _real_directory(entry: os.DirEntry[str]) -> bool:
    try:
        attributes = entry.stat(follow_symlinks=False).st_file_attributes
    except OSError:
        return False
    return bool(attributes & DIRECTORY) and not attributes & REPARSE_POINT


def _artifact_keys(registration: dict[str, Any]) -> set[str]:
    return {build["build_key"] for build in registration["builds"]}


def _verified_selection(store: Store, generation_id: str) -> dict[str, Any]:
    """The precondition of an import's prune, without a second hash of the generation: `active.json` is valid and names exactly `generation_id`.

    The caller (`importer._import_locked`) passes the id that `selection.activate` has just verified completely, under this same
    store lock: `activate` re-hashes the candidate before it returns, also when the candidate is already the active one (no write)
    and also when the generation was reused rather than published. The result has the shape of `verify_selection`'s.
    """
    try:
        selection = read_selection(store.active_path)
    except StoreError as error:
        return {"ok": False, "generation_id": None, "findings": [{"code": error.reason, "message": error.message}]}
    if selection is None:
        return {"ok": False, "generation_id": None, "findings": [{"code": "selection_missing", "message": "there is no active.json"}]}
    if selection["generation_id"] != generation_id:
        return {"ok": False, "generation_id": None, "findings": [{"code": "active_changed", "message": f"active.json names {selection['generation_id']}, not the verified {generation_id}"}]}
    return {"ok": True, "generation_id": generation_id, "findings": []}


def plan_prune(
    store: Store,
    *,
    run_id: str,
    keep_build_keys: Iterable[str] = (),
    reserve_report: bool = False,
    workers: int | None = None,
    cancel: Cancellable | None = None,
    verified_active: str | None = None,
) -> PrunePlan:
    """What a prune would remove and what it keeps, and why. Reads only; the caller holds the store lock.

    `keep_build_keys` are the artifact records this run's own plan reused or built (an import passes them; they are also in the
    new generation, but are named here so that the rule does not depend on it). `reserve_report` says this run's report is
    still to be written into `reports/` (an import writes it after the prune), so it takes one of the `KEEP_REPORTS` places.

    The precondition hashes the whole active generation. `verified_active` is for the one caller that has just done that under the
    same lock (an import, after `activate`): with it the precondition is that `active.json` is valid and names exactly that id.
    The `prune` command never passes it.
    """
    store.require_exists()
    plan = PrunePlan(run_id=run_id)
    verdict = _verified_selection(store, verified_active) if verified_active is not None else verify_selection(store, "active", workers=workers, cancel=cancel)
    if not verdict["ok"]:
        findings = verdict["findings"]
        return _skip(
            plan,
            "active_not_verified",
            f"the active generation does not verify, so nothing was removed: {findings[0]['message']}",
            finding=findings[0]["code"],
            findings=[finding["code"] for finding in findings[:20]],
        )
    active_id = verdict["generation_id"]
    active_dir = active_id[:GENERATION_DIR_CHARS]
    previous_id: str | None = None
    try:
        previous = read_selection(store.previous_path)
    except StoreError as error:
        plan.previous = "corrupt" if error.reason == "selection_corrupt" else "unreadable"
        plan.notes.append(f"previous.json cannot be used ({error.reason}); there is no previous generation to keep")
    else:
        if previous is not None:
            previous_id = previous["generation_id"]
            plan.previous = "valid"
    previous_dir = previous_id[:GENERATION_DIR_CHARS] if previous_id is not None else None

    # -- the generations --------------------------------------------------------------------------
    keep_keys: set[str] = set(keep_build_keys)
    keep_unknown = False  # a generation that is kept for a reason and whose registration cannot be read: its records cannot be named
    leases_of_kept: set[str] = {active_id}
    if previous_id is not None:
        leases_of_kept.add(previous_id)
    removed_dirs: set[str] = set()
    present_dirs: set[str] = set()
    generations_listed = _usable_class_dir(store, plan, "generations", store.generations_dir)
    _usable_class_dir(store, plan, "staging", store.staging_dir)
    no_trash = "staging" in plan.refused_dirs  # staging is a link or resolves elsewhere: a generation cannot be moved out of the way, so none is taken
    _usable_class_dir(store, plan, "leases", store.leases_dir)
    leases_unsafe = "leases" in plan.refused_dirs  # a leases directory that is a link: no lease can be probed, so no generation is taken
    checked_ok = _usable_class_dir(store, plan, CHECKED_NAME, store.root / CHECKED_NAME)
    if generations_listed:
        for entry in _entries(store.generations_dir) or []:
            if cancel is not None:
                cancel.raise_if_cancelled()
            name = entry.name
            present_dirs.add(name)
            if GENERATION_DIR.fullmatch(name) is None or not _real_directory(entry):
                _unclassified(plan, "generations", name, "not a generation directory (16 lowercase hex digits, a real directory)")
                continue
            registration, problem = _read_registration(Path(entry.path), name)
            why: str | None = WHY_ACTIVE if name == active_dir else WHY_PREVIOUS if name == previous_dir else None
            if registration is None and why is None:
                plan.kept_generations.append({"dir": name, "generation_id": None, "why": WHY_UNCLASSIFIED, "detail": problem})
                continue
            generation_id = registration["generation_id"] if registration is not None else None
            if why is None:
                assert generation_id is not None
                state = "unprobeable" if leases_unsafe else _lease_state(store.lease_path(generation_id))
                if state == "held":
                    why = WHY_LEASED
                elif state == "unprobeable":
                    plan.kept_generations.append({"dir": name, "generation_id": generation_id, "why": WHY_UNCLASSIFIED, "detail": "its lease cannot be probed"})
                    continue
            if why is not None:
                kept: dict[str, Any] = {"dir": name, "generation_id": generation_id, "why": why}
                if registration is None:
                    kept["detail"] = problem
                    keep_unknown = True
                    plan.notes.append(f"the registration of the kept generation {name} cannot be read ({problem}): no artifact record or object is removed")
                else:
                    keep_keys |= _artifact_keys(registration)
                    leases_of_kept.add(generation_id)
                plan.kept_generations.append(kept)
                continue
            assert registration is not None and generation_id is not None
            if no_trash:
                plan.kept_generations.append({"dir": name, "generation_id": generation_id, "why": WHY_UNCLASSIFIED, "detail": "staging cannot be used for the trash"})
                continue
            files, size = measure_tree(entry.path)
            plan.removals["generations"].append(Entry("generations", name, Path(entry.path), size, files, generation_id))
            removed_dirs.add(name)
            lease = store.lease_path(generation_id)
            if os.path.lexists(lease):
                plan.removals["leases"].append(Entry("leases", lease.name, lease, _size(lease), 1, generation_id))
            stamp = store.root / CHECKED_NAME / f"{name}.json"
            if checked_ok and os.path.lexists(stamp):
                plan.removals["stamps"].append(Entry("stamps", stamp.name, stamp, _size(stamp), 1, generation_id))

    if previous_dir is not None and generations_listed and previous_dir not in present_dirs:
        plan.previous = "missing_generation"
        plan.notes.append(f"previous.json names the generation {previous_dir}, which is not in the store")

    # -- artifact records and objects -------------------------------------------------------------
    if keep_unknown:
        records = _scan_records(store, plan, None, None)
    else:
        records = _scan_records(store, plan, keep_keys, cancel)
    _plan_unit_cache(store, plan, records)

    # -- staging, temporary files, orphaned leases and stamps, reports ----------------------------
    _plan_staging(store, plan)
    _plan_temporary(store, plan)
    if generations_listed:  # an orphan is judged by the listing: with no listing nothing is called one
        _plan_orphan_leases(store, plan, leases_of_kept)
        _plan_orphan_stamps(store, plan, present_dirs - removed_dirs)
    _plan_reports(store, plan, reserve_report)
    return plan


def _size(path: Path) -> int:
    try:
        return os.lstat(path).st_size
    except OSError:
        return 0


def _scan_records(store: Store, plan: PrunePlan, keep_keys: set[str] | None, cancel: Cancellable | None) -> dict[str, dict[str, Any]]:
    """Classify `artifacts/` and `objects/sha256/`. `keep_keys` None means "do not remove any record or object" (a kept generation cannot be read).
    Returns every valid record by build key (the unit cache's rule reads which nodes have one)."""
    cache = ArtifactCache(store)
    records: dict[str, dict[str, Any]] = {}  # build key -> record, for every valid record
    all_valid = True  # False as soon as a record that is named like one cannot be read or does not validate: what it names is then unknown
    if _usable_class_dir(store, plan, "artifacts", store.artifacts_dir):
        for entry in _entries(store.artifacts_dir) or []:
            if cancel is not None:
                cancel.raise_if_cancelled()
            name = entry.name
            matched = RECORD_NAME.fullmatch(name)
            if matched is None or not _real_file(entry):
                if TEMP_RECORD.fullmatch(name) is None:  # temporary names are the temporary class's business
                    _unclassified(plan, "artifact_records", name, "not an artifact record (<64 hex>.json, a regular file)")
                    if matched is not None:
                        all_valid = False  # named like a record but a link or a directory: unknown
                continue
            try:
                record = cache._read_record(matched.group(1))
            except StoreError as error:
                _unclassified(plan, "artifact_records", name, f"{error.reason}: {error.message}")
                all_valid = False
                continue
            if record is None:
                continue  # vanished while we looked
            records[matched.group(1)] = record
    if keep_keys is None:
        plan.kept_records = len(records)
        _scan_objects(store, plan, None, cancel)
        return records
    wanted = set(keep_keys)
    pending = list(wanted)
    while pending:  # a kept record's dependencies stay too: they are the rest of what built it
        record = records.get(pending.pop())
        if record is None:
            continue
        for dependency in record["dependencies"]:
            if dependency["build_key"] not in wanted:
                wanted.add(dependency["build_key"])
                pending.append(dependency["build_key"])
    for key, record in sorted(records.items()):
        if key in wanted:
            plan.kept_records += 1
            continue
        path = store.artifacts_dir / f"{key}.json"
        plan.removals["artifact_records"].append(Entry("artifact_records", path.name, path, _size(path), 1))
    if not all_valid:
        plan.notes.append("an artifact record is unreadable or invalid and was kept: no object is removed, since what it names is not known")
        _scan_objects(store, plan, None, cancel)
        return records
    named: set[str] = set()
    for key, record in records.items():
        if key in wanted:
            named.update(output["sha256"] for output in record["outputs"])
    _scan_objects(store, plan, named, cancel)
    return records


def _unit_node(directory: Path) -> tuple[str, str] | None:
    """`(node digest, unit.json path)` of a committed unit-cache entry, None when it has no readable `unit.json` naming its node (never committed)."""
    path = directory / UNIT_FILE
    try:
        if os.lstat(path).st_size > UNIT_FILE_MAX:
            return None
        document = json.loads(path.read_bytes().decode("utf-8"))
    except (OSError, ValueError):
        return None
    if not isinstance(document, dict):
        return None
    node = document.get("node")
    if document.get("key") != directory.name or not isinstance(node, dict):
        return None
    if not all(isinstance(node.get(name), str) for name in ("module_id", "node_id", "options_sha256")):
        return None
    return f"{node['module_id']}/{node['node_id']}/{node['options_sha256']}", str(path)


def _plan_unit_cache(store: Store, plan: PrunePlan, records: dict[str, dict[str, Any]]) -> None:
    """The unit cache's rule (module text): drop the entries of a node that has an artifact record, keep only the newest unfinished node's, drop what was never
    committed. "Newest" is the latest modification time of an entry's `unit.json` (the moment it was committed); a tie keeps every tied node."""
    directory = store.root.joinpath(*UNIT_CACHE_PARTS)
    if not os.path.lexists(directory) or not _usable_class_dir(store, plan, "unit_cache", store.root / UNIT_CACHE_PARTS[0]):
        return
    if not _usable_class_dir(store, plan, "unit_cache", directory):
        return
    published = {f"{record.get('module_id')}/{record.get('node_id')}/{unit_node_digest(record.get('options'))}" for record in records.values()}
    unfinished: dict[str, list[tuple[os.DirEntry[str], int]]] = {}
    for entry in _entries(directory) or []:
        name = entry.name
        path = Path(entry.path)
        if UNIT_TEMP.fullmatch(name) and _real_directory(entry):
            files, size = measure_tree(path)
            plan.removals["unit_cache"].append(Entry("unit_cache", name, path, size, files))
            continue
        if UNIT_ENTRY.fullmatch(name) is None or not _real_directory(entry):
            _unclassified(plan, "unit_cache", name, "not a unit-cache entry (<64 hex>, a real directory)")
            continue
        found = _unit_node(path)
        if found is None or found[0] in published:
            files, size = measure_tree(path)
            plan.removals["unit_cache"].append(Entry("unit_cache", name, path, size, files))
            continue
        unfinished.setdefault(found[0], []).append((entry, os.lstat(found[1]).st_mtime_ns))
    newest = max((stamp for items in unfinished.values() for _entry, stamp in items), default=None)
    keep = {node for node, items in unfinished.items() if any(stamp == newest for _entry, stamp in items)}
    for node, items in sorted(unfinished.items()):
        if node in keep:
            continue
        for entry, _stamp in items:
            files, size = measure_tree(entry.path)
            plan.removals["unit_cache"].append(Entry("unit_cache", entry.name, Path(entry.path), size, files))


def _scan_objects(store: Store, plan: PrunePlan, named: set[str] | None, cancel: Cancellable | None) -> None:
    """Objects no kept record names are removable. `named` None means every object stays (it is counted)."""
    if not _usable_class_dir(store, plan, "objects", store.objects_dir):
        return
    for entry in _entries(store.objects_dir) or []:
        if cancel is not None:
            cancel.raise_if_cancelled()
        name = entry.name
        if TEMP_OBJECT.fullmatch(name):
            if _real_file(entry):
                plan.removals["temporary_files"].append(Entry("temporary_files", name, Path(entry.path), _size(Path(entry.path)), 1))
            else:
                _unclassified(plan, "temporary_files", name, "looks like a temporary object but is not a regular file")
            continue
        if OBJECT_NAME.fullmatch(name) is None or not _real_file(entry):
            _unclassified(plan, "objects", name, "not an object (<64 hex>, a regular file)")
            continue
        if named is None or name in named:
            plan.kept_objects += 1
            continue
        plan.removals["objects"].append(Entry("objects", name, Path(entry.path), _size(Path(entry.path)), 1))


def _plan_staging(store: Store, plan: PrunePlan) -> None:
    """Every `staging/<run_id>/` but this run's is an orphan: the store lock is held, and only an import under that lock writes there."""
    if not _usable_class_dir(store, plan, "staging", store.staging_dir):
        return
    for entry in _entries(store.staging_dir) or []:
        name = entry.name
        if name == plan.run_id:
            continue
        if RUN_ID.fullmatch(name) is None or not _real_directory(entry):
            _unclassified(plan, "staging", name, "not a run's staging directory (a run id, a real directory)")
            continue
        files, size = measure_tree(entry.path)
        plan.removals["staging"].append(Entry("staging", name, Path(entry.path), size, files))


def _plan_temporary(store: Store, plan: PrunePlan) -> None:
    """`.<name>.<16 hex>.tmp` beside a selection, a record or a report: what `write_file_replacing` leaves when a process is killed between the write and the replace."""
    for directory, pattern, name in ((store.root, TEMP_ROOT, "root"), (store.artifacts_dir, TEMP_RECORD, "artifacts"), (store.reports_dir, TEMP_REPORT, "reports")):
        if directory != store.root and not _usable_class_dir(store, plan, name, directory):
            continue
        for entry in _entries(directory) or []:
            if pattern.fullmatch(entry.name):
                if _real_file(entry):
                    plan.removals["temporary_files"].append(Entry("temporary_files", entry.name, Path(entry.path), _size(Path(entry.path)), 1))
                else:
                    _unclassified(plan, "temporary_files", entry.name, "looks like a temporary file but is not a regular file")


def _plan_orphan_leases(store: Store, plan: PrunePlan, kept_ids: set[str]) -> None:
    """A lease whose generation directory is not in the store (a publish that was killed after the lease and before the rename, or a prune killed after the directory went)."""
    if not _usable_class_dir(store, plan, "leases", store.leases_dir):
        return
    tied = {entry.name for entry in plan.removals["leases"]}
    for entry in _entries(store.leases_dir) or []:
        matched = LEASE_NAME.fullmatch(entry.name)
        if matched is None or not _real_file(entry):
            _unclassified(plan, "leases", entry.name, "not a lease (<64 hex>.lock, a regular file)")
            continue
        generation_id = matched.group(1)
        if entry.name in tied or generation_id in kept_ids or os.path.lexists(store.generations_dir / generation_id[:GENERATION_DIR_CHARS]):
            continue
        state = _lease_state(Path(entry.path))
        if state == "held":
            _unclassified(plan, "leases", entry.name, "a lease with no generation, held by a process", WHY_LEASED)
        elif state == "unprobeable":
            _unclassified(plan, "leases", entry.name, "a lease with no generation that cannot be probed")
        elif state == "free":
            plan.removals["leases"].append(Entry("leases", entry.name, Path(entry.path), _size(Path(entry.path)), 1))


def _plan_orphan_stamps(store: Store, plan: PrunePlan, remaining_dirs: set[str]) -> None:
    """A game-written stamp whose generation directory is gone: the importer removes the stamp of a generation that no longer exists, and nothing else in `checked/`."""
    directory = store.root / CHECKED_NAME
    if not _usable_class_dir(store, plan, CHECKED_NAME, directory):
        return
    tied = {entry.name for entry in plan.removals["stamps"]}
    for entry in _entries(directory) or []:
        matched = STAMP_NAME.fullmatch(entry.name)
        if matched is None or not _real_file(entry):
            continue  # the game's own names (its temporary files among them) are not ours; they are not even reported
        if entry.name in tied or matched.group(1) in remaining_dirs:
            continue
        plan.removals["stamps"].append(Entry("stamps", entry.name, Path(entry.path), _size(Path(entry.path)), 1))


def _plan_reports(store: Store, plan: PrunePlan, reserve_report: bool) -> None:
    """`reports/` keeps the newest `KEEP_REPORTS` by modification time, this run's report always among them."""
    if not _usable_class_dir(store, plan, "reports", store.reports_dir):
        return
    own = f"{plan.run_id}.json"
    found: list[tuple[int, str, Path]] = []
    for entry in _entries(store.reports_dir) or []:
        if REPORT_NAME.fullmatch(entry.name) is None or not _real_file(entry):
            if TEMP_REPORT.fullmatch(entry.name) is None:
                _unclassified(plan, "reports", entry.name, "not a report (<run id>.json, a regular file)")
            continue
        found.append((entry.stat(follow_symlinks=False).st_mtime_ns, entry.name, Path(entry.path)))
    found.sort(key=lambda item: (item[0], item[1]), reverse=True)  # newest first; the name breaks a tie the same way every time
    room = KEEP_REPORTS - (1 if reserve_report else 0)
    keep = [item for item in found if item[1] == own]
    for item in found:
        if len(keep) >= room:
            break
        if item[1] != own:
            keep.append(item)
    kept_names = {item[1] for item in keep}
    for _mtime, name, path in found:
        if name not in kept_names:
            plan.removals["reports"].append(Entry("reports", name, path, _size(path), 1))


# -- the execution --------------------------------------------------------------------------------


@dataclass
class Outcome:
    removed: dict[str, dict[str, int]] = field(default_factory=lambda: {name: {"count": 0, "bytes": 0} for name in CLASSES})
    generation_ids: list[str] = field(default_factory=list)
    kept: list[dict[str, Any]] = field(default_factory=list)  # a generation that could not be taken after all: kept, why, detail
    kept_other: list[dict[str, Any]] = field(default_factory=list)
    cancelled: bool = False

    def count(self, cls: str, size: int) -> None:
        self.removed[cls]["count"] += 1
        self.removed[cls]["bytes"] += size


class _Progress:
    """The `prune` phase of the event stream: `reason`, `done` and `total` in the shape of the other phases, and nothing else but `generation_id`."""

    EVERY = 25

    def __init__(self, events: Any, total: int) -> None:
        self.events = events if total > 0 else None  # a prune with nothing to do says nothing
        self.total = total
        self.done = 0
        self._since = 0

    def emit(self, reason: str, **fields: Any) -> None:
        if self.events is not None:
            self.events.emit("prune", reason=reason, done=self.done, total=self.total, **fields)

    def start(self) -> None:
        self.emit("start")

    def item(self, cls: str, **fields: Any) -> None:
        self.done += 1
        self._since += 1
        if fields or self._since >= self.EVERY:
            self._since = 0
            self.emit(cls, **fields)

    def end_class(self, cls: str) -> None:
        self._since = 0
        self.emit(cls)

    def finish(self, reason: str = "done") -> None:
        self.emit(reason)


def execute_prune(store: Store, plan: PrunePlan, *, events: Any = None, cancel: Cancellable | None = None, outcome: Outcome | None = None) -> Outcome:
    """Remove what `plan` lists, in the safe order. Requires the store lock. Stops cleanly at a cancel (`Outcome.cancelled`); any other failure is raised after the trash directory was cleaned if it could be.

    `outcome`, when given, is filled in as the work goes, so a caller that catches a failure still has what was removed before it.
    """
    store.require_lock()
    outcome = outcome if outcome is not None else Outcome()
    if plan.skipped is not None:
        return outcome
    progress = _Progress(events, plan.total())
    progress.start()
    trash = store.staging_dir / plan.run_id / TRASH_NAME
    run_dir_existed = os.path.lexists(store.staging_dir / plan.run_id)
    try:
        try:
            _remove_generations(store, plan, outcome, progress, trash, cancel)
            _remove_files(store, plan, outcome, progress, "artifact_records", store.artifacts_dir, "prune_after_record", cancel)
            _remove_files(store, plan, outcome, progress, "objects", store.objects_dir, "prune_after_object", cancel)
            _remove_staging(store, plan, outcome, progress, cancel)
            _remove_files(store, plan, outcome, progress, "temporary_files", None, "prune_after_temporary", cancel)
            _remove_orphan_leases(store, plan, outcome, progress, cancel)
            _remove_files(store, plan, outcome, progress, "stamps", store.root / CHECKED_NAME, "prune_after_stamp", cancel, orphans_only=True)
            _remove_files(store, plan, outcome, progress, "reports", store.reports_dir, "prune_after_report", cancel)
            _remove_unit_cache(store, plan, outcome, progress, cancel)
        except Cancelled:
            outcome.cancelled = True
    finally:
        _remove_own_trash(store, plan, run_dir_existed)
    progress.finish("cancelled" if outcome.cancelled else "done")
    return outcome


def _fault(point: str, path: Path) -> None:
    """`faults.fault(point)`; a simulated I/O error carries the path of the item just removed, as a real one would."""
    try:
        faults.fault(point)
    except OSError as error:
        if error.filename is None:
            error.filename = str(path)
        raise


def _poll(cancel: Cancellable | None) -> None:
    if cancel is not None:
        cancel.raise_if_cancelled()


def _remove_generations(store: Store, plan: PrunePlan, outcome: Outcome, progress: _Progress, trash: Path, cancel: Cancellable | None) -> None:
    for number, entry in enumerate(plan.removals["generations"]):
        _poll(cancel)
        assert entry.generation_id is not None
        guard(store, store.generations_dir, entry.path)
        if not os.path.lexists(entry.path):
            progress.item("generations")
            continue  # gone since the plan: nothing to do
        destination = trash / str(number)
        guard(store, store.staging_dir, destination, direct=False)
        lease = store.lease_path(entry.generation_id)
        state, handle = probe_lease(lease)
        if state == "held":
            outcome.kept.append({"dir": entry.name, "generation_id": entry.generation_id, "why": WHY_LEASED})
            progress.item("generations")
            continue
        if state == "unprobeable":
            outcome.kept.append({"dir": entry.name, "generation_id": entry.generation_id, "why": WHY_UNCLASSIFIED, "detail": "its lease cannot be probed"})
            progress.item("generations")
            continue
        try:
            try:
                destination.parent.mkdir(parents=True, exist_ok=True)
                winfs.rename_no_clobber(entry.path, destination, retries=RENAME_ATTEMPTS, delay=RENAME_DELAY)
            except OSError as error:  # a file in it is open, or the name is taken: the generation stays where it is
                outcome.kept.append({"dir": entry.name, "generation_id": entry.generation_id, "why": WHY_IN_USE, "detail": str(error)})
                progress.item("generations")
                continue
        finally:
            if handle is not None:
                handle.close()
        _fault("prune_after_generation_rename", destination)
        _files, size = remove_tree_safely(destination)
        outcome.count("generations", size)
        outcome.generation_ids.append(entry.generation_id)
        _fault("prune_after_generation_delete", entry.path)
        for cls, path, point in (("leases", lease, "prune_after_lease"), ("stamps", store.root / CHECKED_NAME / f"{entry.name}.json", "prune_after_stamp")):
            if os.path.lexists(path):
                root = store.leases_dir if cls == "leases" else store.root / CHECKED_NAME
                guard(store, root, path)
                try:
                    size = _size(path)
                    _unlink_file(path)
                except PermissionError as error:  # a game took the lease in the instant between the probe and now: it stays and is removed by a later prune
                    outcome.kept_other.append({"class": cls, "name": path.name, "why": WHY_IN_USE, "detail": str(error)})
                    continue
                outcome.count(cls, size)
                _fault(point, path)
        progress.item("generations", generation_id=entry.generation_id)
    progress.end_class("generations")


def _remove_files(
    store: Store, plan: PrunePlan, outcome: Outcome, progress: _Progress, cls: str, root: Path | None, point: str, cancel: Cancellable | None, *, orphans_only: bool = False
) -> None:
    for entry in plan.removals[cls]:
        _poll(cancel)
        if orphans_only and entry.generation_id is not None:
            continue  # taken with its generation
        guard(store, root if root is not None else (store.root, store.artifacts_dir, store.reports_dir, store.objects_dir), entry.path)  # a temporary file lies directly in one of these
        if not os.path.lexists(entry.path):
            progress.item(cls)
            continue
        size = _size(entry.path)
        _unlink_file(entry.path)
        outcome.count(cls, size)
        progress.item(cls)
        _fault(point, entry.path)
    progress.end_class(cls)


def _remove_staging(store: Store, plan: PrunePlan, outcome: Outcome, progress: _Progress, cancel: Cancellable | None) -> None:
    for entry in plan.removals["staging"]:
        _poll(cancel)
        guard(store, store.staging_dir, entry.path)
        if not os.path.lexists(entry.path):
            progress.item("staging")
            continue
        _files, size = remove_tree_safely(entry.path)
        outcome.count("staging", size)
        progress.item("staging")
        _fault("prune_after_staging", entry.path)
    progress.end_class("staging")


def _remove_unit_cache(store: Store, plan: PrunePlan, outcome: Outcome, progress: _Progress, cancel: Cancellable | None) -> None:
    """An entry's `unit.json` goes first, so that a kill in the middle leaves a folder that is not committed (and that the next prune removes)."""
    directory = store.root.joinpath(*UNIT_CACHE_PARTS)
    for entry in plan.removals["unit_cache"]:
        _poll(cancel)
        guard(store, directory, entry.path)
        if not os.path.lexists(entry.path):
            progress.item("unit_cache")
            continue
        marker = entry.path / UNIT_FILE
        if os.path.lexists(marker) and not is_link(marker):
            _unlink_file(marker)
        _files, size = remove_tree_safely(entry.path)
        outcome.count("unit_cache", entry.bytes or size)
        progress.item("unit_cache")
    progress.end_class("unit_cache")


def _remove_orphan_leases(store: Store, plan: PrunePlan, outcome: Outcome, progress: _Progress, cancel: Cancellable | None) -> None:
    for entry in plan.removals["leases"]:
        _poll(cancel)
        if entry.generation_id is not None:
            continue  # taken with its generation
        guard(store, store.leases_dir, entry.path)
        state, handle = probe_lease(entry.path)
        if handle is not None:
            handle.close()
        if state == "absent":
            progress.item("leases")
            continue
        if state != "free":
            outcome.kept_other.append({"class": "leases", "name": entry.name, "why": WHY_LEASED if state == "held" else WHY_UNCLASSIFIED})
            progress.item("leases")
            continue
        try:
            _unlink_file(entry.path)
        except PermissionError as error:
            outcome.kept_other.append({"class": "leases", "name": entry.name, "why": WHY_IN_USE, "detail": str(error)})
            progress.item("leases")
            continue
        outcome.count("leases", entry.bytes)
        progress.item("leases")
        _fault("prune_after_lease", entry.path)
    progress.end_class("leases")


def _remove_own_trash(store: Store, plan: PrunePlan, run_dir_existed: bool) -> None:
    """The trash directory of this run (`staging/<run_id>/t`) goes whatever happened; a failure here leaves it as an orphaned staging directory for the next prune."""
    run_dir = store.staging_dir / plan.run_id
    trash = run_dir / TRASH_NAME
    try:
        if os.path.lexists(trash) and root_is_real(store, store.staging_dir) and resolves_inside(trash, store.staging_dir):
            remove_tree_safely(trash)
        if not run_dir_existed and os.path.isdir(run_dir) and not is_link(run_dir) and not os.listdir(run_dir):
            os.rmdir(run_dir)  # a prune of its own made the run directory for its trash; an import's run directory is the import's, and it removes it
    except OSError:
        pass


# -- the report block -----------------------------------------------------------------------------


def _capped(items: list[Any]) -> list[Any]:
    return items[:LISTED_LIMIT]


def prune_block(plan: PrunePlan, outcome: Outcome | None, *, dry_run: bool, error: dict[str, Any] | None = None) -> dict[str, Any]:
    """The report's `prune` object. `removed` is what was removed, or what a dry run would remove; `kept` is what stays and why."""
    block: dict[str, Any] = {"dry_run": dry_run, "previous": plan.previous}
    removed: dict[str, dict[str, int]]
    ids: list[str]
    if dry_run or outcome is None:
        removed = {name: {"count": len(plan.removals[name]), "bytes": sum(entry.bytes for entry in plan.removals[name])} for name in CLASSES}
        ids = sorted(entry.generation_id for entry in plan.removals["generations"] if entry.generation_id is not None)
    else:
        removed = {name: dict(values) for name, values in outcome.removed.items()}
        ids = sorted(outcome.generation_ids)
    block["removed"] = removed
    block["generation_ids_removed"] = ids
    generations = list(plan.kept_generations) + (list(outcome.kept) if outcome is not None else [])
    other = list(plan.kept_other) + (list(outcome.kept_other) if outcome is not None else [])
    block["kept"] = {
        "generations": _capped(sorted(generations, key=lambda item: item["dir"])),
        "artifact_records": plan.kept_records,
        "objects": plan.kept_objects,
        "other": _capped(other),
        "other_count": len(other),
    }
    if plan.notes:
        block["notes"] = list(plan.notes)
    if plan.skipped is not None:
        block["skipped"] = dict(plan.skipped)
    if error is not None:
        block["error"] = error
    if outcome is not None and outcome.cancelled:
        block["cancelled"] = True
        block["notes"] = block.get("notes", []) + ["the prune was cancelled between two items; what was removed stays removed and the store is valid"]
    return block


def not_run_block(reason: str, message: str) -> dict[str, Any]:
    """The `prune` block of an import that was asked not to prune (`--no-prune`): nothing was removed, and the block says why."""
    return {
        "dry_run": False,
        "removed": {name: {"count": 0, "bytes": 0} for name in CLASSES},
        "generation_ids_removed": [],
        "skipped": {"reason": reason, "message": message},
    }


def error_block(error: BaseException) -> dict[str, Any]:
    """The `prune.error` of a failure: a reason code, the message and the path when there is one."""
    if isinstance(error, CommandError):
        found: dict[str, Any] = {"reason": error.reason, "message": error.message}
        path = error.details.get("path")
        if path is not None:
            found["path"] = str(path)
        return found
    found = {"reason": PRUNE_INCOMPLETE, "message": f"{type(error).__name__}: {error}"}
    path = getattr(error, "filename", None)
    if path is not None:
        found["path"] = str(path)
    if isinstance(error, OSError) and error.errno is not None:
        found["errno"] = error.errno
    return found


@dataclass
class Result:
    """What `prune_store` hands back: the report block, and the error to raise when the caller is the `prune` command."""

    block: dict[str, Any]
    error: BaseException | None = None
    cancelled: bool = False


def prune_store(
    store: Store,
    *,
    run_id: str,
    dry_run: bool = False,
    keep_build_keys: Iterable[str] = (),
    reserve_report: bool = False,
    events: Any = None,
    cancel: Cancellable | None = None,
    workers: int | None = None,
    verified_active: str | None = None,
) -> Result:
    """Plan, then (unless `dry_run`) execute. Never raises: a failure is in `Result.error` and the block's `error`, a cancel in `Result.cancelled`. Requires the store lock.

    `verified_active`: see `plan_prune`.
    """
    try:
        plan = plan_prune(store, run_id=run_id, keep_build_keys=keep_build_keys, reserve_report=reserve_report, workers=workers, cancel=cancel, verified_active=verified_active)
    except Cancelled:
        block = prune_block(PrunePlan(run_id=run_id), None, dry_run=dry_run)
        block["cancelled"] = True
        block["notes"] = ["the prune was cancelled while it was reading the store; nothing was removed"]
        return Result(block, None, cancelled=True)
    except Exception as error:  # a store that cannot even be read: said, not raised into an import
        block = prune_block(PrunePlan(run_id=run_id), None, dry_run=dry_run, error=error_block(error))
        return Result(block, error)
    if plan.skipped is not None:
        if events is not None:
            events.emit("prune", reason="skipped")
        return Result(prune_block(plan, None, dry_run=dry_run))
    if dry_run:
        return Result(prune_block(plan, None, dry_run=True))
    outcome = Outcome()
    try:
        execute_prune(store, plan, events=events, cancel=cancel, outcome=outcome)
    except Exception as error:  # the block says what was removed before the failure, and the failure
        block = prune_block(plan, outcome, dry_run=False, error=error_block(error))
        block["notes"] = block.get("notes", []) + ["the prune stopped at the error; the next prune finishes the job"]
        return Result(block, error)
    return Result(prune_block(plan, outcome, dry_run=False), None, cancelled=outcome.cancelled)

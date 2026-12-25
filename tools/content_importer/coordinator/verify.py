"""Read-only verification of a generation and of a selection (V1 contract sections 8 and 12).

Neither function takes the store lock or creates anything. A damaged generation is a
finding, never an exception; only a missing store (`store_missing`, exit 3) or a
selection file that stays unreadable because someone holds it (`selection_busy`,
exit 6) raise.

Finding codes: `generation_missing`, `registration_missing`, `registration_unreadable`,
`registration_invalid`, `registration_hash_mismatch`, `generation_id_mismatch`,
`file_missing`, `file_size_mismatch`, `file_hash_mismatch`, `unlisted_file` (also a
directory that cannot be listed, since what it holds is unknown), `link_in_generation`
(a reparse point anywhere under the generation directory: junction, symbolic link or
mount point, a listed file included; it is never followed), `lease_missing` (no
`leases/<id>.lock`, which every published generation has), and for a selection
`selection_missing` and `selection_corrupt`.

The result of `verify_generation` also carries `registration_sha256`, the hash of the
registration bytes that were verified; it is absent when they could not be read.

The listed files are checked on `workers` threads (`parallel.run_ordered`): each file's
inspection and hash is one unit, and the findings are put together in the registration's
order, so the result is the one a single thread gives, finding for finding.
"""
from __future__ import annotations

import json
import os
import stat
from pathlib import Path
from typing import Any

from content_importer.contracts.canonical import canonical_bytes, sha256_bytes
from content_importer.contracts.records import RecordError, compute_generation_id, validate
from content_importer.coordinator import winfs
from content_importer.coordinator.objects import hash_file
from content_importer.coordinator.parallel import Cancellable, run_ordered
from content_importer.coordinator.store import HEX64, MAX_RECORD_BYTES, Store, StoreError

REGISTRATION_NAME = "registration.json"
REPARSE_POINT = getattr(stat, "FILE_ATTRIBUTE_REPARSE_POINT", 0x400)
DIRECTORY = getattr(stat, "FILE_ATTRIBUTE_DIRECTORY", 0x10)


def _finding(code: str, path: Path | str, message: str) -> dict[str, str]:
    return {"code": code, "path": str(path), "message": message}


def _result(generation_id: Any, findings: list[dict[str, str]], files: int, size: int, registration_sha256: str | None = None) -> dict[str, Any]:
    result: dict[str, Any] = {"generation_id": generation_id, "ok": not findings, "findings": findings, "files_checked": files, "bytes_checked": size}
    if registration_sha256 is not None:
        result["registration_sha256"] = registration_sha256
    return result


def is_link(path: Path | str) -> bool:
    """True if `path` itself is a reparse point (never follows it). A path that cannot be inspected is not claimed to be one."""
    try:
        return bool(os.lstat(path).st_file_attributes & REPARSE_POINT)
    except OSError:
        return False


def _scan(directory: Path, findings: list[dict[str, str]]) -> tuple[dict[str, Path], set[str], set[str]]:
    """Everything under `directory` without following a link: (regular files by relative path, links, directories that could not be listed).

    A link is reported as `link_in_generation` and not descended into; a directory that
    cannot be listed is reported as `unlisted_file`, because what it holds is unknown.
    """
    files: dict[str, Path] = {}
    links: set[str] = set()
    unlistable: set[str] = set()
    pending = [directory]
    while pending:
        current = pending.pop()
        try:
            with os.scandir(current) as scanner:
                entries = list(scanner)
        except OSError as error:
            relative = current.relative_to(directory).as_posix()
            unlistable.add("" if relative == "." else relative)
            findings.append(_finding("unlisted_file", current, f"the directory cannot be listed, so what it holds is unknown: {error}"))
            continue
        for entry in entries:
            path = Path(entry.path)
            relative = path.relative_to(directory).as_posix()
            try:
                attributes = entry.stat(follow_symlinks=False).st_file_attributes
            except OSError as error:
                findings.append(_finding("unlisted_file", path, f"{relative} cannot be inspected: {error}"))
                continue
            if attributes & REPARSE_POINT:
                links.add(relative)
                findings.append(_finding("link_in_generation", path, f"{relative} is a link (reparse point); a generation holds no links"))
            elif attributes & DIRECTORY:
                pending.append(path)
            else:
                files[relative] = path
    return files, links, unlistable


def _under(relative: str, group: set[str]) -> bool:
    """True if `relative` or any directory above it is in `group` (the empty string stands for the root)."""
    if "" in group:
        return True
    parts = relative.split("/")
    return any("/".join(parts[: count + 1]) in group for count in range(len(parts)))


def verify_generation(
    store: Store, generation_id: str, *, expected_registration_sha256: str | None = None, workers: int | None = None, cancel: Cancellable | None = None
) -> dict[str, Any]:
    """Check `generations/<name>` (the first 16 characters of `generation_id`) completely: registration, id, every listed file, no unlisted file, no link.

    A directory is found by the prefix alone, so the registration's own full `generation_id` must equal
    the one asked for: another id sharing the prefix is `generation_id_mismatch`, never the asked generation.

    `workers` is the number of threads that hash the listed files (None: `parallel.DEFAULT_WORKERS`); `cancel`, when
    given, is polled between files and `Cancelled` ends the call. Neither changes the result.

    `expected_registration_sha256`, when given, is the hash a selection recorded for
    the registration file; a different hash is `registration_hash_mismatch`.
    """
    store.require_exists()
    findings: list[dict[str, str]] = []
    if type(generation_id) is not str or HEX64.fullmatch(generation_id) is None:
        findings.append(_finding("generation_missing", store.generations_dir, f"{generation_id!r} is not a generation id"))
        return _result(generation_id, findings, 0, 0)
    directory = store.generation_path(generation_id)
    if not directory.is_dir():
        findings.append(_finding("generation_missing", directory, f"generation {generation_id} is not in the store"))
        return _result(generation_id, findings, 0, 0)
    lease = store.lease_path(generation_id)
    if not lease.is_file():
        findings.append(_finding("lease_missing", lease, f"generation {generation_id} has no lease file"))
    if is_link(directory):
        findings.append(_finding("link_in_generation", directory, f"the generation directory {generation_id} is a link (reparse point)"))
        return _result(generation_id, findings, 0, 0)
    present, links, unlistable = _scan(directory, findings)
    registration_path = directory / REGISTRATION_NAME
    if REGISTRATION_NAME not in present:
        if REGISTRATION_NAME not in links:  # a link is already a finding, and it is never read
            findings.append(_finding("registration_missing", registration_path, "the generation has no registration.json"))
        return _result(generation_id, findings, 0, 0)
    try:
        registration_size = os.stat(registration_path).st_size
    except OSError as error:
        findings.append(_finding("registration_unreadable", registration_path, f"registration.json cannot be inspected: {error}"))
        return _result(generation_id, findings, 0, 0)
    if registration_size > MAX_RECORD_BYTES:
        findings.append(_finding("registration_invalid", registration_path, f"registration.json has {registration_size} bytes, over the {MAX_RECORD_BYTES} limit; it was not read"))
        return _result(generation_id, findings, 0, 0)
    try:
        data = winfs.read_bytes_retrying(registration_path)
    except FileNotFoundError:
        findings.append(_finding("registration_missing", registration_path, "the generation has no registration.json"))
        return _result(generation_id, findings, 0, 0)
    except OSError as error:
        findings.append(_finding("registration_unreadable", registration_path, f"registration.json cannot be read: {error}"))
        return _result(generation_id, findings, 0, 0)
    registration_sha256 = sha256_bytes(data)
    if expected_registration_sha256 is not None and registration_sha256 != expected_registration_sha256:
        findings.append(_finding("registration_hash_mismatch", registration_path, f"registration.json hashes to {registration_sha256}, the selection recorded {expected_registration_sha256}"))
    try:
        document = json.loads(data.decode("utf-8"))
    except (ValueError, RecursionError) as error:
        findings.append(_finding("registration_invalid", registration_path, f"registration.json is not valid JSON: {error}"))
        return _result(generation_id, findings, 0, 0, registration_sha256)
    try:
        validate("registration", document)
    except RecordError as error:
        if error.reason != "generation_id_mismatch":
            findings.append(_finding("registration_invalid", registration_path, f"registration.json fails validation: {error.reason} at {error.path or '(root)'}"))
            return _result(generation_id, findings, 0, 0, registration_sha256)
        findings.append(_finding("generation_id_mismatch", registration_path, f"the registration's generation_id does not recompute (it is {compute_generation_id(document)})"))
    else:
        if document["generation_id"] != compute_generation_id(document):  # a validator that skipped the check must not hide it
            findings.append(_finding("generation_id_mismatch", registration_path, "the registration's generation_id does not recompute"))
        elif data != canonical_bytes(document) + b"\n":
            findings.append(_finding("registration_invalid", registration_path, "registration.json is not in canonical form (canonical bytes and one newline)"))
    if document["generation_id"] != generation_id:
        findings.append(_finding("generation_id_mismatch", registration_path, f"the registration is for generation {document['generation_id']}, but it sits in {directory}, the directory of generation {generation_id}"))

    listed = {entry["path"] for entry in document["files"]}

    def check_file(entry: dict[str, Any]) -> tuple[list[dict[str, str]], int | None]:
        """The findings for one listed file, and its size when it was found (it then counts as checked). Read-only; runs on a worker thread."""
        relative = entry["path"]
        path = present.get(relative)
        if path is None:
            if _under(relative, links):
                return [], None  # reported as a link; nothing under a link is looked at
            if not _under(relative, unlistable):
                return [_finding("file_missing", directory.joinpath(*relative.split("/")), f"{relative} is listed but absent")], None
            path = directory.joinpath(*relative.split("/"))  # its directory cannot be listed, but the file itself may still be reachable
            if is_link(path):
                return [_finding("link_in_generation", path, f"{relative} is a link (reparse point); a generation holds no links")], None
        try:
            size = os.stat(path).st_size
        except (FileNotFoundError, NotADirectoryError):
            return [_finding("file_missing", path, f"{relative} is listed but absent")], None
        except OSError as error:
            return [_finding("file_missing", path, f"{relative} cannot be inspected: {error}")], None
        if size != entry["size"]:
            return [_finding("file_size_mismatch", path, f"{relative} has {size} bytes, the registration says {entry['size']}")], size
        try:
            _, found = hash_file(path)
        except OSError as error:
            return [_finding("file_missing", path, f"{relative} cannot be read: {error}")], size
        if found != entry["sha256"]:
            return [_finding("file_hash_mismatch", path, f"{relative} hashes to {found}, the registration says {entry['sha256']}")], size
        return [], size

    files = 0
    total = 0
    for entry_findings, size in run_ordered(document["files"], check_file, workers=workers, cancel=cancel):
        findings.extend(entry_findings)
        if size is not None:
            files += 1
            total += size
    for relative, path in present.items():
        if relative != REGISTRATION_NAME and relative not in listed:
            findings.append(_finding("unlisted_file", path, f"{relative} is in the generation but not in its registration"))
    return _result(generation_id, findings, files, total, registration_sha256)


def verify_selection(
    store: Store, which: str = "active", *, retries: int = 400, delay: float = 0.005, stats: winfs.ReplaceResult | None = None, workers: int | None = None, cancel: Cancellable | None = None
) -> dict[str, Any]:
    """Verify the generation that `active.json` (or `previous.json`) selects, and that its registration hash is the recorded one."""
    from content_importer.coordinator.selection import read_selection

    store.require_exists()
    if which not in ("active", "previous"):
        raise ValueError(f"which must be 'active' or 'previous', not {which!r}")
    path = store.active_path if which == "active" else store.previous_path
    try:
        selection = read_selection(path, retries=retries, delay=delay, stats=stats)
    except StoreError as error:
        if error.reason != "selection_corrupt":
            raise
        result = _result(None, [_finding("selection_corrupt", path, error.message)], 0, 0)
        result["which"] = which
        return result
    if selection is None:
        result = _result(None, [_finding("selection_missing", path, f"there is no {which}.json")], 0, 0)
        result["which"] = which
        return result
    result = verify_generation(store, selection["generation_id"], expected_registration_sha256=selection["registration_sha256"], workers=workers, cancel=cancel)
    result["which"] = which
    return result

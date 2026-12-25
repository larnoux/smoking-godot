"""The two selection files and activation (V1 contract sections 2 and 8, plan 7.2).

`active.json` and `previous.json` are each exactly `{schema, generation_id,
registration_sha256}`, written as `canonical_bytes(record) + b"\\n"` to a temporary
name beside the target, flushed, fsynced and then swapped in with
`winfs.atomic_replace`, so a reader sees the old file or the new one and never a
torn one. Activation order: verify the candidate, preserve a valid current selection
in `previous.json`, replace `active.json`. A corrupt current selection is never
copied into `previous.json`; a failed step leaves the old `active.json` byte for byte.
"""
from __future__ import annotations

import json
from pathlib import Path
from typing import Any

from content_importer.contracts.canonical import canonical_bytes
from content_importer.contracts.records import RecordError, validate
from content_importer.coordinator import faults, winfs
from content_importer.coordinator.events import ExitCode
from content_importer.coordinator.parallel import Cancellable
from content_importer.coordinator.store import Store, StoreError, check_hex64, write_file_replacing
from content_importer.coordinator.verify import verify_generation

SELECTION_SCHEMA = "sg.content.selection/1"


def selection_record(generation_id: str, registration_sha256: str) -> dict[str, str]:
    return {"schema": SELECTION_SCHEMA, "generation_id": generation_id, "registration_sha256": registration_sha256}


def selection_bytes(record: dict[str, Any]) -> bytes:
    return canonical_bytes(record) + b"\n"


def read_selection(path: str | Path, *, retries: int = 400, delay: float = 0.005, stats: winfs.ReplaceResult | None = None) -> dict[str, Any] | None:
    """The selection record in `path`, None when the file is absent.

    A file that cannot be parsed or validated (including a torn one) is
    `StoreError(5, "selection_corrupt")`. A refused open (a replace in progress,
    Windows error 32 or 5) is retried up to `retries` times and counted in `stats`;
    if it never opens it is `StoreError(6, "selection_busy")`, which is not
    corruption.
    """
    path = Path(path)
    try:
        data = winfs.read_bytes_retrying(path, retries=retries, delay=delay, result=stats)
    except FileNotFoundError:
        return None
    except OSError as error:
        raise StoreError(ExitCode.BUSY, "selection_busy", f"{path} cannot be opened: {error}", path=str(path), winerror=getattr(error, "winerror", None)) from error
    try:
        document = json.loads(data.decode("utf-8"))
    except (ValueError, RecursionError) as error:
        raise StoreError(ExitCode.INTEGRITY, "selection_corrupt", f"{path} is not valid JSON: {error}", path=str(path)) from error
    try:
        validate("selection", document)
    except RecordError as error:
        raise StoreError(ExitCode.INTEGRITY, "selection_corrupt", f"{path} fails validation: {error.reason} at {error.path or '(root)'}", path=str(path), record_reason=error.reason) from error
    return document


def activate(store: Store, generation_id: str, *, retries: int = 400, delay: float = 0.005, workers: int | None = None, cancel: Cancellable | None = None) -> None:
    """Make `generation_id` the active generation. Requires the store lock.

    The candidate is verified completely first (`generation_missing` exit 3,
    `lease_missing` exit 5 or `generation_verification_failed` exit 5, with the old selection untouched).
    Activating the generation that is already active is a no-op and leaves
    `previous.json` alone. Otherwise a valid current selection whose generation still
    verifies is written to `previous.json`, and then `active.json` is replaced. A
    replace that never succeeds within `retries` attempts is `activation_io_failed`,
    exit 6, with `active.json` as it was.

    The verifications (the candidate's, and the current selection's before it is kept as
    `previous`) hash their files on `workers` threads (None: `parallel.DEFAULT_WORKERS`);
    `cancel` is polled between files, before anything is written.
    """
    store.require_lock()
    check_hex64(generation_id, "generation_id")
    report = verify_generation(store, generation_id, workers=workers, cancel=cancel)
    if not report["ok"]:
        codes = [finding["code"] for finding in report["findings"]]
        if codes == ["generation_missing"]:
            raise StoreError(ExitCode.INPUT, "generation_missing", f"generation {generation_id} is not in the store", findings=report["findings"])
        if codes == ["lease_missing"]:  # V1 does not repair: the lease is not created here
            raise StoreError(ExitCode.INTEGRITY, "lease_missing", f"generation {generation_id} has no lease file; the selection was not changed", path=report["findings"][0]["path"], findings=report["findings"])
        raise StoreError(ExitCode.INTEGRITY, "generation_verification_failed", f"generation {generation_id} does not verify; the selection was not changed", findings=report["findings"])
    try:
        candidate = selection_record(generation_id, report["registration_sha256"])  # the hash of the bytes that were just verified: no second read
        validate("selection", candidate)
    except (KeyError, RecordError) as error:
        raise StoreError(ExitCode.INTERNAL, "activation_selection_invalid", f"cannot form the selection for {generation_id}: {error!r}") from error

    try:
        current = read_selection(store.active_path, retries=retries, delay=delay)
    except StoreError as error:
        if error.reason == "selection_busy":
            raise StoreError(ExitCode.BUSY, "activation_io_failed", f"{store.active_path} stays unreadable while another process holds it; the selection was not changed", path=str(store.active_path)) from error
        if error.reason != "selection_corrupt":
            raise
        current = None  # a corrupt current selection is never preserved as `previous`
    if current == candidate:
        return  # already the active selection: nothing to write, previous.json untouched

    if current is not None and _selection_is_valid(store, current, workers=workers, cancel=cancel):
        try:
            write_file_replacing(store.previous_path, selection_bytes(current), retries=retries, delay=delay)
            faults.fault("after_previous_write")
        except OSError as error:
            raise StoreError(ExitCode.BUSY, "activation_io_failed", f"cannot write {store.previous_path}: {error}", path=str(store.previous_path), winerror=getattr(error, "winerror", None)) from error
    try:
        write_file_replacing(store.active_path, selection_bytes(candidate), retries=retries, delay=delay)
        faults.fault("after_active_write")
    except OSError as error:
        raise StoreError(ExitCode.BUSY, "activation_io_failed", f"cannot replace {store.active_path}: {error}", path=str(store.active_path), winerror=getattr(error, "winerror", None)) from error


def _selection_is_valid(store: Store, selection: dict[str, Any], *, workers: int | None = None, cancel: Cancellable | None = None) -> bool:
    """True if the selection's generation exists and verifies completely against the recorded registration hash."""
    return verify_generation(store, selection["generation_id"], expected_registration_sha256=selection["registration_sha256"], workers=workers, cancel=cancel)["ok"]

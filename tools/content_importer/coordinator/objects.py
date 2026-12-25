"""Immutable content-addressed objects: `<store>/objects/sha256/<hex64>` (V1 contract section 8, plan 6.3).

An object is published by renaming a verified temporary file onto its digest name
without clobbering. A name that already exists is re-hashed: equal bytes are reuse.
Published objects are read-only.

Installed files are hard links to their objects (V1 contract section 8), so an object's bytes,
attributes and times are also those of the installed files that share it: nothing here ever opens
an existing object for writing, sets its times or clears its read-only attribute. A name that
exists and does not hash to itself (damage: a flipped byte in an installed file is a flipped byte
here) is REPLACED, not repaired: the verified new file takes the name in one call
(`winfs.replace_file`), so the damaged file keeps its bytes under the names that still share it, and
a process holding the damaged file open makes the replacement a named failure with the object
untouched. A name that exists and cannot be read at all is still `cache_object_corrupt`.
"""
from __future__ import annotations

import hashlib
import os
import stat
import time
from pathlib import Path
from typing import NamedTuple

from content_importer.contracts.canonical import sha256_file
from content_importer.coordinator import faults, winfs
from content_importer.coordinator.events import ExitCode
from content_importer.coordinator.store import Store, StoreError, check_hex64, remove_file, unique_name

CHUNK = 1 << 20


def copy_hashed(source: Path | str, destination: Path | str) -> tuple[int, str]:
    """Copy `source` to a new file `destination` (refusing an existing one), hashing the bytes as they pass; flush and fsync.

    Returns `(size, sha256)` of the bytes written. The destination is closed when the call returns.
    """
    digest = hashlib.sha256()
    size = 0
    with open(source, "rb") as reader, open(destination, "xb") as writer:
        while True:
            block = reader.read(CHUNK)
            if not block:
                break
            size += len(block)
            digest.update(block)
            writer.write(block)
        writer.flush()
        os.fsync(writer.fileno())
    return size, digest.hexdigest()


def hash_file(path: Path | str) -> tuple[int, str]:
    """(size, sha256) of a file, read in chunks."""
    return sha256_file(Path(path))


EXISTING_READ_ATTEMPTS = 500  # about five seconds in all
EXISTING_READ_DELAY = 0.01


def _hash_published(path: Path | str) -> tuple[int, str]:
    """`hash_file` of an object that was published an instant ago, perhaps by another thread of this very run.

    The thread that lost the no-clobber rename opens the winner's object at once, and Windows refuses that open
    with a plain permission error for a moment (measured: about one race in thirty, for a few milliseconds, with
    no Windows error code on the exception) while the winner's rename completes. Only a `PermissionError` is
    retried, a bounded number of times; a missing file or any other failure is raised at once, and a refusal
    that never ends is raised as it is.
    """
    for attempt in range(EXISTING_READ_ATTEMPTS):
        try:
            return hash_file(path)
        except PermissionError:
            if attempt == EXISTING_READ_ATTEMPTS - 1:
                raise
            time.sleep(EXISTING_READ_DELAY)
    raise AssertionError("unreachable")


class StoredObject(NamedTuple):
    """What `ObjectStore.store_file` did: the object's size and digest, and whether this call published it (False: it was already there).

    `replaced` is True when the name held a damaged file and this call put the verified file in its place (`published` is then True too).
    """

    size: int
    sha256: str
    published: bool
    replaced: bool = False


class ObjectStore:
    def __init__(self, store: Store) -> None:
        self.store = store

    def path_of(self, sha256: str) -> Path:
        return self.store.objects_dir / check_hex64(sha256, "sha256")

    def has(self, sha256: str) -> bool:
        """True if a file exists under this digest. Says nothing about its bytes; `verify` does."""
        self.store.require_exists()
        return self.path_of(sha256).is_file()

    def verify(self, sha256: str) -> bool:
        """True if the object exists and its bytes hash to its name."""
        self.store.require_exists()
        path = self.path_of(sha256)
        try:
            return hash_file(path)[1] == sha256
        except (FileNotFoundError, NotADirectoryError, IsADirectoryError, PermissionError):
            return False

    def put_file(self, source: Path | str) -> tuple[int, str]:
        """Copy `source` into the store and return `(size, sha256)`. Requires the store lock.

        `store_file`, then the fault point `after_object_publish` when this call published the
        object (not when the name was already there).
        """
        stored = self.store_file(source)
        if stored.published:
            faults.fault("after_object_publish")
        return stored.size, stored.sha256

    def store_file(self, source: Path | str) -> StoredObject:
        """Copy `source` into the store; the object is durable, verified and published when this returns. Requires the store lock.

        The copy goes to a unique temporary name inside `objects_dir` (the same
        volume), hashed as it is written, flushed and fsynced; then it is renamed onto
        its digest name without clobbering. If the name exists it is re-hashed: a
        match removes the temporary and reuses the object (`published` is False); a
        file of the wrong size or bytes is replaced by the temporary in one call
        (`published` and `replaced` are True), never written to; one that cannot be read
        raises `cache_object_corrupt` naming the path. A replacement refused because a
        process holds the damaged file open raises the `PermissionError` of
        `winfs.replace_file` (a publish turns it into `artifact_publish_failed`, exit 6)
        and leaves the object as it was. No temporary file survives a failure that
        Python can see.

        It fires no fault point, so it can run on a worker thread: several calls may run
        at once, including two for the same digest (one wins the rename, the other
        verifies the winner's object, as a second publish of a duplicate always did).
        `put_file` is the call that fires the fault.
        """
        self.store.require_lock()
        objects = self.store.objects_dir
        objects.mkdir(parents=True, exist_ok=True)
        temporary = objects / f".tmp-{unique_name()}"
        try:
            try:
                size, sha256 = copy_hashed(source, temporary)
            except FileNotFoundError as error:
                if not os.path.exists(source):
                    raise StoreError(ExitCode.INPUT, "object_source_missing", f"cannot read {source} to store it", path=str(source)) from error
                raise
            target = self.path_of(sha256)
            os.chmod(temporary, stat.S_IREAD)
            try:
                winfs.rename_no_clobber(temporary, target)
            except FileExistsError:
                if self._existing_is_intact(target, sha256, size):
                    return StoredObject(size, sha256, False)  # identical bytes already published: reuse
                winfs.replace_file(temporary, target)  # damaged: the name gets a new file; the old one is not written, renamed or deleted
                return StoredObject(size, sha256, True, True)
            return StoredObject(size, sha256, True)
        finally:
            remove_file(temporary)

    def _existing_is_intact(self, target: Path, sha256: str, size: int) -> bool:
        """True if the file at `target` has this size and hashes to `sha256`, False if it has other bytes; `cache_object_corrupt` if it cannot be read."""
        try:
            found_size, found = _hash_published(target)
        except OSError as error:
            raise StoreError(ExitCode.INTEGRITY, "cache_object_corrupt", f"object {target} exists but cannot be read: {error}", path=str(target)) from error
        return found == sha256 and found_size == size

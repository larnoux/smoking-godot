"""The content store: its layout, its lock and its errors (V1 contract section 8, plan 7.1 and 7.2).

```text
<store>/store.lock  .gdignore  README.txt  objects/sha256/<hex64>  artifacts/<build_key>.json  staging/<run_id>/
        quarantine/  leases/<generation_id>.lock  generations/<generation_dir_name>/{registration.json, files/...}
        active.json  previous.json  reports/<run_id>.json  checked/<generation_dir_name>.json (written by the game only)
```

`<generation_id>` is the full 64 hex digits everywhere it is a name or a value (the lease, the
registration, the selections, the reports); only the directory under `generations/` is named by
its first `GENERATION_DIR_CHARS` characters (`generation_dir_name`), so that an installed file
stays inside Windows' path limit under an ordinary store path. The registration inside the
directory carries the full id, and every reader compares it with the id it asked for.

Every mutation happens under `Store.lock()`, an exclusive kernel handle on `store.lock`:
a second holder, in this process or another, fails at once with `store_busy` (exit 6);
nobody waits, steals, or reads a process id or a file age; a process that dies
releases the handle. A store whose directory does not exist is a valid `Store`
object (`exists()` is false); read-only operations on it raise `store_missing`
(exit 3) and create nothing.
"""
from __future__ import annotations

import contextlib
import os
import re
import uuid
from pathlib import Path
from typing import Any

from content_importer.coordinator import faults, winfs
from content_importer.coordinator.events import CommandError, ExitCode

HEX64 = re.compile(r"[0-9a-f]{64}")
MAX_RECORD_BYTES = 16 * 1024 * 1024  # a registration or an artifact record larger than this is refused unread
RUN_ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9_-]{0,63}")
GENERATION_DIR_CHARS = 16  # the length of a generation directory's name; the game's `ContentAbi.GENERATION_DIR_CHARS` is this number
# An `import` into a store whose absolute root is longer than this is refused (`store_path_too_long`, `importer.require_store_path`).
# Measured on the real import (tests/content_importer/test_store_path_budget.py): the longest path it writes is 152 characters
# below the store root (the models node's scratch directory, with a default 16-digit run id); 259 - 8 (margin) - 1 (separator) - 152 = 98,
# rounded down to a multiple of 4.
IMPORT_DEEPEST_PATH_CHARS = 152
STORE_ROOT_MAX_CHARS = 96
DEFAULT_RUN_ID_CHARS = 16  # the length of a generated run id (`os.urandom(8).hex()`); every character of a longer `--run-id` lowers the root limit by one


# The note `ensure_layout` leaves at the store root for a person who finds the folder. ASCII, LF; outside every generation and read by no check.
README_TEXT = (
    "This folder holds the game content of the Smokin' Guns Godot port.\n"
    "\n"
    "The content setup built it from your own copy of Smokin' Guns 1.1. The game reads it from here every time it starts.\n"
    "\n"
    "This folder can be deleted while the game is not running. You then have to set the content up again before the game can start.\n"
    "\n"
    "The files in here must not be edited, moved or added to. A changed file is refused when the game starts.\n"
)


class StoreError(CommandError):
    """A store failure: `exit_code`, a stable `reason`, a message and `details`."""


@contextlib.contextmanager
def io_guard(reason: str, what: str):
    """Turn an OSError inside the block (a full disk, a refused rename) into `StoreError(6, reason)`; a StoreError passes through."""
    try:
        yield
    except StoreError:
        raise
    except OSError as error:
        raise StoreError(ExitCode.BUSY, reason, f"{what}: {error}", errno=getattr(error, "errno", None), winerror=getattr(error, "winerror", None)) from error


def check_hex64(value: Any, what: str) -> str:
    if type(value) is not str or HEX64.fullmatch(value) is None:
        raise StoreError(ExitCode.INTERNAL, "invalid_identifier", f"{what} is not 64 lowercase hex digits: {value!r}", what=what)
    return value


def generation_dir_name(generation_id: str) -> str:
    """The name of `generations/<name>` for a generation: the first `GENERATION_DIR_CHARS` characters of its 64-hex id."""
    return check_hex64(generation_id, "generation_id")[:GENERATION_DIR_CHARS]


def unique_name() -> str:
    """A random token for temporary names (never inside a record that is hashed or installed)."""
    return uuid.uuid4().hex[:16]


def remove_file(path: Path | str) -> None:
    """Remove the NAME `path` if it exists; never raises for an absent file.

    Published objects are read-only and an installed file is a hard link to its object (V1 contract section 8): the read-only
    attribute belongs to the file, not to the name, so clearing it to delete one name would make every other name writable.
    `winfs.delete_file` deletes a read-only name directly and leaves the attribute, the bytes and the times of the file alone.
    A directory tree is removed by `prune.remove_tree`, which does the same for every file in it (this module cannot import
    `prune`, which imports it); nothing in the importer clears a read-only attribute in order to delete.
    """
    try:
        winfs.delete_file(path)
    except FileNotFoundError:
        pass


def write_file_replacing(target: Path, data: bytes, *, retries: int = 400, delay: float = 0.005, result: winfs.ReplaceResult | None = None) -> winfs.ReplaceResult:
    """Write `data` to a unique temporary name beside `target`, flush, fsync, then replace `target` atomically.

    The temporary file is removed on any failure. OSError propagates: the caller
    decides which reason code a refused replace carries.
    """
    temporary = target.with_name(f".{target.name}.{unique_name()}.tmp")
    try:
        with open(temporary, "xb") as stream:
            stream.write(data)
            stream.flush()
            os.fsync(stream.fileno())
        return winfs.atomic_replace(temporary, target, retries=retries, delay=delay, result=result)
    except BaseException:
        remove_file(temporary)
        raise


class StoreLock:
    """The held lock: a context manager that releases the kernel handle on exit."""

    def __init__(self, store: "Store", handle: winfs.Handle) -> None:
        self._store = store
        self._handle: winfs.Handle | None = handle

    def release(self) -> None:
        handle, self._handle = self._handle, None
        if handle is not None:
            self._store._held = False
            handle.close()

    @property
    def held(self) -> bool:
        return self._handle is not None

    def __enter__(self) -> "StoreLock":
        return self

    def __exit__(self, *exc: Any) -> None:
        self.release()


class Store:
    def __init__(self, root: str | os.PathLike[str]) -> None:
        self.root = Path(root)
        self._held = False

    @property
    def objects_dir(self) -> Path:
        return self.root / "objects" / "sha256"

    @property
    def artifacts_dir(self) -> Path:
        return self.root / "artifacts"

    @property
    def staging_dir(self) -> Path:
        return self.root / "staging"

    @property
    def quarantine_dir(self) -> Path:
        return self.root / "quarantine"

    @property
    def leases_dir(self) -> Path:
        return self.root / "leases"

    @property
    def generations_dir(self) -> Path:
        return self.root / "generations"

    @property
    def reports_dir(self) -> Path:
        return self.root / "reports"

    @property
    def active_path(self) -> Path:
        return self.root / "active.json"

    @property
    def previous_path(self) -> Path:
        return self.root / "previous.json"

    @property
    def lock_path(self) -> Path:
        return self.root / "store.lock"

    @property
    def gdignore_path(self) -> Path:
        return self.root / ".gdignore"

    @property
    def readme_path(self) -> Path:
        return self.root / "README.txt"

    @property
    def checked_dir(self) -> Path:
        """`checked/`: the game's verified stamps (section 12). The importer creates nothing there; `prune` removes the stamp of a generation it removes."""
        return self.root / "checked"

    def exists(self) -> bool:
        return self.root.is_dir()

    def require_exists(self) -> None:
        """Read-only operations call this first: a missing store is `store_missing`, exit 3, and nothing is created."""
        if not self.exists():
            raise StoreError(ExitCode.INPUT, "store_missing", f"no content store at {self.root}", path=str(self.root))

    def require_lock(self) -> None:
        """Every mutation calls this first. It checks that this object holds the lock, not that no one else does."""
        if not self._held:
            raise StoreError(ExitCode.INTERNAL, "store_not_locked", "the store lock must be held for this operation", path=str(self.root))

    def lock(self) -> StoreLock:
        """Take the exclusive store lock now, or raise `store_busy` (exit 6) without waiting.

        The store directory is created if it does not exist, because the lock file
        lives in it. The lock is not re-entrant: a second `lock()` on the same store,
        in this process or another, is `store_busy` as well.
        """
        try:
            self.root.mkdir(parents=True, exist_ok=True)
            handle = winfs.open_lock_file(self.lock_path)
        except winfs.WinFsError as error:
            if error.code in (winfs.ERROR_SHARING_VIOLATION, winfs.ERROR_LOCK_VIOLATION):
                raise StoreError(ExitCode.BUSY, "store_busy", f"another process holds the store lock at {self.lock_path}", path=str(self.lock_path)) from error
            raise StoreError(ExitCode.INTERNAL, "store_lock_failed", f"cannot open the store lock {self.lock_path}: {error}", path=str(self.lock_path)) from error
        except OSError as error:
            raise StoreError(ExitCode.INTERNAL, "store_lock_failed", f"cannot create the store directory {self.root}: {error}", path=str(self.root)) from error
        lock = StoreLock(self, handle)
        self._held = True
        try:
            faults.fault("after_lock")
        except OSError as error:
            lock.release()
            raise StoreError(ExitCode.BUSY, "store_io_failed", f"after taking the store lock: {error}", errno=getattr(error, "errno", None)) from error
        except BaseException:
            lock.release()
            raise
        return lock

    def ensure_layout(self) -> None:
        """Create every directory of the layout, including the empty `leases/` and `quarantine/`, an empty `.gdignore` and a `README.txt` at the root. Requires the lock.

        The `.gdignore` keeps a Godot editor scan from writing `.import` files into the installed generations when the
        store sits inside a Godot project (an unlisted file in a generation is damage). It is created exclusively and an
        existing one is left alone. It lives at the root, outside every generation, and nothing reads the root's listing.

        `README.txt` (`README_TEXT`) is written the same way, only when absent: a note, in plain words, for a person who finds the folder.
        It is outside every generation and read by no check; an edited one is left as it is.
        """
        self.require_lock()
        for directory in (self.objects_dir, self.artifacts_dir, self.staging_dir, self.quarantine_dir, self.leases_dir, self.generations_dir, self.reports_dir):
            directory.mkdir(parents=True, exist_ok=True)
        with io_guard("store_io_failed", f"creating {self.gdignore_path}"):
            try:
                with open(self.gdignore_path, "xb"):
                    pass
            except FileExistsError:
                pass
        with io_guard("store_io_failed", f"creating {self.readme_path}"):
            try:
                with open(self.readme_path, "xb") as stream:
                    stream.write(README_TEXT.encode("ascii"))
            except FileExistsError:
                pass

    def lease_path(self, generation_id: str) -> Path:
        return self.leases_dir / f"{check_hex64(generation_id, 'generation_id')}.lock"

    def generation_path(self, generation_id: str) -> Path:
        """`generations/<first 16 characters of the id>`. Another id with the same 16 characters maps to the same directory: the registration inside is what names the generation."""
        return self.generations_dir / generation_dir_name(generation_id)

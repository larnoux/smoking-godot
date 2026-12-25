"""Windows primitives for the store (plan 6.3, 7.2), through ctypes only.

- `open_shared_read` / `open_exclusive`: kernel handles via CreateFileW. An
  exclusive open is `dwShareMode = 0`; it fails with ERROR_SHARING_VIOLATION (32)
  while any other handle to the file is open.
- `atomic_replace`: same-volume replacement of a file by a complete one
  (`os.replace` is MoveFileExW with MOVEFILE_REPLACE_EXISTING), with a bounded
  retry on the sharing errors a reader's open handle causes, and a record of
  which Windows error codes were seen.
- `open_lock_file`: creates the file if needed and takes it with `dwShareMode = 0`
  (the store lock of plan 7.2: a second holder fails at once, a dead holder's handle
  is closed by the kernel).
- `rename_no_clobber`: MoveFileExW without MOVEFILE_REPLACE_EXISTING, for files and
  directories; an existing destination is `FileExistsError`, never overwritten.
- `read_bytes_retrying`: a whole-file read that retries the short sharing refusals a
  concurrent atomic replace causes, and counts them.
- `delete_file` and `replace_file`: removing and replacing a file NAME without ever touching the file's
  attributes or times (V1 contract section 8, "Installed files are hard links"). The read-only attribute
  and the times live on the file, not on the name, so a name that shares its file with others (an installed
  file and its object) must never be deleted by "clear read-only, delete": that leaves every other name
  writable. Both calls use `SetFileInformationByHandle` with the `Ex` information classes and the
  `IGNORE_READONLY_ATTRIBUTE` flag (Windows 10 1809 and later), which act on a read-only name directly.
- `supports_safe_link_delete`: a run-time proof, on the volume the store is on, that a hard link can be made
  and that deleting one name leaves the other read-only with its bytes and time.
- `JobObject`: a job with JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE, so children die
  with the coordinator.
"""
from __future__ import annotations

import ctypes
import os
import stat
import time
from ctypes import wintypes
from typing import Any

if os.name != "nt":  # pragma: no cover - the importer is Windows-only
    raise ImportError("winfs is Windows-only")

_k32 = ctypes.WinDLL("kernel32", use_last_error=True)

GENERIC_READ = 0x80000000
FILE_SHARE_READ = 0x1
FILE_SHARE_WRITE = 0x2
FILE_SHARE_DELETE = 0x4
GENERIC_WRITE = 0x40000000
OPEN_EXISTING = 3
OPEN_ALWAYS = 4
MOVEFILE_WRITE_THROUGH = 0x8
FILE_ATTRIBUTE_NORMAL = 0x80
INVALID_HANDLE = ctypes.c_void_p(-1).value

ERROR_FILE_NOT_FOUND = 2
ERROR_PATH_NOT_FOUND = 3
ERROR_ACCESS_DENIED = 5
ERROR_SHARING_VIOLATION = 32
ERROR_LOCK_VIOLATION = 33
ERROR_FILE_EXISTS = 80
ERROR_ALREADY_EXISTS = 183

DELETE = 0x00010000
FILE_FLAG_BACKUP_SEMANTICS = 0x02000000
JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE = 0x2000
JOB_OBJECT_EXTENDED_LIMIT_INFORMATION_CLASS = 9
PROCESS_SET_QUOTA = 0x0100
PROCESS_TERMINATE = 0x0001
PROCESS_QUERY_LIMITED_INFORMATION = 0x1000
STILL_ACTIVE = 259

_k32.CreateFileW.argtypes = [wintypes.LPCWSTR, wintypes.DWORD, wintypes.DWORD, ctypes.c_void_p, wintypes.DWORD, wintypes.DWORD, ctypes.c_void_p]
_k32.CreateFileW.restype = ctypes.c_void_p
_k32.MoveFileExW.argtypes = [wintypes.LPCWSTR, wintypes.LPCWSTR, wintypes.DWORD]
_k32.MoveFileExW.restype = wintypes.BOOL
_k32.CloseHandle.argtypes = [ctypes.c_void_p]
_k32.CloseHandle.restype = wintypes.BOOL
_k32.CreateJobObjectW.argtypes = [ctypes.c_void_p, wintypes.LPCWSTR]
_k32.CreateJobObjectW.restype = ctypes.c_void_p
_k32.SetInformationJobObject.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_void_p, wintypes.DWORD]
_k32.SetInformationJobObject.restype = wintypes.BOOL
_k32.AssignProcessToJobObject.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
_k32.AssignProcessToJobObject.restype = wintypes.BOOL
_k32.TerminateJobObject.argtypes = [ctypes.c_void_p, wintypes.UINT]
_k32.TerminateJobObject.restype = wintypes.BOOL
_k32.OpenProcess.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
_k32.OpenProcess.restype = ctypes.c_void_p
_k32.GetExitCodeProcess.argtypes = [ctypes.c_void_p, ctypes.POINTER(wintypes.DWORD)]
_k32.GetExitCodeProcess.restype = wintypes.BOOL


_plain_k32 = ctypes.WinDLL("kernel32")  # no use_last_error: reads the thread's own last error, e.g. after a failed Python open()


def last_error() -> int:
    """GetLastError() of this thread. Right after a failed `open()` it holds the Windows code behind the errno."""
    return _plain_k32.GetLastError()


class WinFsError(OSError):
    """An OSError that carries the Windows error code in `.winerror`."""

    def __init__(self, code: int, what: str) -> None:
        super().__init__(0, f"{what}: Windows error {code}")
        self.winerror = code
        self.code = code


class Handle:
    """A kernel file handle, closed on exit from the `with` block."""

    def __init__(self, value: int) -> None:
        self.value: int | None = value

    def close(self) -> None:
        if self.value is not None:
            _k32.CloseHandle(self.value)
            self.value = None

    def __enter__(self) -> "Handle":
        return self

    def __exit__(self, *exc: Any) -> None:
        self.close()


def _open(path: str, share: int) -> Handle:
    value = _k32.CreateFileW(path, GENERIC_READ, share, None, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, None)
    if value is None or value == INVALID_HANDLE:
        raise WinFsError(ctypes.get_last_error(), f"CreateFileW({path})")
    return Handle(value)


def open_shared_read(path: str | os.PathLike[str]) -> Handle:
    """An ordinary read handle, as the C runtime's fopen gives one: others may read and write, none may delete or rename."""
    return _open(os.fspath(path), FILE_SHARE_READ | FILE_SHARE_WRITE)


def open_deny_write(path: str | os.PathLike[str]) -> Handle:
    """A read handle that lets others read but not write, delete or rename the file while it is held.

    This is how a run pins a source archive: no copy is made, and the bytes hashed
    under the handle are the bytes every later reader of that run sees. It fails
    with ERROR_SHARING_VIOLATION (32) while another process holds a write handle.
    """
    return _open(os.fspath(path), FILE_SHARE_READ)


def open_exclusive(path: str | os.PathLike[str]) -> Handle:
    """dwShareMode = 0: succeeds only if no other handle to the file is open."""
    return _open(os.fspath(path), 0)


def open_lock_file(path: str | os.PathLike[str]) -> Handle:
    """Create `path` if absent and open it for read and write with dwShareMode = 0.

    Fails with ERROR_SHARING_VIOLATION (32) while any other handle to the file is
    open, in this process or another. The file's content is irrelevant: the lock is
    the open handle, and the kernel closes it when its process ends.
    """
    value = _k32.CreateFileW(os.fspath(path), GENERIC_READ | GENERIC_WRITE, 0, None, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, None)
    if value is None or value == INVALID_HANDLE:
        raise WinFsError(ctypes.get_last_error(), f"CreateFileW({os.fspath(path)})")
    return Handle(value)


def rename_no_clobber(source: str | os.PathLike[str], target: str | os.PathLike[str], *, retries: int = 100, delay: float = 0.01, result: ReplaceResult | None = None) -> ReplaceResult:
    """Rename a file or directory to `target` (same volume) without ever replacing something.

    An existing `target` raises FileExistsError at once and is left untouched. A
    sharing refusal (error 5 or 32 while some other process holds a handle) is retried
    a bounded number of times, then raised. MOVEFILE_WRITE_THROUGH is documented only
    for the copy-and-delete case of a move between volumes; for a rename on one volume
    it is kept as harmless, and nothing here claims that the rename survives a power
    cut (contract section 12).
    """
    result = result or ReplaceResult()
    src, dst = os.fspath(source), os.fspath(target)
    last: OSError | None = None
    for _ in range(max(1, retries)):
        result.attempts += 1
        if _k32.MoveFileExW(src, dst, MOVEFILE_WRITE_THROUGH):
            return result
        code = ctypes.get_last_error()
        if code in (ERROR_ALREADY_EXISTS, ERROR_FILE_EXISTS) or os.path.lexists(dst):
            error = FileExistsError(17, f"{dst} already exists (Windows error {code})")
            error.winerror = code
            raise error
        if code in (ERROR_ACCESS_DENIED, ERROR_SHARING_VIOLATION, ERROR_LOCK_VIOLATION):
            result.error_codes[code] = result.error_codes.get(code, 0) + 1
            last = WinFsError(code, f"MoveFileExW({src} -> {dst})")
            time.sleep(delay)
            continue
        raise WinFsError(code, f"MoveFileExW({src} -> {dst})")
    assert last is not None
    raise last


def read_bytes_retrying(path: str | os.PathLike[str], *, retries: int = 400, delay: float = 0.005, result: ReplaceResult | None = None) -> bytes:
    """The whole file, retrying a bounded number of times while a replace of it refuses the open.

    A missing file raises FileNotFoundError at once. A refused open (error 5, 32 or 33)
    is counted in `result.error_codes` and retried; exhausting the budget raises the
    last error.
    """
    result = result or ReplaceResult()
    last: OSError | None = None
    for _ in range(max(1, retries)):
        result.attempts += 1
        try:
            with open(path, "rb") as stream:
                return stream.read()
        except FileNotFoundError:
            raise
        except PermissionError as error:
            code = getattr(error, "winerror", None) or ERROR_ACCESS_DENIED
            last = error
        except OSError as error:
            code = getattr(error, "winerror", None)
            if code not in (ERROR_SHARING_VIOLATION, ERROR_LOCK_VIOLATION):
                raise
            last = error
        result.error_codes[code] = result.error_codes.get(code, 0) + 1
        time.sleep(delay)
    assert last is not None
    raise last


class ReplaceResult:
    def __init__(self) -> None:
        self.attempts = 0
        self.error_codes: dict[int, int] = {}


def atomic_replace(source: str | os.PathLike[str], target: str | os.PathLike[str], *, retries: int = 400, delay: float = 0.005, result: ReplaceResult | None = None) -> ReplaceResult:
    """Replace `target` by the complete file `source` (same volume), retrying a bounded number of times.

    A reader that holds the target open without FILE_SHARE_DELETE makes the
    replacement fail with ERROR_ACCESS_DENIED or ERROR_SHARING_VIOLATION. Those
    are retried; any other failure is raised at once, and exhausting the retries
    raises the last error so the caller can report a busy store (exit 6).
    """
    result = result or ReplaceResult()
    last: OSError | None = None
    for _ in range(max(1, retries)):
        result.attempts += 1
        try:
            os.replace(source, target)
            return result
        except PermissionError as error:
            code = getattr(error, "winerror", None) or ERROR_ACCESS_DENIED
            result.error_codes[code] = result.error_codes.get(code, 0) + 1
            last = error
            time.sleep(delay)
        except OSError as error:
            code = getattr(error, "winerror", None)
            if code in (ERROR_SHARING_VIOLATION, ERROR_LOCK_VIOLATION):
                result.error_codes[code] = result.error_codes.get(code, 0) + 1
                last = error
                time.sleep(delay)
                continue
            raise
    assert last is not None
    raise last


FILE_FLAG_OPEN_REPARSE_POINT = 0x00200000
FILE_DISPOSITION_INFO_EX = 21  # FILE_INFO_BY_HANDLE_CLASS: FileDispositionInfoEx
FILE_RENAME_INFO_EX = 22  # FileRenameInfoEx
DISPOSITION_DELETE = 0x1
DISPOSITION_POSIX_SEMANTICS = 0x2
DISPOSITION_IGNORE_READONLY = 0x10
RENAME_REPLACE_IF_EXISTS = 0x1
RENAME_POSIX_SEMANTICS = 0x2
RENAME_IGNORE_READONLY = 0x40
ERROR_INVALID_PARAMETER = 87
SHARE_ALL = FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE
FILE_ATTRIBUTE_READONLY = 0x1

_k32.SetFileInformationByHandle.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_void_p, wintypes.DWORD]
_k32.SetFileInformationByHandle.restype = wintypes.BOOL


class _RenameInfoHeader(ctypes.Structure):
    """The fixed part of FILE_RENAME_INFO; the name follows `FileNameLength` directly (at `FileNameLength.offset + 4`, whatever the pointer size)."""

    _fields_ = [("Flags", wintypes.DWORD), ("RootDirectory", ctypes.c_void_p), ("FileNameLength", wintypes.DWORD)]


def _name_error(code: int, what: str) -> OSError:
    """The OSError a failed call should raise: the kinds the callers already handle (absent, refused) keep their Python types, and carry the Windows code."""
    if code in (ERROR_FILE_NOT_FOUND, ERROR_PATH_NOT_FOUND):
        error: OSError = FileNotFoundError(2, f"{what}: Windows error {code}")
    elif code in (ERROR_ACCESS_DENIED, ERROR_SHARING_VIOLATION, ERROR_LOCK_VIOLATION):
        error = PermissionError(13, f"{what}: Windows error {code}")
    else:
        return WinFsError(code, what)
    error.winerror = code
    return error


def _open_for_change(path: str) -> Handle:
    value = _k32.CreateFileW(path, DELETE, SHARE_ALL, None, OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, None)
    if value is None or value == INVALID_HANDLE:
        raise _name_error(ctypes.get_last_error(), f"CreateFileW({path}, DELETE)")
    return Handle(value)


def delete_file(path: str | os.PathLike[str]) -> None:
    """Delete the NAME `path` (a file, or a link as the link it is) without touching the read-only attribute or the times of the file behind it.

    `os.unlink` refuses a read-only file, and the usual remedy (`os.chmod` to clear the attribute, then unlink) clears the attribute of the
    FILE, so every other hard link to it, an object that an installed file shares bytes with, is left writable. This opens the name with DELETE
    access and sets the deletion disposition with `FILE_DISPOSITION_FLAG_IGNORE_READONLY_ATTRIBUTE`: nothing about the file changes but its
    link count. POSIX semantics is asked for first (the name is gone at once, as `DeleteFileW` does on current Windows) and dropped when the
    volume refuses it. An absent name is `FileNotFoundError`; a file another process has open without sharing delete is `PermissionError`
    (Windows error 32 or 5), as for `os.unlink`; both carry `.winerror`.
    """
    text = os.fspath(path)
    with _open_for_change(text) as handle:
        code = 0
        for flags in (DISPOSITION_DELETE | DISPOSITION_POSIX_SEMANTICS | DISPOSITION_IGNORE_READONLY, DISPOSITION_DELETE | DISPOSITION_IGNORE_READONLY):
            information = wintypes.DWORD(flags)
            if _k32.SetFileInformationByHandle(handle.value, FILE_DISPOSITION_INFO_EX, ctypes.byref(information), ctypes.sizeof(information)):
                return
            code = ctypes.get_last_error()
            if code != ERROR_INVALID_PARAMETER:
                break
        raise _name_error(code, f"delete {text}")


def replace_file(source: str | os.PathLike[str], target: str | os.PathLike[str]) -> None:
    """Make `target` the file `source` (same volume), replacing the file that is there as a NAME: `target` becomes a new file, and the old one is never written.

    The old file may be read-only and may have other names (a damaged object that an installed file shares); it keeps its bytes, times and
    attributes under those other names. One call, so no instant exists in which `target` is absent. Atomic like `os.replace`, but it does not
    stop at a read-only target. Raises `PermissionError` (Windows error 5 or 32) while another process has the old file open without sharing
    delete, with `.winerror`; the target is then untouched.
    """
    src, dst = os.fspath(source), os.fspath(target)
    name = dst.encode("utf-16-le")
    offset = _RenameInfoHeader.FileNameLength.offset + 4
    size = offset + len(name) + 2
    buffer = ctypes.create_string_buffer(size)
    header = _RenameInfoHeader.from_buffer(buffer)
    header.Flags = RENAME_REPLACE_IF_EXISTS | RENAME_POSIX_SEMANTICS | RENAME_IGNORE_READONLY
    header.FileNameLength = len(name)
    ctypes.memmove(ctypes.addressof(buffer) + offset, name, len(name))
    with _open_for_change(src) as handle:
        if not _k32.SetFileInformationByHandle(handle.value, FILE_RENAME_INFO_EX, buffer, size):
            raise _name_error(ctypes.get_last_error(), f"replace {dst} with {src}")


def supports_safe_link_delete(directory: str | os.PathLike[str]) -> bool:
    """True when, on the volume of `directory`, a hard link can be made and `delete_file` removes one name of a read-only file and leaves the other read-only with one link.

    Proved on the volume itself with two throw-away files in `directory` (removed again), once per assembly: a file system without hard links, or a
    Windows without the `Ex` information classes, answers False and the importer copies instead of linking.
    """
    token = os.urandom(4).hex()
    first, second = os.path.join(os.fspath(directory), f"probe-{token}-a"), os.path.join(os.fspath(directory), f"probe-{token}-b")
    try:
        with open(first, "xb") as stream:
            stream.write(b"x")
        os.chmod(first, stat.S_IREAD)
        os.link(first, second)
        delete_file(second)
        info = os.stat(first)
        return info.st_nlink == 1 and bool(info.st_file_attributes & FILE_ATTRIBUTE_READONLY) and not os.path.lexists(second)
    except OSError:
        return False
    finally:
        for leftover in (second, first):
            try:
                delete_file(leftover)
            except OSError:
                pass


class _BasicLimit(ctypes.Structure):
    _fields_ = [
        ("PerProcessUserTimeLimit", ctypes.c_int64),
        ("PerJobUserTimeLimit", ctypes.c_int64),
        ("LimitFlags", wintypes.DWORD),
        ("MinimumWorkingSetSize", ctypes.c_size_t),
        ("MaximumWorkingSetSize", ctypes.c_size_t),
        ("ActiveProcessLimit", wintypes.DWORD),
        ("Affinity", ctypes.c_size_t),
        ("PriorityClass", wintypes.DWORD),
        ("SchedulingClass", wintypes.DWORD),
    ]


class _IoCounters(ctypes.Structure):
    _fields_ = [(name, ctypes.c_uint64) for name in ("ReadOps", "WriteOps", "OtherOps", "ReadBytes", "WriteBytes", "OtherBytes")]


class _ExtendedLimit(ctypes.Structure):
    _fields_ = [
        ("BasicLimitInformation", _BasicLimit),
        ("IoInfo", _IoCounters),
        ("ProcessMemoryLimit", ctypes.c_size_t),
        ("JobMemoryLimit", ctypes.c_size_t),
        ("PeakProcessMemoryUsed", ctypes.c_size_t),
        ("PeakJobMemoryUsed", ctypes.c_size_t),
    ]


_k32.GetCurrentProcess.argtypes = []
_k32.GetCurrentProcess.restype = ctypes.c_void_p


class JobObject:
    """A job whose processes are terminated when its last handle closes (this process exits or is killed)."""

    def __init__(self) -> None:
        self.handle = _k32.CreateJobObjectW(None, None)
        if not self.handle:
            raise WinFsError(ctypes.get_last_error(), "CreateJobObjectW")
        info = _ExtendedLimit()
        info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
        if not _k32.SetInformationJobObject(self.handle, JOB_OBJECT_EXTENDED_LIMIT_INFORMATION_CLASS, ctypes.byref(info), ctypes.sizeof(info)):
            code = ctypes.get_last_error()
            self.close()
            raise WinFsError(code, "SetInformationJobObject")

    def assign(self, process_handle: int) -> None:
        if not _k32.AssignProcessToJobObject(self.handle, int(process_handle)):
            raise WinFsError(ctypes.get_last_error(), "AssignProcessToJobObject")

    def assign_current_process(self) -> None:
        """Put this process in the job (nested inside whatever job it is already in). Raises OSError if Windows refuses."""
        self.assign(_k32.GetCurrentProcess())

    def terminate(self, exit_code: int = 1) -> None:
        if self.handle:
            _k32.TerminateJobObject(self.handle, exit_code)

    def close(self) -> None:
        if self.handle:
            _k32.CloseHandle(self.handle)
            self.handle = None

    def __enter__(self) -> "JobObject":
        return self

    def __exit__(self, *exc: Any) -> None:
        self.close()


def directory_released(path: str | os.PathLike[str]) -> bool:
    """True when no handle held by a process forbids deleting the directory `path`, as a child's working directory does.

    A process ended by TerminateJobObject or TerminateProcess is signalled to waiters a few milliseconds before
    the kernel closes its handles, so deleting its working directory right after `wait()` can still fail.
    The probe asks for DELETE access, which only a handle opened without FILE_SHARE_DELETE refuses.
    """
    value = _k32.CreateFileW(os.fspath(path), DELETE, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, None, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, None)
    if value is None or value == INVALID_HANDLE:
        return ctypes.get_last_error() != ERROR_SHARING_VIOLATION
    _k32.CloseHandle(value)
    return True


def process_alive(pid: int) -> bool:
    """True if a process with this id exists and has not exited."""
    handle = _k32.OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, False, pid)
    if not handle:
        return False
    try:
        code = wintypes.DWORD()
        if not _k32.GetExitCodeProcess(handle, ctypes.byref(code)):
            return False
        return code.value == STILL_ACTIVE
    finally:
        _k32.CloseHandle(handle)

import hashlib
import json
from pathlib import Path
import re
import stat
import zipfile
import zlib


INDEX = ".release-sync.json"


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def digest(stream):
    sha = hashlib.sha256()
    for chunk in iter(lambda: stream.read(1024 * 1024), b""):
        sha.update(chunk)
    return sha.hexdigest()


def safe_parts(path):
    require(isinstance(path, str) and path, "Empty source path")
    parts = path.split("/")
    for part in parts:
        require(part not in {"", ".", ".."} and not part.endswith((".", " "))
                and not any(ord(c) < 32 or c in '\\:<>"|?*' for c in part)
                and not re.fullmatch(r"(?i)(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\..*)?", part),
                f"Unsafe source path: {path!r}")
    return parts


def checked_paths(rows, index_sha):
    files = {INDEX: index_sha}
    directories = {""}
    seen = {INDEX.casefold(): INDEX}
    for target, sha in rows:
        parts = safe_parts(target)
        require(target.casefold() not in seen, f"Duplicate source path: {target}")
        require(isinstance(sha, str) and re.fullmatch(r"[0-9a-f]{64}", sha),
                f"Invalid source hash: {target}")
        files[target] = sha
        seen[target.casefold()] = target
        for end in range(1, len(parts)):
            directory = "/".join(parts[:end])
            require(directory not in files and seen.get(directory.casefold(), directory) == directory,
                    f"Conflicting source directory: {directory}")
            directories.add(directory)
            seen[directory.casefold()] = directory
    return files, directories


def indexed_paths(index):
    value = json.loads(index)
    require(value["version"] == 1 and isinstance(value["files"], list),
            "Invalid release index")
    return checked_paths(((row["target"], row["sha256"]) for row in value["files"]),
                         hashlib.sha256(index).hexdigest())


def verify_archive(source: Path, facts: dict, release_commit: str, index: bytes, tree: dict | None = None) -> None:
    """Compare with the release index, or with the hashes of a local commit's own tree."""
    try:
        require(isinstance(release_commit, str) and re.fullmatch(r"[0-9a-f]{40}", release_commit)
                and facts["commit"] == release_commit and facts["dirty"] is False,
                "Source archive must be from the clean release commit")
        prefix = facts["prefix"]
        match = re.fullmatch(r"smoking-source-([0-9a-f]{7,40})/", prefix)
        require(match and release_commit.startswith(match[1]), "Source prefix does not match release commit")
        filename = prefix[:-1] + ".zip"
        require(facts["path"] == "source/" + filename and source.name == filename,
                "Source archive path does not match release commit")
        if tree is None:
            files, directories = indexed_paths(index)
        else:
            files, directories = checked_paths(((k, v) for k, v in tree.items() if k != INDEX), tree[INDEX])
        with source.open("rb") as stream:
            require(type(facts["bytes"]) is int and stream.seek(0, 2) == facts["bytes"],
                    "Source archive byte count mismatch")
            stream.seek(0)
            require(digest(stream) == facts["sha256"], "Source archive SHA-256 mismatch")
            with zipfile.ZipFile(stream) as archive:
                entries = archive.infolist()
                require(type(facts["entries"]) is int and len(entries) == facts["entries"],
                        "Source archive entry count mismatch")
                seen = set()
                for entry in entries:
                    name = entry.orig_filename
                    require(name.startswith(prefix) and name not in seen,
                            f"Unexpected or duplicate source entry: {name}")
                    seen.add(name)
                    target = name[len(prefix):]
                    mode = stat.S_IFMT(entry.external_attr >> 16)
                    if entry.is_dir():
                        directory = target.removesuffix("/")
                        require(directory in directories and name == prefix + (directory + "/" if directory else "")
                                and mode in {0, stat.S_IFDIR} and entry.file_size == 0,
                                f"Unexpected source directory: {name}")
                        continue
                    require(target in files and mode in {0, stat.S_IFREG} and name == entry.filename,
                            f"Unexpected source file: {name}")
                    with archive.open(entry) as member:
                        require(digest(member) == files.pop(target), f"Source file SHA-256 mismatch: {target}")
                require(not files, f"Missing source file: {next(iter(files), '')}")
    except (OSError, KeyError, TypeError, AttributeError, RuntimeError, NotImplementedError,
            zipfile.BadZipFile, zlib.error) as exc:
        raise ValueError(f"Invalid source archive: {exc}") from exc

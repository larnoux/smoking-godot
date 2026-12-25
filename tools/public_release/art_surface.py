# SPDX-License-Identifier: GPL-2.0-or-later
"""Check the finished menu artwork in release_art/ against exact reviewed pins.

`replace`, `add` and `remove` change one file together with release_art/art.json, the
release_art section of surface.json and the hash in the game script that reads the file.
`update` records an edited release_art/README.md. `check` writes nothing.
"""
from __future__ import annotations

import argparse
import hashlib
import io
import json
from pathlib import Path, PurePosixPath
import re
import stat
import struct
import sys
import zipfile
import zlib

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from public_release.asset_policy import ART_ROOT, lfs_pointer

SCHEMA = "smoking.release_art/2"
LIST = ART_ROOT + "/art.json"
MARKER = ART_ROOT + "/.gdignore"
INDEX = "README.md"
SURFACE = "tools/public_release/surface.json"
METADATA = ".release-sync.json"
ASSETS = "tools/menu3d/menu_assets.json"
INSTALL_ROOT = "hd_menu/"
HOME = INSTALL_ROOT + "menu.zip"
# Read by the installer build; the game does not install them.
BUILD_ONLY = {"setup/icon.ico", "setup/icon.png"}
MAX_FILE = 32 * 1024 * 1024
MAX_TOTAL = 64 * 1024 * 1024
# The last matching attribute wins, so these lines close the file.
ATTRIBUTES = [b"release_art export-ignore", b"release_art/** -text"]
ROW_KEYS = {"path", "bytes", "sha256"}
INDEX_ROW = re.compile(r"(?m)^\| `([^`]+)` \|")
AVIF_READER = "scripts/presentation/hd_menu/avif.gd"
PAGE_READER = "scripts/runtime/hd_menu_pages.gd"
THEME = "scripts/presentation/ui/table_menu_theme.gd"
# Installed file -> the script and the name under which the game keeps its hash.
PINS = {
    HOME: ("scripts/presentation/hd_menu/art.gd", "AVIF_SHA256"),
    "hd_menu/menu3d-submenus-approved02/singleplayer-169.avif": (AVIF_READER, "singleplayer"),
    "hd_menu/menu3d-submenus-approved02/multiplayer-169.avif": (AVIF_READER, "multiplayer"),
    "hd_menu/menu3d-submenus-approved02/settings-169.avif": (AVIF_READER, "settings"),
    "hd_menu/menu3d-submenus-approved02/connect-169.avif": (AVIF_READER, "connect"),
    "hd_menu/loading-hd03/wood.avif": (AVIF_READER, "wood"),
    "hd_menu/loading-hd03/paper.webp": ("scripts/presentation/ui/table_loading_screen.gd", "paper.webp"),
    "hd_menu/menu3d-title-heritage-baseline03/Pinch.png": ("scripts/runtime/hd_menu_home.gd", "TITLE_SHA256"),
    "hd_menu/menu3d-nav-approved03/E2/previous.png": (PAGE_READER, "previous"),
    "hd_menu/menu3d-nav-approved03/E2/next.png": (PAGE_READER, "next"),
    "hd_menu/menu3d-nav-hover01/previous.png": (PAGE_READER, "previous_hover"),
    "hd_menu/menu3d-nav-hover01/next.png": (PAGE_READER, "next_hover"),
    "hd_menu/fonts/oswald.ttf": (THEME, "oswald"),
    "hd_menu/fonts/anton.ttf": (THEME, "anton"),
}
# avif.gd decodes into fixed sizes and refuses larger files.
MAX_AVIF = 4 * 1024 * 1024
WOOD_SIZE, PAGE_SIZE = (3840, 2160), (5120, 2880)
REFUSED_MAGIC = (b"MZ", b"\x7fELF", b"PK\x03\x04", b"PK\x05\x06", b"PK\x07\x08", b"Rar!",
                 b"7z\xbc\xaf", b"\x1f\x8b", b"BZh", b"\xfd7zXZ", b"MSCF", b"#!")
USER_PATH = re.compile(rb"(?i)[a-z]:[\\/]+users[\\/]|/home/[a-z]")
PNG_NOTES = {b"tEXt", b"iTXt", b"zTXt", b"eXIf", b"tIME"}
REPARSE = getattr(stat, "FILE_ATTRIBUTE_REPARSE_POINT", 0x400)


class ArtError(ValueError):
    pass


def require(condition: bool, message: str) -> None:
    if not condition:
        raise ArtError(message)


def is_text(data: bytes) -> bool:
    try:
        value = data.decode("utf-8-sig")
    except UnicodeDecodeError:
        return False
    return not any(ord(c) < 32 and c not in "\t\r\n\f" for c in value)


def is_json(data: bytes) -> bool:
    try:
        json.loads(data)
    except ValueError:
        return False
    return is_text(data)


def is_avif(data: bytes) -> bool:
    size = int.from_bytes(data[:4], "big")
    return data[4:8] == b"ftyp" and 16 <= size <= len(data) and (
        data[8:12] == b"avif" or b"avif" in [data[i:i + 4] for i in range(16, size, 4)])


FORMATS = {
    ".avif": is_avif,
    ".png": lambda data: data.startswith(b"\x89PNG\r\n\x1a\n") and data.endswith(b"\0\0\0\0IEND\xaeB`\x82"),
    ".webp": lambda data: (data[:4] == b"RIFF" and data[8:12] == b"WEBP"
                           and int.from_bytes(data[4:8], "little") + 8 == len(data)),
    ".ttf": lambda data: data.startswith(b"\0\1\0\0"),
    ".txt": is_text,
    ".ico": lambda data: data.startswith(b"\0\0\1\0"),
}
MEMBER_FORMATS = {
    ".avif": FORMATS[".avif"], ".png": FORMATS[".png"], ".webp": FORMATS[".webp"], ".json": is_json,
    ".zst": lambda data: data.startswith(b"\x28\xb5\x2f\xfd"),
    # Raw number tables have no signature; REFUSED_MAGIC still applies.
    ".bin": lambda data: True,
}


def check_name(path: object) -> str:
    require(isinstance(path, str) and all(
        re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.-]*", part) and not part.endswith(".")
        and not re.fullmatch(r"(?i)(CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9])(\..*)?", part)
        for part in path.split("/")), f"unsafe release art path: {path!r}")
    return path


def suffix(path: str) -> str:
    return PurePosixPath(path).suffix


def png_chunks(data: bytes) -> set[bytes]:
    found, offset = set(), 8
    while offset + 8 <= len(data):
        found.add(data[offset + 4:offset + 8])
        offset += 12 + int.from_bytes(data[offset:offset + 4], "big")
    return found


def check_format(formats: dict, path: str, data: bytes) -> None:
    require(not data.startswith(REFUSED_MAGIC), f"executable/archive release art: {path}")
    require(formats[suffix(path)](data), f"release art differs from its type: {path}")
    # Blender writes the path of the scene, with the user name, into its pictures.
    require(not USER_PATH.search(data) and not (suffix(path) == ".png" and png_chunks(data) & PNG_NOTES),
            f"release art holds notes or a user's path; remove its metadata: {path}")


def zip_members(data: bytes) -> list[str]:
    """Return the member names of a plain ZIP that holds nothing outside its checked members."""
    try:
        with zipfile.ZipFile(io.BytesIO(data)) as archive:
            entries = archive.infolist()
            require(bool(entries) and sum(e.file_size for e in entries) <= MAX_TOTAL,
                    "release art ZIP is empty or expands too far")
            offset, seen = 0, set()
            for entry in entries:
                name = check_name(entry.orig_filename)
                require(name.casefold() not in seen, f"duplicate release art ZIP member: {name}")
                seen.add(name.casefold())
                require(suffix(name) in MEMBER_FORMATS, f"unapproved release art ZIP member: {name}")
                require(stat.S_IFMT(entry.external_attr >> 16) in {0, stat.S_IFREG}
                        and entry.flag_bits in {0, 0x800}
                        and entry.compress_type in {zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED},
                        f"unapproved release art ZIP entry: {name}")
                require(entry.header_offset == offset, "release art ZIP holds unlisted data")
                name_size, extra_size = struct.unpack_from("<HH", data, offset + 26)
                offset += 30 + name_size + extra_size + entry.compress_size
                check_format(MEMBER_FORMATS, name, archive.read(entry))
            # zipfile shifts every header_offset by bytes that precede the archive or follow its directory.
            require(data[-22:-18] == b"PK\5\6" and int.from_bytes(data[-6:-2], "little") == offset,
                    "release art ZIP holds unlisted data")
            return [entry.filename for entry in entries]
    except (zipfile.BadZipFile, zlib.error, struct.error, EOFError, RuntimeError, NotImplementedError) as exc:
        raise ArtError(f"invalid release art ZIP: {exc}") from exc


def check_unique(paths: list[str]) -> None:
    folded = {p.casefold() for p in paths}
    require(len(folded) == len(paths), "case-colliding or repeated release art paths")
    parents = {str(parent) for p in folded for parent in PurePosixPath(p).parents}
    require(not folded & parents, "a release art file has the path of a folder")


def check_rows(rows: object) -> list[dict]:
    require(isinstance(rows, list) and bool(rows), "release_art must be a nonempty list of rows")
    for row in rows:
        require(isinstance(row, dict) and ROW_KEYS <= set(row), f"invalid release art row: {row!r}")
        path = check_name(row["path"])
        install = row.get("install")
        extra = set() if path == INDEX or path in BUILD_ONLY else {"install", "members"} if install == HOME else {"install"}
        require(set(row) == ROW_KEYS | extra, f"invalid release art row: {row!r}")
        if path != INDEX and path not in BUILD_ONLY:
            require(check_name(install).startswith(INSTALL_ROOT), f"release art outside {INSTALL_ROOT}: {install}")
            require(install == HOME or suffix(install) in FORMATS, f"unapproved release art type: {install}")
            require(suffix(path) == suffix(install), f"release art type differs from its installed name: {path}")
        require(type(row["bytes"]) is int and 0 < row["bytes"] <= MAX_FILE, f"release art size not allowed: {path}")
        require(isinstance(row["sha256"], str) and re.fullmatch(r"[0-9a-f]{64}", row["sha256"]) is not None,
                f"invalid release art sha256: {path}")
    paths = [r["path"] for r in rows]
    require(INDEX in paths, f"missing release art: {ART_ROOT}/{INDEX}")
    check_unique(paths)
    check_unique([r["install"] for r in rows if "install" in r])
    require(paths == sorted(paths), "release art rows are not sorted by path")
    require(sum(r["bytes"] for r in rows) <= MAX_TOTAL, "release art is too large in total")
    return rows


def listed_rows(rows: list[dict]) -> list[dict]:
    return [{k: v for k, v in row.items() if k != "members"} for row in rows]


def check_index(rows: list[dict], data: bytes) -> None:
    named = INDEX_ROW.findall(data.decode("utf-8"))
    paths = [r["path"] for r in rows if r["path"] != INDEX]
    require(sorted(named) == paths, f"{ART_ROOT}/{INDEX} must describe each file once: "
            f"{', '.join(sorted(set(named) ^ set(paths))) or 'a file is named twice'}")


def check_files(rows: object, files: dict[str, bytes], *, index: bool = True) -> None:
    """Require `files` (repository path -> bytes) to be exactly the pinned rows, the list and the marker."""
    rows = check_rows(rows)
    expected = {f"{ART_ROOT}/{r['path']}" for r in rows} | {LIST, MARKER}
    missing, extra = sorted(expected - files.keys()), sorted(files.keys() - expected)
    require(not missing, f"missing release art: {', '.join(missing)}")
    require(not extra, f"unlisted release art: {', '.join(extra)}")
    require(not files[MARKER].strip(), f"{MARKER} must be empty")
    require(read_list(files[LIST]) == listed_rows(rows), f"{LIST} differs from its reviewed pins; run art_surface.py")
    for row in rows:
        path, data = row["path"], files[f"{ART_ROOT}/{row['path']}"]
        require(not lfs_pointer(data), f"LFS pointer in release art: {path}")
        require(len(data) == row["bytes"], f"release art size differs from its pin: {path}")
        require(hashlib.sha256(data).hexdigest() == row["sha256"], f"release art sha256 differs from its pin: {path}")
        if row.get("install") == HOME:
            require(zip_members(data) == row["members"], f"release art ZIP members differ from their list: {path}")
        else:
            check_format(FORMATS | {".md": is_text}, path, data)
    if index:
        check_index(rows, files[f"{ART_ROOT}/{INDEX}"])


def check_attributes(data: bytes) -> None:
    require(data.splitlines()[-2:] == ATTRIBUTES,
            ".gitattributes must end with the release_art export-ignore and -text lines")


def read_list(data: bytes) -> list[dict]:
    require(not lfs_pointer(data), f"LFS pointer in release art: {LIST}")
    try:
        value = json.loads(data)
    except ValueError as exc:
        raise ArtError(f"invalid {LIST}: {exc}") from exc
    require(isinstance(value, dict) and set(value) == {"schema", "files"} and value["schema"] == SCHEMA
            and isinstance(value["files"], list)
            and all(isinstance(r, dict) and ROW_KEYS <= set(r) and "members" not in r
                    for r in value["files"]), f"invalid {LIST}")
    return value["files"]


def metadata_rows(rows: list[dict], files: dict[str, bytes]) -> list[dict]:
    extra = {f"{ART_ROOT}/{r['path']}": {k: r[k] for k in ("install", "members") if k in r} for r in rows}
    return [{"source": path, "target": path, "bytes": len(files[path]),
             "sha256": hashlib.sha256(files[path]).hexdigest(), **extra.get(path, {})} for path in sorted(files)]


def read_folder(root: Path) -> dict[str, bytes]:
    folder = root / ART_ROOT
    if not folder.is_dir():
        return {}
    files = {}
    for item in [folder, *sorted(folder.rglob("*"))]:
        info = item.lstat()
        require(not stat.S_ISLNK(info.st_mode) and not getattr(info, "st_file_attributes", 0) & REPARSE,
                f"link in release art: {item.name}")
        if stat.S_ISREG(info.st_mode):
            require(info.st_size <= MAX_FILE, f"release art size not allowed: {item.name}")
            files[item.relative_to(root).as_posix()] = item.read_bytes()
    return files


def check_repository(root: Path) -> int:
    """Check a generated repository against its own synchronization index."""
    files, index = read_folder(root), root / METADATA
    listed = json.loads(index.read_bytes()).get("release_art", []) if index.is_file() else []
    if not files and not listed:
        return 0
    rows = [{"path": r["target"].removeprefix(ART_ROOT + "/"),
             **{k: v for k, v in r.items() if k not in {"source", "target"}}}
            for r in listed if r["target"] not in {LIST, MARKER}]
    check_files(rows, files)
    require(listed == metadata_rows(rows, files), f"{METADATA} differs from {ART_ROOT}")
    check_pins(root, rows)
    check_attributes((root / ".gitattributes").read_bytes())
    return len(rows)


def pinned_rows(files: dict[str, bytes], *, index: bool = True) -> list[dict]:
    if not files:
        return []
    require(LIST in files, f"missing release art: {LIST}")
    rows = []
    for row in read_list(files[LIST]):
        data = files.get(f"{ART_ROOT}/{row.get('path')}", b"")
        if row.get("path") == INDEX:
            row = {**row, "bytes": len(data), "sha256": hashlib.sha256(data).hexdigest()}
        elif row.get("install") == HOME and not lfs_pointer(data):
            row = {**row, "members": zip_members(data)}
        rows.append(row)
    check_files(rows, files | {LIST: encode_list(rows)}, index=index)
    return rows


def encode(value: dict) -> bytes:
    return (json.dumps(value, indent=2, ensure_ascii=False) + "\n").encode("utf-8")


def encode_list(rows: list[dict]) -> bytes:
    return encode({"schema": SCHEMA, "files": listed_rows(rows)})


def script_pin(data: bytes, script: str, key: str) -> str:
    found = re.findall(rb'(?<![\w"])"?' + re.escape(key.encode()) + rb'"?\s*:=?\s*"([0-9a-f]{64})"', data)
    require(len(found) == 1, f"{script} must name the hash of {key} exactly once")
    return found[0].decode()


def check_pins(root: Path, rows: list[dict]) -> None:
    for row in rows:
        if row.get("install") in PINS:
            script, key = PINS[row["install"]]
            require(script_pin((root / script).read_bytes(), script, key) == row["sha256"],
                    f"the game expects another file: {row['path']} ({key} in {script})")


def check_picture(install: str, data: bytes) -> None:
    if suffix(install) != ".avif":
        return
    require(len(data) <= MAX_AVIF, f"the game reads AVIF files up to {MAX_AVIF} bytes")
    sizes = [struct.unpack_from(">II", data, m.end() + 4) for m in re.finditer(b"ispe", data[:-12])]
    wanted = WOOD_SIZE if PINS[install][1] == "wood" else PAGE_SIZE
    require(max(sizes, default=(0, 0)) == wanted, f"the game needs a picture of {wanted[0]}x{wanted[1]} pixels")


def new_pins(root: Path, install: str, old: str | None, data: bytes) -> dict[str, bytes]:
    """Return the files that name the hash of `install`, changed to `data`; `old` is the hash they must name now."""
    script, key = PINS[install]
    text = (root / script).read_bytes()
    found = script_pin(text, script, key)
    digest = hashlib.sha256(data).hexdigest()
    require(old in {None, found}, f"{script} names another hash for {key} than {LIST}")
    uses = [path.relative_to(root).as_posix() for path in sorted((root / "scripts").rglob("*.gd"))
            for _ in range(path.read_bytes().count(found.encode()))]
    require(uses == [script], f"the old hash of {install} must occur once, found in: {', '.join(uses)}")
    changes = {script: text.replace(found.encode(), digest.encode())}
    if (root / ASSETS).is_file():
        text = (root / ASSETS).read_bytes()
        for row in json.loads(text)["assets"]:
            if INSTALL_ROOT + row["installed"] == install:
                pattern = rb'"bytes": %d,(\s+)"sha256": "%s"' % (row["bytes"], found.encode())
                require(len(re.findall(pattern, text)) == 1, f"{ASSETS} must name the old hash of {install} once")
                new = rb'"bytes": %d,\g<1>"sha256": "%s"' % (len(data), digest.encode())
                changes[ASSETS] = re.sub(pattern, new, text)
    return changes


def edit(root: Path, command: str, path: str, install: str | None = None, source: Path | None = None) -> list[str]:
    """Change one file and everything that names it. Nothing is written unless the whole result is valid."""
    files = read_folder(root)
    require(LIST in files, f"missing release art: {LIST}")
    rows = {row["path"]: row for row in read_list(files[LIST])}
    name = f"{ART_ROOT}/{check_name(path)}"
    require(path != INDEX, f"edit {name} itself, then run update")
    require((path in rows) == (command != "add"), f"{'already' if path in rows else 'not'} listed: {path}")
    changes: dict[str, bytes | None] = {}
    if command == "remove":
        del rows[path]
        changes[name] = None
    else:
        require(source.is_file() and source.stat().st_size <= MAX_FILE, f"missing or too large: {source}")
        data = source.read_bytes()
        digest = hashlib.sha256(data).hexdigest()
        require(all(row["sha256"] != digest for row in rows.values()), f"{LIST} already lists this content")
        old = rows[path]["sha256"] if command == "replace" else None
        if path in BUILD_ONLY:
            require(install is None, f"the game does not install {path}")
        else:
            install = rows[path].get("install", "") if command == "replace" else check_name(install)
            require(install in PINS or suffix(install) == ".txt", f"the game reads no such file: {install}")
        changes[name] = data
        rows[path] = {"path": path, **({"install": install} if install else {}), "bytes": len(data), "sha256": digest}
    files.update({k: v for k, v in changes.items() if v is not None})
    if command == "remove":
        files.pop(name, None)
    files[LIST] = encode_list([rows[p] for p in sorted(rows)])
    pinned = pinned_rows(files, index=False)
    if command != "remove" and install in PINS:
        check_picture(install, data)
        changes |= new_pins(root, install, old, data)
    changes[LIST] = encode_list(pinned)
    changes |= new_surface(root, pinned)
    return write(root, changes)


def new_surface(root: Path, rows: list[dict]) -> dict[str, bytes]:
    if not (root / SURFACE).is_file():
        return {}
    manifest = json.loads((root / SURFACE).read_bytes())
    manifest.pop("release_art", None)
    if rows:
        manifest["release_art"] = rows
    return {SURFACE: encode(manifest)}


def write(root: Path, changes: dict[str, bytes | None]) -> list[str]:
    before = {name: (root / name).read_bytes() if (root / name).is_file() else None for name in changes}
    changed = [name for name in changes if changes[name] != before[name]]
    try:
        for name in changed:
            put(root / name, changes[name])
    except OSError as exc:
        stuck = []
        for name in changed:
            try:
                put(root / name, before[name])
            except OSError:
                stuck.append(name)
        raise ArtError(f"{exc}; " + (f"restore from Git: {', '.join(stuck)}" if stuck else "every file was restored"))
    return changed


def put(path: Path, data: bytes | None) -> None:
    if data is None:
        path.unlink(missing_ok=True)
    elif not path.is_file() or path.read_bytes() != data:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)


def update(root: Path) -> list[str]:
    rows = pinned_rows(read_folder(root))
    check_pins(root, rows)
    return write(root, ({LIST: encode_list(rows)} if rows else {}) | new_surface(root, rows))


def check(root: Path) -> None:
    files = read_folder(root)
    rows = pinned_rows(files)
    require(not rows or read_list(files[LIST]) == listed_rows(rows), f"{ART_ROOT}/{INDEX} changed; run update")
    check_pins(root, rows)
    if (root / SURFACE).is_file():
        require(json.loads((root / SURFACE).read_bytes()).get("release_art", []) == rows,
                "surface.json differs from release_art; run update")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[2], help=argparse.SUPPRESS)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("check", help="check the folder, its list, the reviewed pins and the game scripts")
    commands.add_parser("update", help="record an edited release_art/README.md")
    for name, arguments in (("replace", ("path", "file")), ("add", ("path", "install", "file")), ("remove", ("path",))):
        command = commands.add_parser(name)
        for argument in arguments:
            command.add_argument(argument, type=Path if argument == "file" else str,
                                 nargs="?" if argument == "install" else None)
    args = parser.parse_args(argv)
    try:
        if args.command == "check":
            check(args.root)
        changed = [] if args.command == "check" else update(args.root) if args.command == "update" else \
            edit(args.root, args.command, args.path, getattr(args, "install", None), getattr(args, "file", None))
    except (OSError, ValueError) as exc:
        print(f"release-art: {exc}", file=sys.stderr)
        return 1
    for name in changed:
        print(f"release-art: changed {name}")
    if args.command in {"add", "remove"}:
        print(f"release-art: now edit the table in {ART_ROOT}/{INDEX} and run update")
    if changed and not (args.root / SURFACE).is_file():
        print("release-art: this copy now differs from the published artwork; build it with --local-build")
    print(f"release-art: {args.command} ok")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

"""Read the finished menu artwork in release_art/ and the pinned AVIF decoders."""
import hashlib
import json
from pathlib import Path
import re

from source_archive import safe_parts

SCHEMA = "smoking.release_art/2"
FOLDER = "release_art"
INDEX = "art.json"
README = "README.md"
# Used by the build itself, so the game does not install them.
ICONS = ("setup/icon.ico", "setup/icon.png")
SETUP = ICONS + ("home/menu.zip", "arrows/previous.png", "arrows/next.png")
HOME = "hd_menu/menu.zip"
LICENSE = "hd_menu/SMOKIN_GUNS_LICENSE.txt"
WINDOWS_DECODER = ("MenuAVIF.exe", "dav1d.dll")
LINUX_DECODER = ("MenuAVIF",)
WINDOWS_NOTICES = ("LIBAVIF-LICENSE.txt", "DAV1D-COPYING.txt")
LINUX_NOTICES = WINDOWS_NOTICES + ("GLIBC-LICENSES.txt",)
PINS = {
    "MenuAVIF.exe": r'"MenuAVIF\.exe": "([0-9a-f]{64})"',
    "dav1d.dll": r'const DECODER := "([0-9a-f]{64})"',
    "MenuAVIF": r'const LINUX_DECODER := "([0-9a-f]{64})"',
}
READER = "scripts/presentation/hd_menu/avif.gd"
HOME_READER = "scripts/presentation/hd_menu/art.gd"
FORBIDDEN = (".exe", ".dll", ".pk3", ".bsp")


def require(ok, message):
    if not ok:
        raise ValueError(message)


def read(root):
    """Return the installed and the listed files as {name: (file, (size, hash))} after checking the whole folder."""
    root = Path(root).resolve()
    require((root / INDEX).is_file(), f"Missing artwork list: {root / INDEX}")
    record = json.loads((root / INDEX).read_bytes())
    require(isinstance(record, dict) and record.keys() == {"schema", "files"}
            and record["schema"] == SCHEMA and isinstance(record["files"], list), "Unknown artwork list")
    files, installed, seen = {}, {}, set()
    for row in record["files"]:
        keys = {"path", "bytes", "sha256"}
        require(isinstance(row, dict) and row.keys() == (keys if row.get("path") in (README, *ICONS) else keys | {"install"}),
                f"Invalid artwork row: {row}")
        path, name = row["path"], row.get("install")
        safe_parts(path)
        require(type(row["bytes"]) is int and row["bytes"] > 0 and isinstance(row["sha256"], str)
                and re.fullmatch("[0-9a-f]{64}", row["sha256"]), f"Invalid artwork size or hash: {path}")
        require(path.casefold() not in seen, f"Duplicate artwork path: {path}")
        seen.add(path.casefold())
        files[path] = (row["bytes"], row["sha256"])
        if name is not None:
            require(safe_parts(name)[0] == "hd_menu" and "/" in name
                    and not name.lower().endswith(FORBIDDEN), f"Unexpected artwork path: {name}")
            require(name.casefold() not in {other.casefold() for other in installed}, f"Duplicate artwork path: {name}")
            installed[name] = (root / path, files[path])
    require(installed and list(files) == sorted(files), "Artwork rows must be sorted by path")
    found = {path.relative_to(root).as_posix(): path for path in root.rglob("*") if not path.is_dir()}
    found.pop(INDEX)
    found.pop(".gdignore", None)
    require(found.keys() == files.keys(),
            f"Missing or unlisted artwork: {sorted(found.keys() ^ files.keys())[:6]}")
    for path in files:
        require(found[path].resolve() == found[path], f"Redirected artwork: {path}")
        check(files[path], found[path])
    return installed, {path: (found[path], files[path]) for path in files}


def load(root):
    return {name: expected for name, (_, expected) in read(root)[0].items()}


def check(expected, path):
    data = path.read_bytes()
    require((len(data), hashlib.sha256(data).hexdigest()) == expected, f"Artwork differs from its list: {path.name}")
    return data


def stage(root, data):
    files, _ = read(root)
    for name, (source, expected) in files.items():
        blob = check(expected, source)
        target = Path(data) / name
        target.parent.mkdir(parents=True, exist_ok=True)
        with target.open("xb") as output:
            output.write(blob)
        check(expected, target)
    return {name: expected for name, (_, expected) in files.items()}


def setup_art(root, index, local=False):
    """Return the bytes of the files behind Setup's own pictures; an official build takes the released ones."""
    _, listed = read(root)
    missing = [path for path in SETUP if path not in listed]
    require(not missing, f"Setup needs this artwork: {missing}")
    if not local:
        released = {row["target"]: (row["bytes"], row["sha256"]) for row in json.loads(index).get("release_art", [])}
        changed = [path for path in SETUP if released.get(f"{FOLDER}/{path}") != listed[path][1]]
        require(not changed, f"Artwork differs from the release commit: {changed}. Use --local-build for your own.")
    return {path: check(listed[path][1], listed[path][0]) for path in SETUP}


def check_release(files, index):
    """An official build takes only the artwork rows of the release index, wherever the folder lies."""
    released = {row["install"]: (row["bytes"], row["sha256"])
                for row in json.loads(index).get("release_art", []) if "install" in row}
    require(released, "The release commit lists no artwork")
    changed = sorted(name for name in released.keys() | files.keys() if released.get(name) != files.get(name))
    require(not changed, f"Artwork differs from the release commit: {changed[:6]}. Use --local-build for your own.")


def check_game(files, repo):
    """The game silently ignores artwork whose hash its scripts do not name."""
    repo = Path(repo)
    pinned = set()
    for folder in ("scripts/presentation", "scripts/runtime"):
        for script in (repo / folder).rglob("*.gd"):
            pinned.update(re.findall(r'"([0-9a-f]{64})"', script.read_text(encoding="utf8")))
    for name, (_, digest) in files.items():
        if name.startswith("hd_menu/") and not name.endswith(".txt"):
            require(digest in pinned, f"The game does not accept this artwork: {name}")
    if HOME in files:
        home = re.search(r'const AVIF_SHA256 := "([0-9a-f]{64})"', (repo / HOME_READER).read_text(encoding="utf8"))
        require(home and home[1] == files[HOME][1], f"The game expects another {HOME}")
    require(LICENSE in files, f"Missing artwork notice: {LICENSE}")


def decoder(folder, names, notices, reader):
    """Accept the programs in a decoder folder by the hashes in avif.gd, with their licence texts."""
    result = {}
    for name in names:
        path = Path(folder) / name
        pin = re.search(PINS[name], reader)
        require(pin, f"The game names no hash for {name}")
        require(path.is_file(), f"Missing decoder: {path}")
        blob = path.read_bytes()
        require(hashlib.sha256(blob).hexdigest() == pin[1], f"The game does not accept this decoder: {path.name}")
        result["MenuAVIF/" + name] = blob
    for name in notices:
        path = Path(folder) / name
        text = path.read_bytes() if path.is_file() else b""
        require(text.strip(), f"Missing or empty decoder licence: {path}")
        result["licenses/" + name] = text
    return result

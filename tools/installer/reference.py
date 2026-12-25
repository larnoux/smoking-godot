import hashlib
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
SHARED = (
    "tools/maps/audit_map_inventory.py",
    "tools/maps/build_navgraph.py",
    "tools/maps/navgraph_spacing.py",
    "tools/maps/prune_navgraph.py",
    "tools/reference_validation/bsp_trace.py",
)


def snapshot(root):
    scripts = (root / "tools/content_importer").rglob("*.py")
    paths = {path.relative_to(root).as_posix() for path in scripts} | set(SHARED)
    result = {}
    for name in sorted(paths):
        path = root / name
        if path.resolve(strict=True) != path:
            raise ValueError(f"linked reference file: {name}")
        result[name] = hashlib.sha256(path.read_bytes().replace(b"\r\n", b"\n")).hexdigest()
    return result


def verify(root=ROOT):
    baseline = Path(__file__).with_name("reference.sha256").read_text(encoding="ascii").splitlines()
    expected = {name: digest for digest, name in (line.split("  ", 1) for line in baseline)}
    actual = snapshot(root)
    changed = [name for name in expected.keys() | actual.keys() if expected.get(name) != actual.get(name)]
    if len(expected) != len(baseline) or changed:
        raise ValueError(f"the Python reference sources changed: {sorted(changed)}")


if __name__ == "__main__":
    verify()

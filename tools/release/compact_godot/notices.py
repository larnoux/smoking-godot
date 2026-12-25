"""Write the two Godot notices with the compact template that a build ships."""

import argparse
import json
from pathlib import Path
import sys
import tempfile


sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "installer"))
import build_reference


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--template", type=Path, required=True)
    parser.add_argument("--editor", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True, help="new folder for the two files")
    args = parser.parse_args()
    template, editor = args.template.resolve(strict=True), args.editor.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="sg-notices-") as folder:
        scratch = Path(folder)
        private, line = build_reference.matched_engine(template, editor, scratch)
        texts = build_reference.godot_notices(template, private, scratch, 180)
    engine = build_reference.notice_engine(texts.values(), line)
    args.out.mkdir(parents=True)
    for name, data in texts.items():
        (args.out / name).write_bytes(data)
    print(json.dumps({"engine": engine, "files": sorted(str(args.out / name) for name in texts)}, indent=2))


if __name__ == "__main__":
    main()

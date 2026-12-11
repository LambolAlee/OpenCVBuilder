#!/usr/bin/env python3
"""Pack a staged package directory into a PEP 427 wheel without external deps.

The staging directory must contain the package payload (e.g. ``cv2/``) and one
``<name>-<version>.dist-info`` directory holding ``METADATA``, ``WHEEL`` and any
other metadata files. ``RECORD`` is generated here, so callers never have to
compute hashes by hand.

Only the standard library is used: the CI job that builds OpenCV does not need
the ``wheel`` package installed.
"""

import argparse
import base64
import hashlib
import sys
import zipfile
from pathlib import Path


def sha256_record_line(arcname, data):
    digest = base64.urlsafe_b64encode(hashlib.sha256(data).digest()).rstrip(b"=").decode("ascii")
    return "%s,sha256=%s,%d" % (arcname, digest, len(data))


def read_tags(dist_info):
    wheel_file = dist_info / "WHEEL"
    if not wheel_file.is_file():
        raise SystemExit("missing WHEEL metadata: %s" % wheel_file)
    tags = []
    for line in wheel_file.read_text(encoding="utf-8-sig").splitlines():
        if line.lower().startswith("tag:"):
            tags.append(line.split(":", 1)[1].strip())
    if not tags:
        raise SystemExit("WHEEL has no Tag field: %s" % wheel_file)
    return tags


def collect_files(root):
    files = []
    for path in root.rglob("*"):
        if path.is_dir():
            continue
        rel = path.relative_to(root).as_posix()
        if rel.endswith(".pyc") or "/__pycache__/" in rel or rel.endswith("__pycache__"):
            continue
        if rel.endswith("/.DS_Store") or rel == ".DS_Store":
            continue
        files.append((rel, path))
    files.sort(key=lambda item: item[0])
    return files


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", required=True, help="staging directory")
    parser.add_argument("--dist-info", required=True, help="dist-info directory name, e.g. foo-1.2.3.dist-info")
    parser.add_argument("--out", required=True, help="output directory for the .whl")
    args = parser.parse_args(argv)

    root = Path(args.root).resolve()
    dist_info = root / args.dist_info
    if not dist_info.is_dir():
        raise SystemExit("dist-info directory not found: %s" % dist_info)

    tags = read_tags(dist_info)
    if len(tags) != 1:
        raise SystemExit("expected exactly one Tag, found: %r" % (tags,))
    tag = tags[0]

    name_version = args.dist_info[: -len(".dist-info")]
    if not name_version:
        raise SystemExit("invalid dist-info name: %s" % args.dist_info)

    out_dir = Path(args.out).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    wheel_path = out_dir / ("%s-%s.whl" % (name_version, tag))

    record_path = "%s/RECORD" % args.dist_info
    files = [(rel, path) for rel, path in collect_files(root) if rel != record_path]

    record_lines = []
    total = 0
    with zipfile.ZipFile(wheel_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        for rel, path in files:
            data = path.read_bytes()
            total += len(data)
            zf.writestr(rel, data)
            record_lines.append(sha256_record_line(rel, data))
        record_lines.append("%s,," % record_path)
        zf.writestr(record_path, "\n".join(record_lines) + "\n")

    print("[wheel] %s" % wheel_path)
    print("[wheel] files=%d payload=%.2f MB wheel=%.2f MB tag=%s" % (
        len(files) + 1, total / (1024.0 * 1024.0), wheel_path.stat().st_size / (1024.0 * 1024.0), tag))
    return 0


if __name__ == "__main__":
    sys.exit(main())

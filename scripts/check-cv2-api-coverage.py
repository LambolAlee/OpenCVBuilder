#!/usr/bin/env python3
"""Check that a trimmed cv2 build still exposes every OpenCV API a project uses.

The script statically scans Python sources with ``ast`` (no imports of the
scanned code), collects every ``cv2.<name>`` reference, ``from cv2 import x``
and ``getattr(cv2, "x")`` usage, then imports the cv2 package you point at and
reports which names are missing.

This is the automated stand-in for "run the real OCR pipeline": it proves the
module surface covers the call sites, while recognition quality still has to be
checked manually with real documents.

Examples:
  python check-cv2-api-coverage.py ^
      --cv2-root QoHLv2\\site-packages ^
      --source  QoHLv2\\QoHL\\automation\\glu\\automain.py ^
      --source  QoHLv2\\site-packages\\rapidocr

Exit code 0 when nothing is missing, 1 when at least one name is missing,
2 on usage errors.
"""

import argparse
import ast
import difflib
import json
import os
import sys
from pathlib import Path

SKIP_DIRS = {"__pycache__", ".git", ".idea", ".venv", "venv", "build", "dist", "node_modules"}


def read_source(path):
    for encoding in ("utf-8-sig", "utf-8", "gbk", "latin-1"):
        try:
            return path.read_text(encoding=encoding)
        except (UnicodeDecodeError, LookupError):
            continue
    return None


class Cv2Visitor(ast.NodeVisitor):
    def __init__(self):
        self.aliases = {"cv2"}
        self.uses = []  # (name, lineno)

    def visit_Import(self, node):
        for alias in node.names:
            if alias.name == "cv2":
                self.aliases.add(alias.asname or "cv2")
        self.generic_visit(node)

    def visit_ImportFrom(self, node):
        if node.module == "cv2":
            for alias in node.names:
                if alias.name != "*":
                    self.uses.append((alias.name, node.lineno))
        self.generic_visit(node)

    def visit_Attribute(self, node):
        if isinstance(node.value, ast.Name) and node.value.id in self.aliases:
            self.uses.append((node.attr, node.lineno))
        self.generic_visit(node)

    def visit_Call(self, node):
        func = node.func
        if isinstance(func, ast.Name) and func.id == "getattr" and len(node.args) >= 2:
            target, name = node.args[0], node.args[1]
            if isinstance(target, ast.Name) and target.id in self.aliases and isinstance(name, ast.Constant):
                if isinstance(name.value, str):
                    self.uses.append((name.value, node.lineno))
        self.generic_visit(node)


def iter_python_files(source):
    path = Path(source)
    if path.is_file():
        return [path]
    files = []
    for root, dirs, names in os.walk(path):
        dirs[:] = [d for d in dirs if d not in SKIP_DIRS]
        for name in names:
            if name.endswith(".py"):
                files.append(Path(root) / name)
    return sorted(files)


def scan(source):
    """Return {name: [(file, lineno), ...]} for one source root."""
    found = {}
    files = iter_python_files(source)
    for path in files:
        text = read_source(path)
        if text is None:
            print("[WARN] cannot decode %s, skipped" % path)
            continue
        try:
            tree = ast.parse(text, filename=str(path))
        except SyntaxError as exc:
            print("[WARN] syntax error in %s: %s" % (path, exc))
            continue
        visitor = Cv2Visitor()
        visitor.visit(tree)
        for name, lineno in visitor.uses:
            found.setdefault(name, []).append((str(path), lineno))
    return found, len(files)


def resolve_cv2_root(root):
    path = Path(root).resolve()
    if (path / "cv2" / "__init__.py").is_file():
        return path
    if path.name == "cv2" and (path / "__init__.py").is_file():
        return path.parent
    raise SystemExit("--cv2-root must contain a cv2 package (or be the cv2 directory): %s" % path)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--cv2-root", required=True,
                        help="directory that contains the cv2 package to verify (e.g. the new site-packages)")
    parser.add_argument("--source", required=True, action="append",
                        help="file or directory to scan; repeat for several roots")
    parser.add_argument("--json-out", default="", help="optional path for a machine readable report")
    parser.add_argument("--quiet", action="store_true", help="only print the summary and missing names")
    args = parser.parse_args(argv)

    cv2_root = resolve_cv2_root(args.cv2_root)
    sys.path.insert(0, str(cv2_root))
    for module in [m for m in list(sys.modules) if m == "cv2" or m.startswith("cv2.")]:
        del sys.modules[module]

    import cv2

    print("cv2 file   : %s" % cv2.__file__)
    print("cv2 version: %s" % getattr(cv2, "__version__", "unknown"))
    resolved = Path(cv2.__file__).resolve()
    if cv2_root not in resolved.parents and cv2_root != resolved.parent:
        raise SystemExit("imported cv2 from %s, not from --cv2-root %s" % (resolved, cv2_root))

    all_uses = {}
    sources = []
    for source in args.source:
        if not Path(source).exists():
            raise SystemExit("--source does not exist: %s" % source)
        found, file_count = scan(source)
        sources.append({"source": str(Path(source).resolve()), "files": file_count, "names": len(found)})
        if not args.quiet:
            print("[scan] %s: %d files, %d cv2 names" % (source, file_count, len(found)))
        if file_count and not found:
            print("[WARN] no cv2 usage detected in %s (wrong path?)" % source)
        for name, locations in found.items():
            all_uses.setdefault(name, []).extend(locations)

    if not all_uses:
        print("[ERROR] nothing to check: no cv2 references found in the given sources")
        return 2

    missing = {}
    for name in sorted(all_uses):
        if not hasattr(cv2, name):
            missing[name] = all_uses[name]

    print("")
    print("checked %d distinct cv2 names from %d source root(s)" % (len(all_uses), len(sources)))
    if missing:
        print("MISSING %d:" % len(missing))
        available = [n for n in dir(cv2) if not n.startswith("_")]
        for name in sorted(missing):
            locations = missing[name]
            first = locations[0]
            print("  - %s   (%s, %d use(s))" % (name, first[0], len(locations)))
            for path, lineno in sorted(set(locations))[:5]:
                print("      %s:%d" % (path, lineno))
            suggestions = difflib.get_close_matches(name, available, n=3, cutoff=0.7)
            if suggestions:
                print("      nearest available: %s" % ", ".join(suggestions))
    else:
        print("OK: every referenced cv2 name exists in this build")

    if args.json_out:
        report = {
            "cv2_file": str(resolved),
            "cv2_version": str(getattr(cv2, "__version__", "unknown")),
            "sources": sources,
            "checked": len(all_uses),
            "missing": {name: [{"file": p, "line": n} for p, n in sorted(set(locs))] for name, locs in missing.items()},
        }
        Path(args.json_out).write_text(json.dumps(report, indent=2, ensure_ascii=False), encoding="utf-8")
        print("json report: %s" % args.json_out)

    return 1 if missing else 0


if __name__ == "__main__":
    sys.exit(main())

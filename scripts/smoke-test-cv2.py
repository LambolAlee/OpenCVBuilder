#!/usr/bin/env python3
"""Smoke test for a trimmed OpenCV python build.

Checks, in order:
  A. the package imports and reports the expected version;
  B. the module surface is trimmed the way we configured it (no GUI / video / dnn);
  C. the exact cv2 call chain used by the OCR projects works end to end
     (grayscale -> threshold -> morphology -> contours -> concat -> bmp io,
      plus perspective / drawing / png codec paths);
  D. the extension has no dependency outside the Windows system DLL set, i.e.
     no msvcp140 / vcruntime140 / ucrtbase / Media Foundation / d3d11 imports
     (this is what makes it loadable on Windows 7 without a VC++ redist);
  E. the extension is small enough.

Usage:
  python smoke-test-cv2.py --cv2-root dist/staging --pyd dist/staging/cv2/cv2.pyd
"""

import argparse
import re
import shutil
import sys
import tempfile
import traceback
from pathlib import Path

FAILURES = []

ALLOWED_IMPORTS = {
    "python3.dll",
    "kernel32.dll",
    "user32.dll",
    "gdi32.dll",
    "advapi32.dll",
    "wsock32.dll",
    "ws2_32.dll",
    "ole32.dll",
    "oleaut32.dll",
    "comdlg32.dll",
    "shlwapi.dll",
    "shell32.dll",
    "msvcrt.dll",
    "version.dll",
    "iphlpapi.dll",
    "crypt32.dll",
    "bcrypt.dll",
    "winmm.dll",
}

# python3.dll is used with the limited API; python38.dll / python311.dll appear when
# the extension is linked against one exact interpreter (PYTHON3_LIMITED_API=OFF).
ALLOWED_IMPORT_PATTERNS = [
    re.compile(r"^python3[0-9]*\.dll$"),
]

FORBIDDEN_IMPORT_PATTERNS = [
    r"^msvcp\d+.*\.dll$",
    r"^vcruntime\d+.*\.dll$",
    r"^ucrtbase.*\.dll$",
    r"^api-ms-win-crt-.*\.dll$",
    r"^mf.*\.dll$",
    r"^dxgi\.dll$",
    r"^d3d11\.dll$",
    r"^d3d12\.dll$",
]


def check(name, condition, detail=""):
    if condition:
        print("[PASS] %s" % name)
        return True
    msg = "[FAIL] %s%s" % (name, (" :: " + detail) if detail else "")
    print(msg)
    FAILURES.append(msg)
    return False


# --------------------------------------------------------------------------- PE
def pe_imports(path):
    """Return the list of imported DLL names of a PE32/PE32+ image."""
    data = path.read_bytes()
    if data[:2] != b"MZ":
        raise SystemExit("not an MZ executable: %s" % path)
    e_lfanew = int.from_bytes(data[0x3C:0x40], "little")
    if data[e_lfanew:e_lfanew + 4] != b"PE\0\0":
        raise SystemExit("missing PE signature: %s" % path)
    coff = e_lfanew + 4
    number_of_sections = int.from_bytes(data[coff + 2:coff + 4], "little")
    size_of_optional_header = int.from_bytes(data[coff + 16:coff + 18], "little")
    optional = coff + 20
    magic = int.from_bytes(data[optional:optional + 2], "little")
    is_pe32 = magic == 0x10B
    data_dir_off = optional + (96 if is_pe32 else 112)
    import_rva = int.from_bytes(data[data_dir_off + 8:data_dir_off + 12], "little")
    if import_rva == 0:
        return []
    section_table = optional + size_of_optional_header

    def rva_to_offset(rva):
        for index in range(number_of_sections):
            base = section_table + index * 40
            virtual_size = int.from_bytes(data[base + 8:base + 12], "little")
            virtual_address = int.from_bytes(data[base + 12:base + 16], "little")
            raw_size = int.from_bytes(data[base + 16:base + 20], "little")
            raw_ptr = int.from_bytes(data[base + 20:base + 24], "little")
            span = max(virtual_size, raw_size)
            if virtual_address <= rva < virtual_address + span:
                return rva - virtual_address + raw_ptr
        raise SystemExit("cannot map RVA 0x%x to a file offset" % rva)

    names = []
    offset = rva_to_offset(import_rva)
    while True:
        descriptor = data[offset:offset + 20]
        if len(descriptor) < 20 or descriptor == b"\0" * 20:
            break
        name_rva = int.from_bytes(descriptor[12:16], "little")
        if name_rva:
            name_off = rva_to_offset(name_rva)
            end = data.index(b"\0", name_off)
            names.append(data[name_off:end].decode("ascii", "replace"))
        offset += 20
        if len(names) > 512:
            break
    return names


def find_pyd(cv2_root):
    candidates = []
    for pattern in ("cv2.pyd", "cv2*.pyd", "cv2*.dll"):
        candidates.extend(cv2_root.glob(pattern))
    candidates = [p for p in candidates if p.is_file()]
    if not candidates:
        return None
    candidates.sort(key=lambda p: p.stat().st_size, reverse=True)
    return candidates[0]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cv2-root", required=True, help="directory that contains the cv2 package")
    parser.add_argument("--pyd", default="", help="path to the python extension (auto detected when omitted)")
    parser.add_argument("--max-mb", type=float, default=20.0, help="warn above this extension size, default 20")
    parser.add_argument("--version", default="4.11", help="expected cv2 version prefix")
    args = parser.parse_args()

    cv2_root = Path(args.cv2_root).resolve()
    if not (cv2_root / "cv2" / "__init__.py").is_file():
        print("[FAIL] %s does not look like a staging root with a cv2 package" % cv2_root)
        return 1
    sys.path.insert(0, str(cv2_root))
    for mod in [m for m in list(sys.modules) if m == "cv2" or m.startswith("cv2.")]:
        del sys.modules[mod]

    print("== A. import")
    import cv2
    import numpy as np

    print("cv2 file     : %s" % cv2.__file__)
    print("cv2 version  : %s" % cv2.__version__)
    print("numpy version: %s" % np.__version__)
    check("package is the staged one", str(cv2_root) in str(Path(cv2.__file__).resolve().parent.parent),
          str(cv2.__file__))
    check("version prefix %s" % args.version, str(cv2.__version__).startswith(args.version), str(cv2.__version__))

    info = cv2.getBuildInformation()
    for line in info.splitlines():
        lowered = line.lower()
        if any(key in lowered for key in ("opencv version", "gui:", "media i/o", "video i/o",
                                          "parallel framework", "python 3:")):
            print("  build: %s" % line.strip())
    check("imgcodecs compiled in", "imgcodecs" in info)
    check("python 3 bindings compiled in", "python 3:" in info.lower())

    print("\n== B. module surface")
    required = [
        "imread", "imwrite", "imencode", "imdecode",
        "cvtColor", "resize", "copyMakeBorder", "warpPerspective", "getPerspectiveTransform",
        "boxPoints", "minAreaRect",
        "threshold", "equalizeHist", "findContours", "boundingRect", "contourArea",
        "dilate", "erode", "bitwise_or", "bitwise_and", "bitwise_not", "getStructuringElement",
        "hconcat", "vconcat", "fillPoly", "polylines", "putText", "rotate", "invert", "multiply",
        "split", "merge", "mean", "GaussianBlur", "Canny", "flip", "transpose", "normalize",
        "getBuildInformation", "Mat",
    ]
    missing = [name for name in required if not hasattr(cv2, name)]
    check("required functions present", not missing, "missing: %s" % missing)

    trimmed = ["imshow", "namedWindow", "waitKey", "destroyAllWindows", "VideoCapture",
               "VideoWriter", "dnn", "setWindowTitle"]
    still_there = [name for name in trimmed if hasattr(cv2, name)]
    check("GUI/video/dnn modules are trimmed out", not still_there, "still present: %s" % still_there)

    print("\n== C. functional call chain")
    tmpdir = Path(tempfile.mkdtemp(prefix="cv2smoke-"))
    try:
        image = np.full((200, 300, 3), 255, dtype=np.uint8)
        for y in (20, 60, 100, 140, 180):
            image[y:y + 2, 10:290] = 0
        for x in (10, 80, 150, 220, 288):
            image[10:190, x:x + 2] = 0
        image[40:52, 90:200] = (90, 90, 90)

        gray = cv2.cvtColor(image, cv2.COLOR_BGR2GRAY)
        check("cvtColor returns 2D gray", gray.ndim == 2 and gray.shape == (200, 300))

        equalized = cv2.equalizeHist(gray)
        _, binary = cv2.threshold(equalized, 120, 255, cv2.THRESH_BINARY_INV | cv2.THRESH_OTSU)
        values = set(np.unique(binary).tolist())
        check("threshold(Otsu) is binary", values.issubset({0, 255}), str(sorted(values)))

        kernel = np.ones((3, 3), dtype=np.uint8)
        dilated = cv2.dilate(binary, kernel)
        eroded = cv2.erode(dilated, kernel)
        merged = cv2.bitwise_or(dilated, eroded)
        contours, hierarchy = cv2.findContours(merged.copy(), cv2.RETR_LIST, cv2.CHAIN_APPROX_SIMPLE)
        check("findContours found cells", len(contours) > 0, "%d contours" % len(contours))
        rects = [cv2.boundingRect(c) for c in contours]
        check("boundingRect sizes", all(r[2] > 0 and r[3] > 0 for r in rects))

        stacked = cv2.hconcat([image, image])
        check("hconcat doubles width", stacked.shape == (200, 600, 3), str(stacked.shape))

        bmp_path = tmpdir / "table.bmp"
        ok = cv2.imwrite(str(bmp_path), stacked)
        check("imwrite bmp", bool(ok) and bmp_path.is_file())
        reloaded = cv2.imread(str(bmp_path), cv2.IMREAD_UNCHANGED)
        check("imread bmp roundtrip is lossless",
              reloaded is not None and reloaded.shape == stacked.shape and np.array_equal(reloaded, stacked))
        check("imread missing file returns None", cv2.imread(str(tmpdir / "nope.bmp")) is None)

        ok, png_buf = cv2.imencode(".png", image)
        png_bytes = png_buf.tobytes()
        check("imencode png", bool(ok) and png_bytes[:8] == b"\x89PNG\r\n\x1a\n")
        decoded = cv2.imdecode(np.frombuffer(png_bytes, dtype=np.uint8), cv2.IMREAD_COLOR)
        check("imdecode png roundtrip is lossless", decoded is not None and np.array_equal(decoded, image))

        src = np.array([[10, 10], [280, 15], [290, 180], [5, 190]], dtype=np.float32)
        dst = np.array([[0, 0], [299, 0], [299, 199], [0, 199]], dtype=np.float32)
        matrix = cv2.getPerspectiveTransform(src, dst)
        warped = cv2.warpPerspective(image, matrix, (300, 200), borderMode=cv2.BORDER_REPLICATE)
        check("warpPerspective output shape", warped.shape == (200, 300, 3), str(warped.shape))

        padded = cv2.copyMakeBorder(warped, 10, 10, 10, 10, cv2.BORDER_CONSTANT, value=(0, 0, 0))
        check("copyMakeBorder grows both axes", padded.shape == (220, 320, 3), str(padded.shape))

        canvas = padded.copy()
        box = cv2.boxPoints(cv2.minAreaRect(src))
        cv2.fillPoly(canvas, [np.int32(box)], (0, 255, 0))
        cv2.polylines(canvas, [np.int32(box)], True, (255, 0, 0), 2)
        cv2.putText(canvas, "A1", (12, 40), cv2.FONT_HERSHEY_SIMPLEX, 1.0, (0, 0, 255), 2)
        check("fillPoly/polylines/putText draw on the image", not np.array_equal(canvas, padded))

        rotated = cv2.rotate(padded, cv2.ROTATE_180)
        check("rotate 180 shape", rotated.shape == padded.shape)
        invert_src = np.eye(16, dtype=np.float32) * np.float32(2.0)
        ok, inverted = cv2.invert(invert_src)
        invert_expected = np.eye(16, dtype=np.float32) * np.float32(0.5)
        check("invert inverts a matrix", np.allclose(inverted, invert_expected, atol=1e-5))
        product = cv2.multiply(image, image, scale=1.0 / 255.0)
        check("multiply works", product is not None and product.shape == image.shape)
        channels = cv2.split(padded)
        check("split returns 3 channels", len(channels) == 3)
        check("merge works", cv2.merge(channels).shape == padded.shape)
        check("mean returns 4 values", len(cv2.mean(padded)) == 4)
        blurred = cv2.GaussianBlur(gray, (5, 5), 0)
        check("GaussianBlur works", blurred.shape == gray.shape)
        edges = cv2.Canny(gray, 50, 150)
        check("Canny works", edges.shape == gray.shape)
    except Exception as exc:  # keep going so the dependency/size checks still report
        check("functional call chain completed without exception", False, repr(exc))
    finally:
        shutil.rmtree(str(tmpdir), ignore_errors=True)

    print("\n== D. Windows 7 / static CRT dependency check")
    pyd = Path(args.pyd).resolve() if args.pyd else find_pyd(cv2_root / "cv2")
    if pyd is None or not pyd.is_file():
        FAILURES.append("[FAIL] python extension not found under %s" % (cv2_root / "cv2"))
        print(FAILURES[-1])
    else:
        print("extension: %s" % pyd)
        imports = pe_imports(pyd)
        print("imports  : %s" % ", ".join(imports))
        unexpected = [
            name for name in imports
            if name.lower() not in ALLOWED_IMPORTS
            and not any(p.match(name.lower()) for p in ALLOWED_IMPORT_PATTERNS)
        ]
        check("only system DLLs are imported", not unexpected, "unexpected: %s" % unexpected)
        forbidden = []
        for name in imports:
            for pattern in FORBIDDEN_IMPORT_PATTERNS:
                if re.match(pattern, name.lower()):
                    forbidden.append(name)
                    break
        check("no VC++ redist / Media Foundation / d3d11 dependency", not forbidden,
              "forbidden: %s" % forbidden)
        size_mb = pyd.stat().st_size / (1024.0 * 1024.0)
        print("extension size: %.2f MB" % size_mb)
        if size_mb > args.max_mb:
            print("[WARN] extension is larger than %.1f MB, trim more modules or codecs" % args.max_mb)

    print("\n== summary")
    if FAILURES:
        for failure in FAILURES:
            print(failure)
        print("SMOKE TEST FAILED (%d checks)" % len(FAILURES))
        return 1
    print("SMOKE TEST PASSED")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except SystemExit:
        raise
    except Exception:
        traceback.print_exc()
        sys.exit(2)

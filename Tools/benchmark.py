#!/usr/bin/env python3
"""Launch a new Leaf process per sample. The macOS Python and Dispatch clocks both use mach_absolute_time."""
import argparse
import csv
import json
import math
import statistics
import subprocess
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MIB = 1024 * 1024


def fixtures(large=False, stress=False):
    def repeat(row, size):
        return row * (size // len(row)) + b" " * (size % len(row))

    examples = ROOT / "Examples"
    for name in ["随记.txt", "深圳湾.md", "Tide.swift", "session.json"]:
        yield name, (examples / name).read_bytes()
    markdown = ("## 早晨的海岸线\n\n风从桥下吹过，一只白鹭掠过水面。Shenzhen Bay · 07:30\n"
                "- **镜头** 35 mm\n- \x60RAW\x60 和 JPEG\n\n").encode()
    row = b"2026-12-29T10:00:00Z INFO render task=thumbnail path=Bay-0024.dng duration=14ms ok\n"
    yield "100KiB.md", repeat(markdown, 100 * 1024)
    yield "10MiB.log", repeat(row, 10 * MIB)
    yield "1MiB.json", b'{"frames":  [' + b'12,' * ((MIB - 14) // 3) + b'0]}'
    if large:
        yield "50MiB.log", repeat(row, 50 * MIB)
    if stress:
        # A very long paragraph is common even when the file has many lines.
        yield "8MiB-CRLF.json", b'{"payload":"' + b'x' * (8 * MIB - 16) + b'"}\r\n'
        yield "32MiB-multi.json", b'{"frames":[' + b'12,' * ((32 * MIB - 25) // 3) + b'0],\n"ok":true}\n'
        tail = b'",\n' + b'{"ok":true},\n' * 5000 + b'0]\n'
        yield "18MiB-dense.json", b'["' + b'x' * (18 * MIB - len(tail) - 2) + tail


def unicode_fixtures():
    def fill(size, pattern, prefix=b"", suffix=b""):
        row = pattern.encode()
        copies, tail = divmod(size - len(prefix) - len(suffix), len(row))
        return prefix + row * copies + b" " * tail + suffix

    yield "1MiB-BOM.txt", fill(MIB, "从公园沿着栈道走向海面。Cafe\u0301 · 晴间多云 🌤️ · 海岸线 👨‍👩‍👧‍👦\r\n",
                               prefix=b"\xef\xbb\xbf")
    yield "10MiB-Chinese.md", fill(10 * MIB, "## 深圳湾 · 清晨\n\n从人才公园出发，沿海岸慢行。**风向** 东北，潮水渐退 🌊\n\n"
                                  "- 镜头 35 mm，快门 1/125 秒\n- 白鹭飞向海面，倒影留在水中。\n\n")
    yield "50MiB-mixed.log", fill(50 * MIB, "2026-12-29T06:30:05Z INFO 相机 01 · 照片已保存 路径=/深圳湾/白鹭/IMG_0001.dng "
                                  "图片宽度=6048 elapsed=19ms ✅\n")
    tail = b'",\n' + '{"章节":"海岸手记"},\n'.encode() * 5000 + b'0]\n'
    yield "18MiB-Chinese.json", fill(18 * MIB, "天光、潮汐、候鸟与桥下的倒影 🌅 ", b'["', tail)


def p95(values):
    return sorted(values)[math.ceil(len(values) * 0.95) - 1]


def run(exe, file, preview=False):
    start = time.clock_gettime_ns(time.CLOCK_UPTIME_RAW)
    proc = subprocess.run([exe, "--leaf-benchmark-preview" if preview else "--leaf-benchmark", file], stdout=subprocess.PIPE,
                          text=True, check=True, timeout=180)
    result = json.loads(proc.stdout)
    result["launch_ns"] = result.pop("ready_ns") - start
    assert time.clock_gettime_ns(time.CLOCK_UPTIME_RAW) - start >= result["launch_ns"] >= result["open_ns"] > 0
    assert result["mode"] == file.suffix[1:] and len(result["edits_ns"]) == 48
    result["indexed"] = result["lines"] != 0
    if not result["indexed"]:
        result["lines"] = file.read_bytes().count(b"\n") + 1
    return {"name": file.name, "bytes": file.stat().st_size, **result}


def report(runs, output):
    fields = ["launch", "open", "insert", "commit", "jump", "encode", "undo"]
    with (output / "summary.csv").open("w", newline="") as f:
        writer = csv.writer(f)
        writer.writerow(["file", "bytes", "lines", "launches", "edits"] +
                        [k + "_ms_" + stat for k in fields for stat in ("p50", "p95")] + ["peak_rss_mib", "indexed"])
        for name in dict.fromkeys(r["name"] for r in runs):
            samples = [r for r in runs if r["name"] == name]
            edits = [e for s in samples for e in s["edits_ns"]]
            columns = [[s[k] for s in samples] for k in ("launch_ns", "open_ns")]
            columns += [[e[i] for e in edits] for i in range(2)]
            columns += [[j for s in samples for j in s["jump_ns"]], [s["encode_ns"] for s in samples]]
            columns.append([t for s in samples for t in s["undo_ns"]])
            values = [round(t / 1e6, 3) for c in columns for t in (statistics.median(c), p95(c))]
            writer.writerow([name, samples[0]["bytes"], samples[0]["lines"], len(samples), len(edits)] +
                            values + [round(max(s["peak_rss"] for s in samples) / MIB, 1), samples[0]["indexed"]])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=ROOT / "build/Leaf.app")
    parser.add_argument("--runs", type=int, default=5)
    parser.add_argument("--only", nargs="+", help="fixture file names")
    parser.add_argument("--large", action="store_true", help="Include a 50 MiB log with hundreds of thousands of lines.")
    parser.add_argument("--stress", action="store_true", help="Include long JSON records with CRLF and short trailing lines.")
    parser.add_argument("--unicode", action="store_true", help="Run the four multilingual documents with Chinese and emoji.")
    parser.add_argument("--documents", action="store_true", help="Generate four large notebooks, a 144 MiB log and 100 MiB of single-line JSON.")
    parser.add_argument("--preview", action="store_true", help="Edit Markdown in a live split and record preview and scroll times.")
    parser.add_argument("--out", type=Path, default=ROOT / "build/Performance")
    args = parser.parse_args()
    if sum((args.unicode, args.documents, args.large or args.stress)) > 1:
        parser.error("--unicode and --documents are independent sets. Run each separately.")
    args.out.mkdir(parents=True, exist_ok=True)
    results = []
    with tempfile.TemporaryDirectory(prefix="leaf-bench-") as tmp:
        files = []
        if args.documents:
            from large_documents import generate
            manifest = generate(Path(tmp), only=args.only, preview=args.preview)
            files = [Path(tmp, row["name"]) for row in manifest["files"]]
            (args.out / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n")
        else:
            selected = unicode_fixtures() if args.unicode else fixtures(args.large, args.stress)
            for name, contents in selected:
                if (args.preview and not name.endswith(".md")) or (args.only and name not in args.only):
                    continue
                file = Path(tmp, name)
                file.write_bytes(contents)
                files.append(file)
        if not files or args.runs < 1:
            parser.error("Choose at least one fixture and one run.")
        for i in range(args.runs):
            for file in files[i % len(files):] + files[:i % len(files)]:
                result = run(args.app.resolve() / "Contents/MacOS/Leaf", file, args.preview)
                results.append(result)
                print(i + 1, file.name, "launch %.1f ms, edit+commit p95 %.2f ms" %
                      (result["launch_ns"] / 1e6, p95([e[1] for e in result["edits_ns"]]) / 1e6),
                      flush=True)
                (args.out / "samples.json").write_text(json.dumps(results, ensure_ascii=False))
                report(results, args.out)


if __name__ == "__main__":
    main()

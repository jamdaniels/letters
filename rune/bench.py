#!/usr/bin/env python3
"""Launch-time and memory benchmark for Letters Rune (macOS).

Runs isolated launches using a temporary `RUNE_DIRS_ROOT` (never touches the user's real session),
collects Rune launch marks (`LETTERS_LAUNCH_MARKS=1`), and measures `phys_footprint` / peak / RSS
across multiple note counts and note lengths.

Examples:
    python3 rune/bench.py                          # default CPU mode across all scenarios
    python3 rune/bench.py --compare-gpu            # compare CPU (`only`) vs Metal GPU (`off`)
    python3 rune/bench.py --runs 5 --settle 12     # 5 warm runs + 12s idle rest measurement
    python3 rune/bench.py --with-real-session      # include an isolated copy of your session.json
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path

DEFAULT_EXE = Path(__file__).resolve().parent / "target/bundle/Letters Rune.app/Contents/MacOS/letters"
INSTALLED_EXE = Path.home() / "Applications/Letters Rune.app/Contents/MacOS/letters"
REAL_SESSION = Path.home() / "Library/Application Support/Letters/session.json"

SIZE_RE = re.compile(r"([\d.]+)\s*(B|KB|KiB|MB|MiB|GB|GiB)", re.IGNORECASE)
UNIT_MIB = {
    "b": 1 / (1024 * 1024),
    "kb": 1 / 1024,
    "kib": 1 / 1024,
    "mb": 1.0,
    "mib": 1.0,
    "gb": 1024.0,
    "gib": 1024.0,
}


def parse_mib(line: str) -> float | None:
    m = SIZE_RE.search(line)
    if not m:
        return None
    return float(m.group(1)) * UNIT_MIB[m.group(2).lower()]


def measure_mem(pid: int) -> dict[str, float | None]:
    fp = subprocess.run(["footprint", "-p", str(pid)], capture_output=True, text=True)
    phys = peak = None
    for line in fp.stdout.splitlines():
        if "phys_footprint:" in line:
            phys = parse_mib(line)
        elif "phys_footprint_peak:" in line:
            peak = parse_mib(line)
    ps = subprocess.run(["ps", "-o", "rss=", "-p", str(pid)], capture_output=True, text=True)
    rss = int(ps.stdout.strip()) / 1024.0 if ps.stdout.strip().isdigit() else None
    return {"phys_mb": phys, "peak_mb": peak, "rss_mb": rss}


def parse_marks(stderr: str) -> dict[str, float]:
    marks: dict[str, float] = {}
    for line in stderr.splitlines():
        if line.startswith("launch-mark "):
            parts = line.split()
            if len(parts) == 3 and parts[2].isdigit():
                marks[parts[1]] = int(parts[2]) / 1000.0
    return marks


def make_text(approx_bytes: int, seed: int) -> str:
    if approx_bytes == 0:
        return ""
    para = (
        f"Note {seed}: The quick brown fox jumps over the lazy dog while testing "
        "plain-text layout, soft wrapping, and memory usage in Letters.\n\n"
    )
    reps = max(1, approx_bytes // len(para))
    return (para * reps)[:approx_bytes]


def build_scenarios(include_real: bool) -> list[tuple[str, dict | Path]]:
    scenarios: list[tuple[str, dict | Path]] = [
        ("empty", {"tabs": [{"title": "Untitled", "content": ""}], "active_tab": 0}),
        (
            "3-short (1KB)",
            {
                "tabs": [{"title": f"Short {i+1}", "content": make_text(1_000, i)} for i in range(3)],
                "active_tab": 0,
            },
        ),
        (
            "5-short (1KB)",
            {
                "tabs": [{"title": f"Short {i+1}", "content": make_text(1_000, i)} for i in range(5)],
                "active_tab": 0,
            },
        ),
        (
            "3-long (50KB)",
            {
                "tabs": [{"title": f"Long {i+1}", "content": make_text(50_000, i)} for i in range(3)],
                "active_tab": 0,
            },
        ),
        (
            "5-long (100KB)",
            {
                "tabs": [{"title": f"Long {i+1}", "content": make_text(100_000, i)} for i in range(5)],
                "active_tab": 0,
            },
        ),
    ]
    if include_real and REAL_SESSION.exists():
        scenarios.append(("real-session", REAL_SESSION))
    return scenarios


def run_once(exe: Path, mode: str, payload: dict | Path, launch_wait: float, settle_wait: float) -> dict:
    with tempfile.TemporaryDirectory(prefix="letters-bench-") as d:
        cfg = Path(d) / "config" / "Letters"
        cfg.mkdir(parents=True, exist_ok=True)
        if isinstance(payload, Path):
            shutil.copy2(payload, cfg / "session.json")
        else:
            (cfg / "session.json").write_text(json.dumps(payload))

        env = os.environ.copy()
        env["RUNE_DIRS_ROOT"] = d
        env["RUNE_CPU_FIRST"] = mode
        env["LETTERS_LAUNCH_MARKS"] = "1"

        proc = subprocess.Popen([str(exe)], env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        try:
            time.sleep(launch_wait)
            at_launch = measure_mem(proc.pid)
            at_rest = None
            if settle_wait > 0:
                time.sleep(settle_wait)
                at_rest = measure_mem(proc.pid)
        finally:
            proc.terminate()
            try:
                _, stderr_bytes = proc.communicate(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()
                _, stderr_bytes = proc.communicate()

        marks = parse_marks(stderr_bytes.decode(errors="replace"))
        first_frame = (
            marks.get("frame.first.cpu")
            or marks.get("frame.first.presented")
            or marks.get("frame.first.encoded")
            or marks.get("window.shown")
        )
        return {
            "first_frame_ms": first_frame,
            "window_shown_ms": marks.get("window.shown"),
            "launch_phys_mb": at_launch["phys_mb"],
            "launch_peak_mb": at_launch["peak_mb"],
            "launch_rss_mb": at_launch["rss_mb"],
            "rest_phys_mb": at_rest["phys_mb"] if at_rest else None,
        }


def fmt(val: float | None, suffix: str = "") -> str:
    return "-" if val is None else f"{val:.1f}{suffix}"


def main() -> None:
    ap = argparse.ArgumentParser(description="Benchmark Letters Rune launch speed and memory.")
    ap.add_argument("--exe", type=Path, default=None, help="Path to letters binary")
    ap.add_argument("--runs", type=int, default=3, help="Warm runs per scenario (default: 3)")
    ap.add_argument("--launch-wait", type=float, default=2.0, help="Seconds after launch to sample")
    ap.add_argument("--settle", type=float, default=0.0, help="Extra idle seconds before rest sample")
    ap.add_argument("--compare-gpu", action="store_true", help="Benchmark both CPU (only) and GPU (off)")
    ap.add_argument("--with-real-session", action="store_true", help="Include isolated copy of real session")
    ap.add_argument("--json", type=Path, default=None, help="Write raw results to JSON file")
    args = ap.parse_args()

    exe = args.exe or (INSTALLED_EXE if INSTALLED_EXE.exists() else DEFAULT_EXE)
    if not exe.exists():
        sys.exit(f"binary not found: {exe} (run ./build.sh first)")

    modes = ["only", "off"] if args.compare_gpu else ["only"]
    scenarios = build_scenarios(args.with_real_session)

    print(f"Binary: {exe} ({exe.stat().st_size / (1024 * 1024):.1f} MiB)")
    print(f"Runs: 1 cold-ish + {args.runs} warm | launch_wait={args.launch_wait}s | settle={args.settle}s\n")

    header = (
        f"{'Scenario':<16} {'Mode':<5} {'Cold Frame':>10} {'Warm Frame':>10} "
        f"{'Footprint':>10} {'Peak':>9} {'RSS':>9}"
    )
    if args.settle > 0:
        header += f" {'Rest':>9}"
    print(header)
    print("-" * len(header))

    all_results = []
    for name, payload in scenarios:
        for mode in modes:
            cold = run_once(exe, mode, payload, args.launch_wait, 0.0)
            warms = [
                run_once(exe, mode, payload, args.launch_wait, args.settle if i == args.runs - 1 else 0.0)
                for i in range(args.runs)
            ]
            warm_frames = [r["first_frame_ms"] for r in warms if r["first_frame_ms"] is not None]
            warm_phys = [r["launch_phys_mb"] for r in warms if r["launch_phys_mb"] is not None]
            warm_peak = [r["launch_peak_mb"] for r in warms if r["launch_peak_mb"] is not None]
            warm_rss = [r["launch_rss_mb"] for r in warms if r["launch_rss_mb"] is not None]
            rest_phys = [r["rest_phys_mb"] for r in warms if r["rest_phys_mb"] is not None]

            summary = {
                "scenario": name,
                "mode": mode,
                "cold_first_frame_ms": cold["first_frame_ms"],
                "warm_first_frame_ms": statistics.median(warm_frames) if warm_frames else None,
                "phys_mb": statistics.median(warm_phys) if warm_phys else None,
                "peak_mb": max(warm_peak) if warm_peak else None,
                "rss_mb": statistics.median(warm_rss) if warm_rss else None,
                "rest_phys_mb": rest_phys[-1] if rest_phys else None,
            }
            all_results.append(summary)

            row = (
                f"{name:<16} {mode:<5} {fmt(summary['cold_first_frame_ms'], ' ms'):>10} "
                f"{fmt(summary['warm_first_frame_ms'], ' ms'):>10} "
                f"{fmt(summary['phys_mb'], ' MB'):>10} "
                f"{fmt(summary['peak_mb'], ' MB'):>9} "
                f"{fmt(summary['rss_mb'], ' MB'):>9}"
            )
            if args.settle > 0:
                row += f" {fmt(summary['rest_phys_mb'], ' MB'):>9}"
            print(row, flush=True)

    if args.json:
        args.json.write_text(json.dumps(all_results, indent=2) + "\n")


if __name__ == "__main__":
    main()

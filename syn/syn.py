# Copyright 2026 Tim Fischer
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

"""Synthesizes the points of `syn/points.toml` onto ASAP7 and prints area and timing per point.

Usage: python3 syn/syn.py [filter] [--jobs N]. Needs `yosys` with the slang plugin and OpenSTA's
`sta` on the path, or in `YOSYS` and `STA`, and the ASAP7 liberty files in `ASAP7_LIB`. Each
point's files land in `build/syn/<point>/`, the table in `build/syn/summary.md`.
"""

import argparse
import concurrent.futures
import itertools
import json
import os
import re
import subprocess
import sys
import time
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SYN = ROOT / "syn"
OUT = ROOT / "build" / "syn"
# The mapping target, in ps. Tight, so that ABC buffers and sizes for delay.
PERIOD = 100
TIMEOUT = 1800  # s per tool run
MAX_RSS = 8 << 20  # KiB per tool run
GROUPS = ["reg2reg", "in2reg", "reg2out", "in2out"]


def points(filt):
    """Yields (name, module, params) for each point whose name holds `filt`."""
    table = tomllib.loads((SYN / "points.toml").read_text())
    for module, entries in table.items():
        for entry in entries:
            keys = list(entry)
            values = [v if isinstance(v, list) else [v] for v in entry.values()]
            for combo in itertools.product(*values):
                params = dict(zip(keys, combo))
                name = ".".join(
                    [module]
                    + [
                        f"{k}={int(v) if isinstance(v, bool) else v}"
                        for k, v in params.items()
                    ]
                )
                if filt in name:
                    yield name, module, params


def run(cmd, env, log):
    """Runs `cmd`, killing it past `TIMEOUT` or `MAX_RSS`. Returns its exit code."""
    with open(log, "w") as f:
        p = subprocess.Popen(
            cmd, env=env, stdout=f, stderr=subprocess.STDOUT, start_new_session=True
        )
        start = time.monotonic()
        while p.poll() is None:
            time.sleep(0.5)
            rss = 0
            ps = subprocess.run(
                ["ps", "-A", "-o", "pgid=,rss="],
                check=False,
                capture_output=True,
                text=True,
            )
            for line in ps.stdout.splitlines():
                pgid, kib = line.split()
                if int(pgid) == p.pid:
                    rss += int(kib)
            over = (
                "time"
                if time.monotonic() - start > TIMEOUT
                else "memory"
                if rss > MAX_RSS
                else None
            )
            if over:
                os.killpg(p.pid, 9)
                p.wait()
                f.write(f"\nsyn.py: killed, over the {over} limit\n")
                return -1
        return p.returncode


def filelist(module, out):
    """The design files of the wrapper, without the simulation checks the dev build binds in."""
    top = f"syn_tl_{module}"
    res = subprocess.run(
        ["astli", "files", "--top", top],
        cwd=ROOT,
        capture_output=True,
        text=True,
        check=True,
    )
    lines = [l for l in res.stdout.splitlines() if "/checks/" not in l]
    f = out / "files.f"
    f.write_text("\n".join(lines) + "\n")
    return f


def synth(point, libs, env):
    name, module, params = point
    out = OUT / name
    out.mkdir(parents=True, exist_ok=True)
    env = dict(
        env,
        TOP=f"syn_tl_{module}",
        FLIST=str(filelist(module, out)),
        PARAMS=" ".join(
            f"{k}={int(v) if isinstance(v, bool) else v}" for k, v in params.items()
        ),
        LIBS=" ".join(libs),
        PERIOD=str(PERIOD),
        OUT=str(out),
    )
    row = {"name": name}
    yosys = env.get("YOSYS", "yosys")
    if run([yosys, "-q", "-c", str(SYN / "synth.tcl")], env, out / "yosys.log") != 0:
        row["error"] = f"yosys, see {out / 'yosys.log'}"
        return row
    sta = env.get("STA", "sta")
    if (
        run(
            [sta, "-no_init", "-no_splash", "-exit", str(SYN / "sta.tcl")],
            env,
            out / "sta.log",
        )
        != 0
    ):
        row["error"] = f"sta, see {out / 'sta.log'}"
        return row

    design = json.loads((out / "stat.json").read_text())["design"]
    row["area"] = design["area"]
    row["flops"] = sum(n for c, n in design["num_cells_by_type"].items() if "DFF" in c)
    for line in (out / "sta.log").read_text().splitlines():
        f = line.split()
        if len(f) == 4 and f[0] in GROUPS:
            row[f[0]] = None if f[1] == "-" else float(f[1])
            row[f[0] + "_ends"] = f"{f[2]} → {f[3]}"
    return row


def nand2_area(libs):
    """The area of the smallest NAND2, the unit of a gate equivalent."""
    for lib in libs:
        m = re.search(
            r"cell \(NAND2xp33_ASAP7_75t_R\)\s*\{\s*area\s*:\s*([\d.]+)",
            Path(lib).read_text(),
        )
        if m:
            return float(m.group(1))
    sys.exit("syn.py: no NAND2xp33_ASAP7_75t_R in the liberty files")


def table(rows, ge):
    head = "| Point | Area µm² | kGE | Flops | reg→reg | in→reg | reg→out | in→out |"
    lines = [head, "|" + "---|" * 8]
    for r in rows:
        if "error" in r:
            lines.append(f"| {r['name']} | {r['error']} |" + " |" * 6)
            continue
        ps = ["-" if r.get(g) is None else f"{r[g]:.0f}" for g in GROUPS]
        lines.append(
            f"| {r['name']} | {r['area']:.1f} | {r['area'] / ge / 1000:.2f} | {r['flops']} | "
            + " | ".join(ps)
            + " |"
        )
    return "\n".join(lines)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("filter", nargs="?", default="")
    ap.add_argument("--jobs", type=int, default=os.cpu_count())
    args = ap.parse_args()

    lib_dir = os.environ.get("ASAP7_LIB")
    if not lib_dir:
        sys.exit("syn.py: set ASAP7_LIB to the directory of the ASAP7 liberty files")
    libs = sorted(str(p) for p in Path(lib_dir).glob("*.lib"))
    pts = list(points(args.filter))
    if not pts:
        sys.exit(f"syn.py: no point matches '{args.filter}'")

    with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
        rows = list(pool.map(lambda p: synth(p, libs, dict(os.environ)), pts))
    text = table(rows, nand2_area(libs))
    print(text)
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / "summary.md").write_text(text + "\n")
    (OUT / "summary.json").write_text(json.dumps(rows, indent=2) + "\n")
    sys.exit(1 if any("error" in r for r in rows) else 0)


if __name__ == "__main__":
    main()

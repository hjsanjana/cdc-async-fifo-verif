#!/usr/bin/env python3
"""
Mutation testing for the CDC verification flow.

Every bug in bugs/mutations.json is injected into a copy of the RTL and
attacked by three independent methods:

  static   tools/cdc_check.py structural analysis (seconds)
  dynamic  random multi-clock UVM tests with ideal (clean) synchronizers
  meta     the same tests with metastability injection (+cdc_meta=50)

The report shows which method catches which class of bug - the point being
that no single method is enough.

    scripts/mutation_test.py [--only ID,...] [--jobs N]
"""
import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "build" / "mutants"
RTL_FILES = ["cdc_sync.sv", "cdc_primitives.sv", "async_fifo.sv", "cdc_subsystem.sv"]

DYNAMIC = [
    ("cdc_random_test", 1), ("cdc_fast_to_slow_test", 1), ("cdc_slow_to_fast_test", 1),
    ("cdc_near_equal_test", 1), ("cdc_overflow_test", 1), ("cdc_reset_test", 1),
    ("cdc_random_test", 2), ("cdc_near_equal_test", 2), ("cdc_fast_to_slow_test", 2),
]
META_PCT = 50
ERR_RE = re.compile(r"UVM_(?:ERROR|FATAL)[^\[]*\[([A-Z_]+)\]\s*(.*)")


def sh(cmd, log):
    with open(log, "w") as f:
        return subprocess.run(cmd, cwd=ROOT, shell=True, stdout=f, stderr=subprocess.STDOUT).returncode


def first_error(text):
    for line in text.splitlines():
        m = ERR_RE.search(line)
        if m:
            return m.group(1), m.group(2).strip()[:120]
    return "TEST", "test did not pass"


def hunt(sim, logs, jobs, meta):
    items = [(t, s) for t, s in DYNAMIC]
    with ThreadPoolExecutor(max_workers=jobs) as pool:
        futs = {}
        for t, s in items:
            log = logs / f"{t}_{s}_m{meta}.log"
            futs[pool.submit(sh, f"{sim} +UVM_TESTNAME={t} +verilator+seed+{s} +cdc_meta={meta}", log)] = (t, s, log)
        hit = None
        for fut in as_completed(futs):
            t, s, log = futs[fut]
            text = log.read_text(errors="replace")
            if "TEST PASSED" not in text and hit is None:
                hit = (f"{t} (seed {s})", *first_error(text))
        return hit


def run_mutant(mut, jobs):
    work = OUT / "_work"
    logs = OUT / mut["id"]
    shutil.rmtree(logs, ignore_errors=True)
    logs.mkdir(parents=True)
    (work / "rtl").mkdir(parents=True, exist_ok=True)
    for f in RTL_FILES:
        shutil.copy(ROOT / "rtl" / f, work / "rtl" / f)
    tgt = work / "rtl" / mut["file"]
    src = tgt.read_text()
    if mut["find"] not in src:
        return {**mut, "error": "pattern not found"}
    tgt.write_text(src.replace(mut["find"], mut["replace"], 1))
    rtl = " ".join(str(work / "rtl" / f) for f in RTL_FILES)

    res = {**mut}
    rc = sh(f"python3 tools/cdc_check.py --top cdc_subsystem --waivers tools/cdc_waivers.json {rtl}",
            logs / "cdc_check.log")
    text = (logs / "cdc_check.log").read_text()
    viol = [l for l in text.splitlines() if l.startswith("VIOLATION")]
    res["static"] = viol[0].split()[1] if viol else ("ERROR" if rc not in (0, 1) else None)

    if sh(f"make sim BUILD={work} RTL_DIR={work}/rtl", logs / "build.out") != 0:
        res["dynamic"] = res["meta"] = "COMPILE_FAIL"
        return res
    sim = work / "obj" / "Vtb_top"
    res["dynamic"] = hunt(sim, logs, jobs, 0)
    res["meta"] = hunt(sim, logs, jobs, META_PCT)
    return res


def cell(v):
    if v is None:
        return "-"
    if isinstance(v, (list, tuple)):
        return f"**{v[1]}** in {v[0]}"
    return f"**{v}**"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--only", default="")
    ap.add_argument("--jobs", type=int, default=os.cpu_count() or 2)
    args = ap.parse_args()
    muts = json.loads((ROOT / "bugs" / "mutations.json").read_text())
    if args.only:
        muts = [m for m in muts if m["id"] in set(args.only.split(","))]
    OUT.mkdir(parents=True, exist_ok=True)

    results = []
    for m in muts:
        t0 = time.time()
        r = run_mutant(m, args.jobs)
        r["secs"] = round(time.time() - t0)
        caught = any(r.get(k) for k in ("static", "dynamic", "meta"))
        print(f"[{'KILLED' if caught else 'SURVIVED':>8}] {m['id']:<26} static={r.get('static')} "
              f"dynamic={bool(r.get('dynamic'))} meta={bool(r.get('meta'))}", flush=True)
        results.append(r)

    killed = sum(any(r.get(k) for k in ("static", "dynamic", "meta")) for r in results)
    lines = [f"# CDC mutation testing: {killed}/{len(results)} bugs detected\n",
             "| Bug | What was broken | Structural check | Random sim (clean sync) | Random sim + metastability injection |",
             "|---|---|---|---|---|"]
    for r in results:
        lines.append(f"| `{r['id']}` | {r['desc']} | {cell(r.get('static'))} | {cell(r.get('dynamic'))} | {cell(r.get('meta'))} |")
    (OUT / "report.md").write_text("\n".join(lines) + "\n")
    (OUT / "report.json").write_text(json.dumps(results, indent=2, default=str))
    print("\n".join(lines))
    sys.exit(0 if killed == len(results) else 1)


if __name__ == "__main__":
    main()

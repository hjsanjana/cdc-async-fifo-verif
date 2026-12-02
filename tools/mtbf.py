#!/usr/bin/env python3
"""
mtbf.py - synchronizer MTBF estimate for every crossing in the design.

    MTBF = exp(t_res / tau) / (T_w * f_clk * f_data)

  tau    : regeneration time constant of the capture flop
  T_w    : metastability window
  t_res  : time the first stage has to resolve before the next stage samples
           = (stages - 1) * (T_clk - t_cq - t_su - t_route)
  f_data : toggle rate of the crossing signal

The flop parameters below are representative textbook values for a modern
standard-cell flop; replace them with library characterisation data for a
real sign-off. The point of the report is the *shape*: one extra stage buys
many orders of magnitude, and the margin collapses as the clock approaches
the flop's intrinsic delays.
"""
import argparse
import json
import math

SECONDS_PER_YEAR = 365.25 * 24 * 3600

DEFAULT_FLOP = {"tau_ps": 10.0, "tw_ps": 20.0, "tcq_ps": 35.0, "tsu_ps": 25.0, "troute_ps": 20.0}

# Crossings in cdc_subsystem: (name, bits, destination clock, data toggle rate as a
# fraction of the *source* clock). Gray pointers toggle one bit per transfer.
CROSSINGS = [
    ("u_fifo.u_sync_w2r (write ptr, Gray)", 5, "clk_b", "clk_a", 1.0),
    ("u_fifo.u_sync_r2w (read ptr, Gray)",  5, "clk_a", "clk_b", 1.0),
    ("u_cfg.u_req_sync",                    1, "clk_b", "clk_a", 0.05),
    ("u_cfg.u_ack_sync",                    1, "clk_a", "clk_b", 0.05),
    ("u_evt.u_sync (toggle)",               1, "clk_a", "clk_b", 0.10),
]


def mtbf_s(stages, f_clk, f_data, p):
    t_clk = 1.0 / f_clk
    slack = t_clk - (p["tcq_ps"] + p["tsu_ps"] + p["troute_ps"]) * 1e-12
    t_res = max(0.0, (stages - 1) * slack)
    return math.exp(t_res / (p["tau_ps"] * 1e-12)) / (p["tw_ps"] * 1e-12 * f_clk * f_data)


def human(seconds):
    if seconds < 1:
        return f"{seconds * 1e3:.2g} ms"
    if seconds < 3600:
        return f"{seconds:.3g} s"
    if seconds < SECONDS_PER_YEAR:
        return f"{seconds / 3600:.3g} h"
    years = seconds / SECONDS_PER_YEAR
    if years < 1e6:
        return f"{years:,.0f} years"
    return f"1e{math.log10(years):.0f} years"


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--clk-a-mhz", type=float, default=800.0)
    ap.add_argument("--clk-b-mhz", type=float, default=500.0)
    ap.add_argument("--flop", help="JSON file with tau_ps/tw_ps/tcq_ps/tsu_ps/troute_ps")
    ap.add_argument("--target-years", type=float, default=1e4)
    args = ap.parse_args()
    p = dict(DEFAULT_FLOP)
    if args.flop:
        p.update(json.load(open(args.flop)))
    clk = {"clk_a": args.clk_a_mhz * 1e6, "clk_b": args.clk_b_mhz * 1e6}

    print(f"Flop model: tau={p['tau_ps']} ps, Tw={p['tw_ps']} ps, tcq={p['tcq_ps']} ps, "
          f"tsu={p['tsu_ps']} ps, route={p['troute_ps']} ps")
    print(f"Clocks: clk_a={args.clk_a_mhz:.0f} MHz, clk_b={args.clk_b_mhz:.0f} MHz\n")

    print(f"{'crossing':<38} {'bits':>4}  {'1 stage':>16} {'2 stages':>16} {'3 stages':>16}")
    print("-" * 96)
    total_rate = {1: 0.0, 2: 0.0, 3: 0.0}
    for name, bits, dst, src, activity in CROSSINGS:
        f_data = clk[src] * activity
        row = []
        for n in (1, 2, 3):
            m = mtbf_s(n, clk[dst], f_data, p)
            total_rate[n] += bits / m
            row.append(human(m))
        print(f"{name:<38} {bits:>4}  {row[0]:>16} {row[1]:>16} {row[2]:>16}")
    print("-" * 96)
    sys_m = {n: (1.0 / r if r else float("inf")) for n, r in total_rate.items()}
    print(f"{'whole design (all synchronizer bits)':<38} {'':>4}  "
          f"{human(sys_m[1]):>16} {human(sys_m[2]):>16} {human(sys_m[3]):>16}")

    ok = sys_m[2] / SECONDS_PER_YEAR >= args.target_years
    print(f"\nDesign uses 2-stage synchronizers: system MTBF {human(sys_m[2])} "
          f"({'meets' if ok else 'FAILS'} the {args.target_years:g}-year target)")

    print("\nMaximum destination clock for the target with 2 stages (activity = 1x source clock):")
    for f in (250, 500, 800, 1000, 1500, 2000, 2500, 3000):
        m = mtbf_s(2, f * 1e6, f * 1e6, p)
        flag = "ok" if m / SECONDS_PER_YEAR >= args.target_years else "add a stage"
        print(f"  {f:>5} MHz : {human(m):>18}   {flag}")


if __name__ == "__main__":
    main()

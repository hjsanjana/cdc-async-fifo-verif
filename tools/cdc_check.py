#!/usr/bin/env python3
"""
cdc_check.py - structural clock-domain-crossing analysis on a Yosys netlist.

A small, open-source take on what commercial CDC tools do statically:

  1. Elaborate and flatten the RTL with Yosys, write a JSON netlist.
  2. Assign every flip-flop bit to a clock domain (its CLK net).
  3. For every flop bit, walk its combinational fan-in back to the
     launching flops / primary inputs.
  4. Classify each crossing:
       SYNC       destination is the first stage of an ASYNC_REG chain,
                  fed directly by one source flop, chain depth >= 2
       BUS_SYNC   SYNC, but part of a multi-bit bus -> safe only if the
                  source is Gray coded (proved dynamically by SVA)
       VIOLATION  unsynchronized crossing, logic before a synchronizer,
                  single-stage synchronizer, unsynchronized reset release
  5. Apply waivers (each must carry a written justification) and exit
     non-zero if any violation remains.

Usage:
  cdc_check.py --top cdc_subsystem [--waivers waivers.json] [--json out.json] rtl/*.sv
"""
import argparse
import fnmatch
import json
import subprocess
import sys
import tempfile
from collections import defaultdict
from pathlib import Path

FLOP_TYPES = {"$dff", "$adff", "$dffe", "$adffe", "$sdff", "$sdffe", "$sdffce",
              "$aldff", "$aldffe", "$dffsr", "$dffsre"}
INPUT_PORTS = {"A", "B", "S", "C", "D", "Y_in"}


# ----------------------------------------------------------------------------- netlist
def yosys_json(files, top, defines):
    with tempfile.TemporaryDirectory() as td:
        out = Path(td) / "net.json"
        dflags = " ".join(f"-D{d}" for d in defines)
        script = (f"read_verilog -sv -DSYNTHESIS {dflags} {' '.join(files)}; "
                  f"hierarchy -top {top}; proc; flatten; memory_map; opt_clean; "
                  f"write_json {out}")
        r = subprocess.run(["yosys", "-q", "-p", script], capture_output=True, text=True)
        if r.returncode != 0:
            sys.exit(f"yosys failed:\n{r.stdout}\n{r.stderr}")
        return json.loads(out.read_text())["modules"][top]


class Netlist:
    def __init__(self, mod):
        self.mod = mod
        self.bit_name = {}          # bit id -> readable "net[i]"
        self.async_reg_bits = set()
        for name, nn in sorted(mod["netnames"].items(), key=lambda kv: kv[0].startswith("$")):
            bits = nn["bits"]
            async_reg = str(nn.get("attributes", {}).get("ASYNC_REG", "")).upper() in ("TRUE", "1")
            for i, b in enumerate(bits):
                if isinstance(b, str):
                    continue
                label = name if len(bits) == 1 else f"{name}[{i}]"
                if b not in self.bit_name or self.bit_name[b].startswith("$"):
                    self.bit_name[b] = label
                if async_reg:
                    self.async_reg_bits.add(b)

        self.driver = {}            # bit -> ("flop", cell, idx) | ("comb", cell) | ("input", port)
        self.flops = {}             # cell -> info
        self.comb_inputs = {}       # cell -> list of input bits
        for pname, p in mod["ports"].items():
            if p["direction"] == "input":
                for i, b in enumerate(p["bits"]):
                    if not isinstance(b, str):
                        self.driver[b] = ("input", pname)
        for cname, c in mod["cells"].items():
            conns, dirs = c["connections"], c.get("port_directions", {})
            if c["type"] in FLOP_TYPES:
                self.flops[cname] = {
                    "clk": conns["CLK"][0],
                    "arst": conns.get("ARST", [None])[0],
                    "d": conns["D"],
                    "q": conns["Q"],
                }
                for i, b in enumerate(conns["Q"]):
                    self.driver[b] = ("flop", cname, i)
            else:
                ins = []
                for port, bits in conns.items():
                    if dirs.get(port, "input") == "output":
                        for b in bits:
                            if not isinstance(b, str):
                                self.driver[b] = ("comb", cname)
                    else:
                        ins.extend(b for b in bits if not isinstance(b, str))
                self.comb_inputs[cname] = ins
        self._cone = {}

    def name(self, b):
        return self.bit_name.get(b, f"<bit {b}>")

    def cone(self, bit):
        """Launch points of `bit`: set of ("flop", cell, idx) / ("input", port),
        and whether any combinational cell lies on the path."""
        if bit in self._cone:
            return self._cone[bit]
        sources, through_logic = set(), False
        stack, seen = [bit], set()
        while stack:
            b = stack.pop()
            if b in seen:
                continue
            seen.add(b)
            drv = self.driver.get(b)
            if drv is None:
                continue                         # constant / undriven
            if drv[0] in ("flop", "input"):
                sources.add(drv)
            else:
                through_logic = True
                stack.extend(self.comb_inputs[drv[1]])
        self._cone[bit] = (frozenset(sources), through_logic)
        return self._cone[bit]


# ----------------------------------------------------------------------------- analysis
def analyse(nl, clocks, input_domains, async_resets):
    clk_bit_to_domain = {}
    for pname, p in nl.mod["ports"].items():
        if pname in clocks:
            clk_bit_to_domain[p["bits"][0]] = pname
    port_domain = {}
    for pname in nl.mod["ports"]:
        for pat, dom in input_domains.items():
            if fnmatch.fnmatch(pname, pat):
                port_domain[pname] = dom

    def flop_domain(cell):
        return clk_bit_to_domain.get(nl.flops[cell]["clk"], f"<clk {nl.flops[cell]['clk']}>")

    def src_domain(src):
        if src[0] == "flop":
            return flop_domain(src[1])
        return port_domain.get(src[1], "<async>" if src[1] in async_resets else "<unknown>")

    # Successor map for synchronizer chain-depth measurement
    q_to_flop_d = defaultdict(list)
    for cell, f in nl.flops.items():
        for i, d in enumerate(f["d"]):
            drv = nl.driver.get(d)
            if drv and drv[0] == "flop":
                q_to_flop_d[(drv[1], drv[2])].append((cell, i))

    def chain_depth(cell, idx, dom):
        depth, cur = 1, (cell, idx)
        while True:
            nxt = [n for n in q_to_flop_d[cur]
                   if flop_domain(n[0]) == dom and nl.flops[n[0]]["q"][n[1]] in nl.async_reg_bits]
            if not nxt:
                return depth
            depth, cur = depth + 1, nxt[0]

    findings = []
    for cell, f in nl.flops.items():
        dom = flop_domain(cell)
        for i, d in enumerate(f["d"]):
            if isinstance(d, str):
                continue
            q = f["q"][i]
            sources, logic = nl.cone(d)
            foreign = {s for s in sources if src_domain(s) not in (dom, "<async>")}
            if not foreign:
                continue
            src_names = sorted({nl.name(nl.flops[s[1]]["q"][s[2]]) if s[0] == "flop" else s[1]
                                for s in foreign})
            src_doms = sorted({src_domain(s) for s in foreign})
            item = {"dest": nl.name(q), "dest_domain": dom, "sources": src_names,
                    "source_domains": src_doms}
            if q in nl.async_reg_bits:
                depth = chain_depth(cell, i, dom)
                if logic or len(sources) != 1:
                    item.update(kind="VIOLATION", rule="LOGIC_BEFORE_SYNC",
                                msg="combinational logic / reconvergence in front of a synchronizer (glitches can be captured)")
                elif depth < 2:
                    item.update(kind="VIOLATION", rule="SHORT_SYNC",
                                msg=f"synchronizer chain has {depth} stage(s); at least 2 required")
                else:
                    item.update(kind="SYNC", rule="SYNC", msg=f"{depth}-stage synchronizer", depth=depth)
            else:
                item.update(kind="VIOLATION", rule="UNSYNC",
                            msg="crossing captured by a flop that is not a synchronizer")
            findings.append(item)

    # Group synchronized bits by bus to flag multi-bit synchronization
    bus = defaultdict(list)
    for it in findings:
        if it["kind"] == "SYNC":
            bus[it["dest"].split("[")[0]].append(it)
    for base, items in bus.items():
        if len(items) > 1:
            for it in items:
                it.update(kind="BUS_SYNC", rule="BUS_SYNC",
                          msg=f"{len(items)}-bit bus synchronized bit-wise: source must be Gray coded")

    # Outputs whose combinational cone mixes domains (unregistered crossings)
    for pname, p in nl.mod["ports"].items():
        if p["direction"] != "output" or pname not in port_domain:
            continue
        dom = port_domain[pname]
        for i, b in enumerate(p["bits"]):
            if isinstance(b, str):
                continue
            sources, _ = nl.cone(b)
            foreign = {s for s in sources if src_domain(s) not in (dom, "<async>")}
            if foreign:
                findings.append({
                    "dest": f"{pname}[{i}]", "dest_domain": dom,
                    "sources": sorted({nl.name(nl.flops[s[1]]["q"][s[2]]) for s in foreign if s[0] == "flop"}),
                    "source_domains": sorted({src_domain(s) for s in foreign}),
                    "kind": "VIOLATION", "rule": "UNSYNC_OUTPUT",
                    "msg": "output combinationally depends on another clock domain"})

    # Reset release must be synchronous to the domain it resets
    for cell, f in nl.flops.items():
        arst = f["arst"]
        if arst is None:
            continue
        drv = nl.driver.get(arst)
        if drv and drv[0] == "input" and drv[1] in async_resets:
            if not all(q in nl.async_reg_bits for q in f["q"]):
                findings.append({
                    "dest": nl.name(f["q"][0]), "dest_domain": flop_domain(cell),
                    "sources": [drv[1]], "source_domains": ["<async>"],
                    "kind": "VIOLATION", "rule": "ASYNC_RESET_RELEASE",
                    "msg": "flop reset directly by the raw asynchronous reset (de-assertion not synchronized)"})
    return findings


def apply_waivers(findings, waivers):
    for it in findings:
        if it["kind"] != "VIOLATION":
            continue
        for w in waivers:
            # A waiver names the destination AND the sources it was written
            # for, so a new, different source into the same flop is not
            # silently covered by an old justification.
            src_ok = all(any(fnmatch.fnmatch(s, pat) for pat in w.get("from", ["*"]))
                         for s in it["sources"])
            if fnmatch.fnmatch(it["dest"], w["dest"]) and w.get("rule", it["rule"]) == it["rule"] and src_ok:
                it["kind"] = "WAIVED"
                it["waiver"] = w["reason"]
                break
    return findings


def summarize(findings):
    groups = defaultdict(list)
    for it in findings:
        key = (it["kind"], it["rule"], it["dest"].split("[")[0], tuple(it["source_domains"]), it["dest_domain"])
        groups[key].append(it)
    rows = []
    for (kind, rule, dest, sdoms, ddom), items in sorted(groups.items()):
        rows.append({"kind": kind, "rule": rule, "dest": dest, "bits": len(items),
                     "from": ",".join(sdoms), "to": ddom, "msg": items[0]["msg"],
                     "waiver": items[0].get("waiver", ""),
                     "sources": sorted({s.split("[")[0] for it in items for s in it["sources"]})})
    return rows


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("files", nargs="+")
    ap.add_argument("--top", required=True)
    ap.add_argument("--constraints", default=str(Path(__file__).with_name("cdc_constraints.json")))
    ap.add_argument("--waivers")
    ap.add_argument("--json")
    ap.add_argument("-D", action="append", default=[], dest="defines")
    args = ap.parse_args()

    cons = json.loads(Path(args.constraints).read_text())
    nl = Netlist(yosys_json(args.files, args.top, args.defines))
    findings = analyse(nl, set(cons["clocks"]), cons["port_domains"], set(cons["async_resets"]))
    waivers = json.loads(Path(args.waivers).read_text()) if args.waivers else []
    rows = summarize(apply_waivers(findings, waivers))

    n_flops = sum(len(f["q"]) for f in nl.flops.values())
    print(f"CDC structural analysis of '{args.top}': {n_flops} flop bits, "
          f"clocks {sorted(cons['clocks'])}\n")
    fmt = "{:<10} {:<20} {:<34} {:>4}  {:<7} -> {:<7} {}"
    print(fmt.format("STATUS", "RULE", "DESTINATION", "BITS", "FROM", "TO", "DETAIL"))
    print("-" * 132)
    for r in rows:
        detail = r["msg"] if r["kind"] != "WAIVED" else f"waived: {r['waiver']}"
        print(fmt.format(r["kind"], r["rule"], r["dest"][:34], r["bits"], r["from"], r["to"], detail))
    counts = defaultdict(int)
    for r in rows:
        counts[r["kind"]] += 1
    print("\n" + ", ".join(f"{k}: {v}" for k, v in sorted(counts.items())))
    if args.json:
        Path(args.json).write_text(json.dumps(rows, indent=2))
    sys.exit(1 if counts["VIOLATION"] else 0)


if __name__ == "__main__":
    main()

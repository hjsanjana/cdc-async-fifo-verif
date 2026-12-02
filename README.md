# Multi-clock CDC subsystem: design, verification and analysis

[![ci](https://github.com/hjsanjana/cdc-async-fifo-verif/actions/workflows/ci.yml/badge.svg)](https://github.com/hjsanjana/cdc-async-fifo-verif/actions/workflows/ci.yml)
[![mutation testing](https://github.com/hjsanjana/cdc-async-fifo-verif/actions/workflows/mutation.yml/badge.svg)](https://github.com/hjsanjana/cdc-async-fifo-verif/actions/workflows/mutation.yml)

A two-clock subsystem built from the canonical CDC structures (a Gray-pointer
async FIFO, a 4-phase handshake, a toggle pulse synchronizer and reset
synchronizers), attacked three different ways:

1. **Constrained-random multi-clock UVM simulation** with random clock
   ratios and jitter, plus SVA.
2. **Metastability injection** in simulation, which makes RTL simulation
   expose resolution-time bugs it normally hides.
3. **Structural CDC analysis** of the elaborated netlist: an open-source take
   on what commercial CDC tools do, written in Python on Yosys.

There is also an **MTBF calculator** for the synchronizers.

## Results

| | |
|---|---|
| **Regression** | 6 tests x 3 seeds, each run with clean synchronizers **and** with metastability injection: **36/36 pass**, **77,757 FIFO words** checked in order, plus config words and events |
| **Metastability injection** | **10,757 late resolutions** injected across the 18 injected runs (each synchronizer reports its count, so the result is not vacuous) |
| **Clock ratios** | from about 5:1 (writer faster) to 1:4 (reader faster) in this regression, including near-equal drifting clocks, randomised per seed, with jitter |
| **Functional coverage** | **100% (18/18 bins)** merged with [dvreg](https://github.com/hjsanjana/dv-regression-framework) |
| **Structural CDC check** | 0 unwaived violations: 3 synchronized crossings, 2 Gray-coded buses, 2 source-qualified waivers |
| **Mutation testing** | **10/10 bugs detected**, and the table shows which method catches which class |


## The subsystem

```
          clk_a domain (producer)                         clk_b domain (consumer)
 arst_n ─► reset_sync ── rst_a_n                 rst_b_n ── reset_sync ◄─ arst_n
 stream ─► async_fifo  wptr(Gray) ── 2FF ──────────────────────►  rempty   ─► stream
           16 x 32     ◄──────────────────── 2FF ── rptr(Gray)
 config ─► handshake   hold reg (quasi-static) ── req ─ 2FF ─►    capture  ─► config
                       ◄──────────────────────── 2FF ─ ack
 event  ◄─ pulse_sync  ◄── 2FF ── toggle ◄────────────────────────────────── event
```

| Structure | Why it is safe | Checked by |
|---|---|---|
| Async FIFO | Pointers cross as **Gray code**, so one bit changes per source clock and any capture is the old or the new value. Full/empty use the stale synchronized pointer: pessimistic, never wrong. | SVA `a_wgray_one_bit`, scoreboard, metastability injection |
| Handshake | The data register is held stable while `req` is high; only `req`/`ack` are synchronized. | SVA `a_hold_stable_while_req`, structural waiver |
| Pulse sync | The pulse becomes a level toggle, which survives any clock ratio. | scoreboard event counts, single-cycle SVA |
| Reset sync | Asynchronous assert, synchronous de-assert (no recovery/removal violations). | SVA, structural rule `ASYNC_RESET_RELEASE` |

## 1. Multi-clock UVM environment

* **Clocks:** each test draws periods inside its ratio band (`fast_to_slow` 2.5-6x,
  `slow_to_fast`, `near_equal` 0.97-1.03 so the phases slowly drift through
  every alignment) with per-half-cycle jitter. Every seed is a different phase
  relationship.
* **Per-domain agents:** writer (bursts and idles, optional writes into a
  full FIFO) and reader (throttled, optional reads from an empty FIFO). The
  drivers track acceptance exactly, so the overflow and underflow sticky
  flags must match the attempts the monitors saw.
* **Scoreboard:** in-order, lossless, duplicate-free delivery for FIFO data,
  configuration words and events. Occupancy is checked against the depth,
  and write-to-read latency is measured.
* **Resets mid-traffic:** `cdc_reset_test` asserts the asynchronous reset at
  random times. The model flushes in-flight data, and the FIFO must come back
  empty.
* **SVA:** Gray single-bit change, Gray/binary consistency, no pointer
  movement on full/empty, sticky flags, *one-sided* full/empty correctness
  (flags may lag, never lie), levels bounded, reset values, handshake data
  stability, 4-phase ordering, single-cycle pulses, reset assertion and
  release.

## 2. Metastability injection

An RTL simulator samples a changing input cleanly, so a binary pointer
crossing a clock domain *works* in simulation and fails in silicon.
`cdc_sync` has a simulation-only model (`+cdc_meta=<pct>`): when an input
bit changed within the last 25% of the destination period, that bit
resolves late with the given probability. Each bit decides **independently**,
so a bus where several bits change at once can be captured as a value that
never existed. A Gray bus is immune by construction.

Each synchronizer reports how many late resolutions it injected, so a
"passes with injection" result can be checked to be real:

```
[cdc_meta] tb_top.dut.u_fifo.u_sync_w2r: 212 late resolutions injected
```

## 3. Structural CDC analysis (`tools/cdc_check.py`)

The checker elaborates and flattens the RTL with Yosys, assigns every flop
bit to a clock domain, walks each flop's combinational fan-in back to the
launching flops, and classifies every crossing:

```
$ make cdc-check
STATUS     RULE                 DESTINATION                 BITS  FROM    -> TO      DETAIL
BUS_SYNC   BUS_SYNC             u_fifo.u_sync_r2w.s0           5  clk_b   -> clk_a   5-bit bus synchronized bit-wise: source must be Gray coded
BUS_SYNC   BUS_SYNC             u_fifo.u_sync_w2r.s0           5  clk_a   -> clk_b   5-bit bus synchronized bit-wise: source must be Gray coded
SYNC       SYNC                 u_cfg.u_ack_sync.s0            1  clk_b   -> clk_a   2-stage synchronizer
SYNC       SYNC                 u_cfg.u_req_sync.s0            1  clk_a   -> clk_b   2-stage synchronizer
SYNC       SYNC                 u_evt.u_sync.s0                1  clk_b   -> clk_a   2-stage synchronizer
WAIVED     UNSYNC               b_cfg_data                    16  clk_a   -> clk_b   waived: MCP handshake: hold register is stable ...
WAIVED     UNSYNC_OUTPUT        b_rd_data                     32  clk_a   -> clk_b   waived: FIFO storage read: an entry is written ...
```

Rules: `UNSYNC` (crossing into a non-synchronizer flop), `UNSYNC_OUTPUT`,
`LOGIC_BEFORE_SYNC` (combinational logic or reconvergence in front of a
synchronizer, which can capture glitches), `SHORT_SYNC` (fewer than 2
stages), `BUS_SYNC` (bit-wise bus synchronization, which needs Gray coding)
and `ASYNC_RESET_RELEASE` (raw asynchronous reset used as a flop reset).
Every waiver must carry a written justification (`tools/cdc_waivers.json`).
Synchronizers are recognised by the standard `(* ASYNC_REG *)` attribute.

## MTBF (`tools/mtbf.py`)

```
crossing                               bits           1 stage         2 stages         3 stages
u_fifo.u_sync_w2r (write ptr, Gray)       5        0.00013 ms       1e69 years      1e152 years
...
whole design (all synchronizer bits)               1.2e-05 ms       1e36 years       1e87 years

Maximum destination clock for the target with 2 stages:
   1500 MHz :         1e10 years   ok
   2000 MHz :          689 years   add a stage
```

MTBF = e<sup>t<sub>res</sub>/τ</sup> / (T<sub>w</sub> · f<sub>clk</sub> · f<sub>data</sub>)
with representative flop constants (replace with library data for sign-off).
One extra stage buys tens of orders of magnitude, and the margin collapses as
the clock period approaches the flop's own delays.

## Mutation testing: which method catches which bug?

`make bugs` injects each bug, runs the structural checker, then the random
test list with clean synchronizers, then again with `+cdc_meta=50`.

**Result: 10/10 bugs detected, and no single method finds them all.**

| Injected bug | Structural check | Random sim (clean sync) | Random sim + metastability injection |
|---|:---:|:---:|:---:|
| **`binary_pointer_crossing`**<br><sub>Read pointer crosses to the write domain in binary and is Gray-encoded after the synchronizer</sub> | - | - | **SVA_FIFO**<br><sub>cdc_random_test (seed 1)</sub> |
| **`full_single_msb`**<br><sub>Full detection inverts only the pointer MSB instead of the two MSBs (Gray-code full condition)</sub> | - | **SVA_FIFO**<br><sub>cdc_random_test (seed 1)</sub> | **SVA_FIFO**<br><sub>cdc_random_test (seed 1)</sub> |
| **`empty_from_current_ptr`**<br><sub>Empty computed from the current read pointer instead of the next one (one-cycle-late empty)</sub> | - | **SVA_FIFO**<br><sub>cdc_random_test (seed 1)</sub> | **SVA_FIFO**<br><sub>cdc_random_test (seed 1)</sub> |
| **`single_stage_sync`**<br><sub>Pointer synchronizers instantiated with one flop stage</sub> | **SHORT_SYNC** | - | - |
| **`pulse_sync_level`**<br><sub>Pulse synchronizer passes the raw pulse through the synchronizer (no toggle conversion)</sub> | - | **CDC_SB**<br><sub>cdc_random_test (seed 1)</sub> | **CDC_SB**<br><sub>cdc_random_test (seed 1)</sub> |
| **`handshake_unheld_data`**<br><sub>Handshake destination captures the live source data instead of the held copy</sub> | **UNSYNC** | **CDC_SB**<br><sub>cdc_random_test (seed 1)</sub> | **CDC_SB**<br><sub>cdc_random_test (seed 1)</sub> |
| **`handshake_early_ready`**<br><sub>Handshake source becomes ready before the acknowledge returns low (4-phase protocol broken)</sub> | - | **CDC_SB**<br><sub>cdc_random_test (seed 1)</sub> | **CDC_SB**<br><sub>cdc_random_test (seed 1)</sub> |
| **`reset_sync_bypassed`**<br><sub>Domain A uses the raw asynchronous reset (de-assertion not synchronized)</sub> | **ASYNC_RESET_RELEASE** | - | - |
| **`logic_before_sync`**<br><sub>Event toggle combined with the source pulse before the synchronizer (glitch path)</sub> | **LOGIC_BEFORE_SYNC** | **CDC_SB**<br><sub>cdc_random_test (seed 1)</sub> | **CDC_SB**<br><sub>cdc_random_test (seed 1)</sub> |
| **`overflow_not_sticky`**<br><sub>Overflow flag clears itself instead of staying set</sub> | - | **FLAGS**<br><sub>cdc_overflow_test (seed 1)</sub> | **SVA_FIFO**<br><sub>cdc_fast_to_slow_test (seed 1)</sub> |

* **`binary_pointer_crossing` passes every clean simulation.** With ideal
  synchronizers a binary pointer works. Only metastability injection, which
  captures a multi-bit change as a never-existing value, exposes it.
* **`single_stage_sync` and `reset_sync_bypassed` are invisible to any RTL
  simulation.** They break MTBF and recovery/removal timing, not logic. Only
  structural analysis finds them.
* **Waivers can hide bugs.** In the first run the structural checker missed
  `handshake_unheld_data`, because its waiver matched the destination
  `b_cfg_data` regardless of source. Waivers now also pin the expected
  source (`"from": ["u_cfg.hold*"]`), so a new path into a waived flop is
  reported again.


## Running it

```bash
make sim                                        # Verilator 5.x + UVM (fetched)
make run TEST=cdc_near_equal_test SEED=3 META=50
make regress SEEDS=4                            # each test, clean and with injection
make cdc-check                                  # structural analysis (needs yosys)
make mtbf
make bugs                                       # mutation testing, 3 methods per bug
make lint
```

## License

MIT

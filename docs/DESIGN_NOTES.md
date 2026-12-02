# Design notes and interview walkthrough

## Why Gray code for FIFO pointers?

A pointer crosses domains through a synchronizer bit by bit. If several bits
change at once (binary 0111 -> 1000), the destination can capture any mix of
old and new bits, for example 1111, a pointer that never existed. With Gray
code only one bit changes per increment, so the capture is either the old
value or the new one. Both are safe: they are *stale*, never *wrong*.

## Why are full and empty pessimistic?

Full is computed against a read pointer that is 2-3 write clocks old, so
the FIFO may look full for a few cycles after a read freed space. It can
never look *not full* when it is full. The assertions are deliberately
one-sided: `!wfull |-> wlevel < DEPTH`. The first version checked
`wfull == (wlevel == DEPTH)` and failed. That assertion was wrong, not the
design: the registered flag lags the combinational level by a cycle.

## Full condition in Gray code

The next write pointer equals the synchronized read pointer with its **two**
MSBs inverted. Inverting only the MSB (the binary rule) is one of the
injected bugs, and the scoreboard catches it when the FIFO accepts a 17th
entry.

## Metastability injection: what it is and is not

It is **not** a physical model of metastability. It models the *consequence*
that matters for functional correctness: a bit that changed near the
capturing edge may resolve one cycle later, and every bit decides on its
own. That is enough to expose every bug class where a design relies on bits
of a bus arriving together.

How the model was validated: each synchronizer counts the late resolutions
it injected. The first version reported **zero**, because the per-bit event
control was never triggered in Verilator, so the earlier "passes with
injection" results had been vacuous. A test that can pass without
exercising anything needs a counter that proves it ran.

## Why a structural checker as well?

Some CDC bugs cannot be seen in simulation at all:

* a missing second synchronizer stage (the MTBF drops from 1e36 years to
  milliseconds, while RTL behaves identically)
* a reset whose release is not synchronized (recovery/removal timing)
* combinational logic in front of a synchronizer (glitches)

These need structure, not stimulus. The mutation report shows which method
catches each bug class.

## Waivers must name their source

A CDC waiver is a written argument that one specific path is safe. The
first version matched only the destination flop, so a mutant that fed
*live* source data into the waived handshake register was silently
accepted. Waivers now list the sources they were written for, and any new
path into the same flop is reported again.

## MTBF in one sentence

The probability that a metastable flop is still unresolved after time t
decays as e<sup>-t/τ</sup>. Each extra synchronizer stage adds a full clock
period of resolution time, so MTBF grows exponentially with stages and
shrinks with clock frequency and data toggle rate.

## Questions to expect

* *When would you use a handshake instead of a FIFO?* For low-bandwidth,
  multi-bit values such as configuration. A handshake costs ~4 synchronizer
  delays per transfer but needs no storage.
* *Can a pulse synchronizer lose pulses?* Yes, if source pulses come closer
  together than about two destination periods: two toggles cancel. The TB
  respects a minimum spacing, and the constraint is documented in the RTL.
* *Why synchronize reset de-assertion only?* Assertion must work without a
  clock (power-on). De-assertion near an edge violates recovery/removal and
  can release different flops in different cycles.

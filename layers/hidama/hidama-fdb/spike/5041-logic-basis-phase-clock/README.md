# Spike 5041: how a `logic`-basis guest reads the phase φ

## The question

In GEOMETRY.md the `logic` basis shares the `loop`'s cyclic phase φ, so "what a guest does with φ" is open.
Before that can be answered, PROTOCOL.md forces a prior question: the HLC stamp "is not a step count, so the
difference of two stamps is not a tick count." The formula `phi = frac(tick / period_ticks + p)` is therefore
ill-defined when `tick` is the HLC.

## Resolution: the decision, and what it reuses

The decision is that the phase clock is the monotone tick number, the step count, not the HLC. The step count
increases by one each tick; the HLC is a wall-clock-ordered stamp whose difference is not a tick count. So
`phi = frac(tick / period_ticks + p)`, with `tick` the step count, computed in fixed-point (spike 5040).

For the per-tick entry, the `logic` basis reuses the mechanism the logic language already defines. Its note
`relations/notes/tick-onstart-resume.md` (in `hidama-logic-language`) specifies `on tick:`:

- `on start:` (relation 0) runs once, as init.
- Each tick, the host calls the **tick relation** (header field `W[4]`) with the argument pair `[dt, t]`,
  where `t` is seconds since start and `dt = 1/64` (and `dt = NaN` on the first tick). The note derives both
  from a counter, `t = native_tick / 64`.

So the `logic` guest is that tick relation, and the `[dt, t]` pair is the per-tick clock delivery it reuses.
Because `native_tick / 64` is exact (64 is a power of two), the guest recovers the integer step count as
`t · 64` and computes φ in fixed-point, rather than dividing floats; `t` and `dt` being floats is the hazard
spike 5040 measures, and the first-tick `dt = NaN` means φ must come from `t`, never from accumulating `dt`.

## What the runtime does and does not give (two open reconciliations)

Reading `vkr_runtime.cpp` (`resident`, `tick_call`) and `fdbserver/netphys/FlowRV.h` shows two gaps between
the note's standalone resident model and the V-Sekai Commons model, and both are open items, not settled here:

- **The clock source.** In the note, `native_tick` is a process-local driver counter that starts at 0 each
  run (`--ticks N`), and the custom-variable state persists only in VM-heap keep-areas, reset each tick. That
  is resident temporal verification, not migration. CORE.md's model is the opposite: state lives in FDB, each
  tick reads it and commits it (op 32), and the VM between ticks is disposable. For φ to be resume-stable, the
  host must hand the guest the **committed** tick number, not the process-local `native_tick`, and the state
  must round-trip through FDB. Reconciling the two resident models is open.
- **The ABI op.** The resident tick is delivered by a tick hypercall (`NETPHYS_TICK = 1000` on FlowRV), which
  is not in PROTOCOL.md's op table (30, 31, 32, 1, 93). Reusing `on tick:` therefore means either adding that
  op to the table or recording the resident coupling as a separate hypercall. "No new ABI op" is not correct.

## The determinism requirement and the planted control

The determinism target is that φ is a function of committed data alone, so a fresh interpreter that re-steps
the committed state computes the same φ. Given the committed tick number, spike 5040 shows the φ formula and
the decode over it are bit-identical across builds. Resume-stability itself depends on the first open item
above and is not shown here. The control follows the migration gate's `NO_RESUME` shape: a guest that seeds φ
from VM-local state, which a fresh interpreter does not inherit, computes a different φ and must fail; a guest
that derives φ from the committed tick number passes.

## Proven and assumed

Proven here, by spike 5040: in-build determinism — the φ formula and the decode over it are bit-identical
across compilers and optimization levels, given the integer tick number.

Not proven here: resume-stability across a fresh interpreter, which needs the committed-tick clock source and
FDB-backed state of the first open reconciliation. The follow-up proof reuses the note's own harness,
`vkr_flowrv <guest.elf> --ticks N`, which drives the resident protocol through the `NETPHYS_TICK` hypercall; a
`logic` guest runs that way, computes φ from the committed tick, and commits `f(φ)`; a fresh interpreter then
re-steps and must commit the same value, with the VM-local-seed guest as the `NO_RESUME` control. That
exercises the real resident path of spikes 5010 (`flowrv`) and 5011 (`flowrv-storage`), with resume from 5008
(`zone-failover`) or 5025 (`island-lease`).

## Implied doc edit (applied)

PROTOCOL.md and GEOMETRY.md state that the phase clock is the step-count tick number, not the HLC, and that
the `logic` basis reuses the `on tick:` tick relation and its `[dt, t]` pair for per-tick execution, computing
`phi = frac(tick / period_ticks + p)` in fixed-point. They record as open the committed-tick clock source
(against CORE's FDB re-step) and the tick hypercall's place in the op table.

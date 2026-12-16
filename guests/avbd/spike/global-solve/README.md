# Spike: one global solve instead of Gauss-Seidel sweeps, and Turbo on an integer codec (fails as a tick solver)

Owner 2026-12-07: "never inside the tick. rescind. please test it" and "just spike it. I wanna see how it fails".

## A. Global Newton step in the AVBD loop (`AVBD_GLOBAL`, `guest/avbd_host.cpp`, native bench, seed 1)
The per-body primal sweep is replaced by one 6n system over every body (all contact Jacobians coupled, dense Cholesky,
double). Mode 1: every row stiff as the kernel stamps it. Mode 2: rows stiff only while the normal force pushes. Mode 3:
the active set iterated to a fixpoint (Turbo's propagate-until-no-change strategy, at most 8 global solves per step).

| | 8-tower | chair (55) | 64 block | 125 block |
|---|---|---|---|---|
| mode 1, 1 iteration | falls 1.4 m | drift 0.046, fails | 0.021, fails | 0.028, fails, 47 ms |
| mode 2, 1 iteration | falls | falls | fails | collapses 0.80 m |
| mode 3, 1 iteration | falls | fails | fails; 145 of 300 steps never settle (13,460 flips) | |
| mode 3, 3 iterations | passes | passes, 17.8 ms | passes, 65.6 ms; 301 of 900 steps unsettled | |

How it fails: order was not the problem. AVBD's penalty stiffness and force estimates ramp through the dual updates; one
exact global step gets one ramp, so stacks sag or fall exactly as with one sweep. At 3 iterations it holds, at 20-100x the
cost (dense; a sparse factorization would cut that but not below the 3 sweeps' 0.6 ms).

## B. Turbo itself, integer codec (`tower.py`, `pyramid.py` -> `.cp` dump -> `tools/turbo_solve.exs` of interactor-persona-frontier, Lean-emitted search, one CPU thread)
One tick of a resting vertical stack as integer constraints: positions and gaps in um, impulses as um of position change
(equal masses), complementarity by a boolean per contact (lambda <= M b, gap <= M (1 - b)).

| scene | variables / bytecodes | nodes | result | solve time |
|---|---|---|---|---|
| tower 124 | 1,244 / 1,116 | 1 (propagation alone) | exact (lambda_1 = N g dt^2) | ~10 ms incl. process |
| pyramid 136 bricks (each on two) | 2,708 / 2,688 | 137, 0 fails | positions exact; force split arbitrary (min-value: whole load on one support) | 173 ms |

How it fails:
- int32 overflow: unbounded positions (+-2^31) wrap in the interval adds and the root is bot. Positions must be bounded
  well inside int32, which breaks the absolute Int64 um coordinate rule unless the tick works in island-relative offsets.
- Cost: every search node runs a full propagation fixpoint; 136 bricks take 173 ms, ~90x the 2 ms tick.
- Indeterminate stacks need search per brick, and the chosen force split is the value order's, not physical.
- Not encodable linearly: rotation (products of unknowns) and the friction cone. Turbo's `*` of two interval variables
  propagates but loosely, so a 3-D cube step would be a nonlinear CP with search, far past these numbers.

## C. int64 Turbo (owner: "int64 turbo?" "yes")
`turbo_int64.py` rewrites the emitted search and its driver to int64 (`int` -> `int64_t`, sentinels +-(2^63-1)); built
with the frontier checkout's Slang 2026.20 and g++ -O2. Gate: on the int32 inputs (tower 124, pyramids 36 and 136) the
int64 build gives the same nodes, fails and store; only the printed infinity sentinel differs.
Absolute coordinates (`tower64.py`, `pyramid64.py`, `OFF` = 1.5e17 um, 1 AU from the origin):

| scene | position bound | result | time |
|---|---|---|---|
| tower 124 | +-(2^63 - 2) | bot at the root (the adds still wrap next to the sentinel) | 6 ms |
| tower 124 | +-1e18 | exact, 1 node, positions 1.5e17 + i S | 11.6 ms |
| pyramid 136 | +-1e18 | exact, 137 nodes | 191 ms (int32: 173 ms) |

int64 fixes the coordinate range (absolute um at solar-system scale, if variables stay a few bits inside the
sentinel), and only that: the pyramid is 10% slower and still ~95x the 2 ms tick; rotation and friction stay nonlinear.

## D. Warm start, native (owner: "what happens if we run turbo inside jit" / "natively")
The 173 ms above is already native (Slang -> C++, g++ -O2). Warm start: the pyramid with last tick's contact flags and
impulses given as root bounds, so Turbo only propagates to the positions. Timed inside the process around `solve`:

| pyramid 136, int32, native, one core | nodes | solve |
|---|---|---|
| cold (search from nothing) | 137 | 175 ms |
| warm (flags + impulses from the last tick) | 1 | 0.24 ms |

So one propagation fixpoint over 2,688 bytecodes costs ~0.24 ms native; the cold cost is the search (137 nodes, each a
fixpoint from wide intervals). Estimates, not measured: under the FlowRV interpreter (~80x native) ~20 ms; under a JIT
at 2-3x native ~0.5-0.7 ms. Caveats: vertical-only model; a tick where contacts open or close falls back to search.

## E. The ladder (stopped by the owner 2026-12-07: "I give up. let's hard code the avbd solver")
- Rung 2 (`rung2.py`, 37-brick pyramid + dropped brick): normal ticks warm, 1 node, ~60 us; the 3 impact ticks fall back to
  a cold search, 38 nodes, 6.7 ms.
- Rung 3, angle form (`rung3.py`, one tilting 2-D box): 0.46 s at tick 0, no solution at tick 3 (40,000 nodes).
- Rung 3, points without rigidity (`rung3star.py`, 3 points — not the rotation star): 1-2 ms per tick, the box sinks
  (each corner ~13x too soft), no solution at tick 4. With 3 linearised rigidity rows: no solution in 50,000 nodes even
  at tick 0, at any tolerance (mixed-sign coupling: intervals stall, bisection wanders).
- `rung3star5.py` (the 2-D rotation star, 5 points, 7 rigidity rows) was written and not run.

# Spike: fewer solver iterations for the 124-cube target (all rejected)

Goal: cut the guest's instructions per tick (the solve kernel is 54% of them, the contact kernel 31%, the C
broadphase 12%; Lean is under 1%) so the interpreted tick reaches 124 cubes in 2 ms. Each knob is an environment
variable of the native bench (`guest/avbd_host.cpp`), scored on the frontier harness (`frontier9.sh`: the 7
levels plus the 125 block and the 124 floor, 8 seeds, planted defects 1–3).

Note: `AVBD_ITERATIONS` also overrides planted defect 1 (no iterations), so that defect reads as passing in
these runs; defects 2 and 3 are caught everywhere.

| Knob | Result |
|---|---|
| 3 iterations (today) | every level 8/8 but the 125 block 7/8 (it sits at the drift limit) |
| `AVBD_ITERATIONS=2` | 8-tower 7/8, 125 block 4/8 |
| Chebyshev acceleration `AVBD_RHO` 0.3–0.7 (Wang 2015, as VBD) | no help at 2 iterations; at 3 the 125 block drops to 3/8 |
| Shock propagation (sweep by height) | rejected by the owner before scoring: it assumes up = +Y and gravity down |
| Substeps `AVBD_SUBSTEPS` 2–3 × 1 iteration (Macklin 2019), contacts once per tick, C0 refreshed from the last dual | fails the 8-tower, 64 and 125 blocks; 2 × 2 holds the small levels but fails the 125 block at 1.25× the cost |

AVBD's warm start and penalty ramp are per tick, so the order-free accelerators that help VBD and XPBD do not
buy back an iteration here. The interpreted target needs instruction-to-native translation (the JIT over the
rules), not fewer iterations.

## Later candidates (one seed each, native)
| Knob | 8-tower | chair (55) | 125 block |
|---|---|---|---|
| 1 iteration, plain | 0/8 (falls 1.4 m) | 0/8 | 0/8 |
| `AVBD_SYMMETRIC=1` (forward then backward sweep) × 1 | fails | fails | fails |
| symmetric × 2 | passes | passes | fails, 0.68 ms (today 0.60) |

Searched and not tried, because they order or weight bodies by height (they assume gravity, which the owner
rejected): shock propagation, two-pass shock propagation (SCA 2025), Tsuda mass scaling, long-range constraints
along support chains. A global Newton step with a sparse direct factorization is order-free but a larger build.
`AVBD_ITERATIONS` no longer overrides planted defect 1 (iterations 0).

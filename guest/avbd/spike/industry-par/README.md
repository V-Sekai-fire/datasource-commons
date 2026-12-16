# AVBD against Jolt, native, one core (2026-12-07)

Same layouts on both (interactor-jolt-guest c1aeb5e `jolt_bench`, Jolt's default solver settings; AVBD `bench` from
spike/coloured-cores, 3 iterations, K=1 T=1), 300 ticks at 60 Hz, `taskset -c 6` under the desk lock. AVBD has no
sleeping, so its numbers are the same with sleeping on or off.

| scene | Jolt awake (ms) | Jolt sleeping on (mean / p99 ms) | AVBD (ms) | AVBD / Jolt awake |
|---|---|---|---|---|
| 124 floor | 0.101 | 0.049 / 0.30 | 0.100 | 0.99 |
| 27 block | 0.133 | 0.047 / 0.22 | 0.136 | 1.02 |
| 64 block | 0.409 | 0.130 / 4.60 | 0.277 | 0.68 |
| 125 block | 1.012 | 0.332 / 5.43 | 0.592 | 0.59 |
| 216 block | 2.004 | 1.143 / 6.79 | 1.076 (fails the frontier) | 0.54 |
| 55 chair | 0.043 | 0.023 / 0.12 | 0.130 | 3.0 |

With sleeping on every Jolt scene ends asleep (`awake_end` 0); its mean falls 2-3x, but its p99 is 4-7 ms (the ticks
that wake or settle islands) and its max 4-9 ms.

bpftrace (`profile:hz:999`, 8 s, 125 block awake, PIE addresses resolved from /proc/PID/maps with addr2line):

| Jolt | % | AVBD | % |
|---|---|---|---|
| sSolveVelocityConstraint | 32.7 | solve kernel `_main_0` (primal + dual) | 54.5 |
| GetContactsFromCache (templated + plain) | 21.1 | contact kernel `contacts__main_0` (narrowphase) | 30.4 |
| ProcessBodyPair (narrowphase) | 11.2 | `cube_broadphase` | 12.9 |
| sSolvePositionConstraint | 4.9 | `cube_build_contacts` | 1.1 |
| QuadTree::FindCollidingPairs (broadphase) | 4.5 | Lean runtime and allocator | <1 |
| contact sort | 4.0 | | |

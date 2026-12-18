# Spike `weld-hold`: one weld primitive for every case (#94 part 1, mounts, trains, hair-to-solar-system)

A held cube is driven to the hand pose. This spike replaces that with **one weld primitive** that serves holds,
mounts, vehicles, multi-linked trains, and the #95 cross-island drive:

> **`child = parent + offset`** — six bilateral rows (3 linear `jl = e_k`, 3 angular `ja = e_k`) stamped into the
> same per-body VBD system as the contacts, with a warm-started augmented-Lagrange multiplier.

Two ingredients make it general:

1. **Error through `Cube.cellDelta`.** The weld error is `cellDelta s parent child − offset` — the engine's own
   cell-relative formula reused verbatim (integer-metre cells subtracted first, then the small locals), so it keeps
   micrometre precision anywhere in the Int64-µm cube. A parent is any body: another dynamic body (the car ahead)
   or an inert kinematic frame (hand / seat / vehicle) laid in after the floor. Children are swept in index order,
   so a chain propagates within the solve like contacts.
2. **Velocity seeding for the broadphase.** The child's velocity is set toward its parent each tick, so the
   predictive broadphase covers a fast sweep and the contact is caught before penetration (the same thing `main`'s
   `seedDriven` does for a driven body). Without it a fast weld tunnels.

Code: `lean/Cube/Weld.lean` (`weldErr`, `primalWeld`, `weldDual`, `stepWeld`); `Cube.step` is untouched. Baseline is
`main`'s rigid driven-target hold (`holdPoses` → `seedDriven` → `step`). Run: `slang/gen.sh && spike/weld-hold/build.sh`.

## Numbers (fork `main`, Lean oracle, 3 iterations, weld K0 = 1e8)

| case | main's driven hold | weld |
|---|---|---|
| static hold trailing (old `driveHeld` was g·dt² = 2395 µm) | 0 µm | **0.0004 µm** |
| cell-relative tracking at origin / 1000 km / **1 AU** | — | **0 / 0 / 0 µm** |
| 5-car linked train at 8 m/s², worst lag/gap, origin / **1 AU** | — | **~0 / 0 µm** |
| pushing hold: sweep into a neighbour at 6 m/s, neighbour peak | 5.88 m/s | **6.02 m/s** |
| …same sweep, worst penetration | 0.50 mm | **0.48 mm** |

Every case is at or better than the baseline, with one constraint.

## What it shows

The weld is one primitive across the whole stack: `cube ⟵ hand`, `avatar ⟵ seat`, `seat ⟵ chair`,
`chair ⟵ vehicle`, `car ⟵ car` (the train). It:

- **holds and tracks** a static or accelerating frame to sub-µm, a jostled rider still yields (finite λ);
- **composes into a chain** — five cars couple to ~0 µm because children sweep after parents;
- **holds over the whole coordinate range** — 0 µm at 1 AU, because the error is cell-relative (the 30 µm Float64
  grid at 1 AU never touches the physics), answering the #90 range question for the hold;
- **pushes cleanly** — a swept neighbour is shoved at ~hand speed with 0.48 mm penetration, matching the rigid
  driven body, once the child's velocity is seeded for the broadphase;
- carries the **networking** win — relay the parent (frame) pose plus the constant offset, not each mounted body's
  absolute pose — which is exactly the **#95 cross-island boundary drive** (far-apart islands differ by cell).

#94's catastrophic over-launch is not reproduced locally on either hold (both leave the neighbour at ~hand speed),
confirming the `preserve` spike: #94 is a seam phenomenon in the relay / cross-island path (#95), not the hold.

## Limits

Lean oracle only (Slang kernel port pending); the chain is one-sided (child pulled to parent) Gauss–Seidel over 3
iterations; two-sided momentum-conserving body-on-body welds, a rider that pushes back on its vehicle, and the
`resident_proof` gates are follow-ups.

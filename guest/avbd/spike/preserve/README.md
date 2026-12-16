# Spike `preserve`: does the resident sim launch a held cube's neighbours? (#94)

Issue #94 reports a held cube dragged on the live 256-cube ground launching its nearest neighbours tens of metres
(cube 7777:53 at 0.53 m moved 31.7 m during a drag). The proposed cause was first-contact penalty compliance: a new
contact starts at `PENALTY_MIN` and ramps, so the first hit sinks before it stiffens, then ejects.

This spike drives a held cube with the **real engine** as `Cube.tick` does (`Cube.holdPoses` as the solve's driven
targets, then `Cube.seedDriven` and `Cube.step`; oracle path `kernel := false`) and tables the neighbour's response against the hand speed. Build and run:

```
slang/gen.sh            # emit the kernels the host files #include
spike/preserve/build.sh # native build + run, prints the JSON below
```

Harness: `lean/Cube/Spike.lean`. `LIGHT_SPEED = 100`, `DT = 1/64`, cubes 0.2 m, `MASS = 4`.

## Numbers (main 7a8dc0d, Lean oracle, held cube driven by `holdPoses`)

One touching neighbour swept horizontally at the hand speed:

| hand m/s | neighbour peak m/s | ratio | neighbour final x m | max overlap m |
|---|---|---|---|---|
| 1 | 0.849 | 0.85 | 1.57 | 0.000 |
| 3 | 2.856 | 0.95 | 5.22 | 0.000 |
| 6 | 5.884 | 0.98 | 10.53 | 0.001 |

The #94 ground geometry — a 3×3 grid on the floor, centre dragged straight **up** at 6 m/s (the held cube ends at
11.35 m, 0.1 + 6 × 120 / 64, so the hand did lift it):

| pitch m | gap m | max neighbour peak m/s | max neighbour disp m |
|---|---|---|---|
| 0.525 | 0.325 | 0.003 | 0.000 |
| 0.300 | 0.100 | 0.003 | 0.000 |
| 0.210 | 0.010 | 0.003 | 0.000 |

Earlier numbers (fork `netphys/hand-track` 8418597, velocity-limited `driveHeld`, removed in 15689ef): the sweep gave
ratios 0.83 / 0.93 / 0.96 with zero overlap. The grid rows then were not a drag up: the grid's hand array held one
cube's hand for a 9-cube world, so the held centre (cube 4) read past its end.

## Finding

The resident single-island AVBD sim **does not over-launch**. A swept neighbour always leaves **slower than the
hand** (ratio < 1); a dragged-up grid barely stirs its neighbours (0.003 m/s, 0 m). The
penalty-floor-ejection story is **not** reproduced in the server solver.

A run without `Cube.seedDriven` (#14's port) let the held cube sink 1-9 cm into the neighbour and tunnel through it at
20 m/s and up: the broadphase did not see the sweep. With it, as `tick` runs, the overlap is 1 mm at most.

What this spike did not test is a hand faster than 6 m/s or a hand that jumps. `spike/drag-launch` replays a recorded
live drag: the page's grab puts the hand 2.6 m from the cube, the cube was driven there at light speed, and that
launch, inside one island, is #94.

So #94's "tens of metres" is not a penalty bug at hand speeds up to 6 m/s. **Superseded (2026-12-08):** this spike
placed #94 at a cross-island seam, but `spike/drag-launch` reproduces it inside one island. The cause is the hold:
the page's grab puts the hand 2.6 m from the cube, and the cube was driven there at light speed (1.56 m a tick)
through its neighbours. Whether a seam launches as well (#95) is not tested here.

## Realistic fix (design, for the follow-up PRs)

Every seam is a **bilateral constraint solved through λ**, never a position overwrite. AVBD's augmented-Lagrangian λ
converges to the exact non-elastic constraint force: it conserves momentum and injects no energy, where a stiffer
penalty spring would store then release it (bounce from nowhere).

- **Already penetrating (#94 part 1).** Weld the overlapping pair into a momentary rigid cluster and separate it
  zero-restitution via the λ path (MTD split by inverse mass, no velocity added). A jammed pile then behaves as one
  shoved body, not independent exploding contacts.
- **Sub-island co-sim (#95 part 2).** The boundary body lives in both solvers; the owner integrates it, the
  neighbour ingests its relayed pose as that **same weld constraint** (not a teleport), so the cross-cut force is
  equal-and-opposite and the cut world matches the uncut world within 5 mm (#87 gate).

Holds, welds and cross-island drives are one bilateral constraint (position + angle rows, each with its own λ and
ramp, in the same per-body sweep as contacts). The current `driveHeld` velocity hack and the relay pose-overwrite
are the two places that are not constraints yet.

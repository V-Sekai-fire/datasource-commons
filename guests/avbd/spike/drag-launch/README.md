# Spike `drag-launch`: a held cube launches its neighbours (hidama-netphysd#94)

**Finding.** #94 happens inside one island, at the grab. The page puts its hand where the pointer ray meets its drag
plane (y = 1.2 m), 2.6 m from the grabbed cube, and the hold drove the cube there at light speed (100 m/s, 1.56 m a
tick). `seedDriven` makes that sweep collide, so the neighbours left at about 44 m/s and flew 57 m. Neither the
Slang kernel nor island sleep is a factor. The fix drives a held cube no faster than 1.25 times its hand's speed,
and at least 3 m/s (`Cube.holdPoses`, `HOLD_LEAD`, `HOLD_MIN_SPEED`); the hand's speed comes from its pushed
velocity (`cube_hold_targets`).

## Record and replay
- `live-drag-2026-12-08.json`: a headed Playwright drag on the published itch.io build (cube-sandbox live image
  `one-node-495b42938ae4-g86425f71-s5fef354c`): the island's 64 cubes, the page's hand (its drag-plane point at each
  mouse step) and a second page's feed. On live, three neighbours of cube 7779:5 flew 580 m, 274 m and 140 m.
- `to_replay.py` turns it into `live-drag.replay` (integers; the wire frame is Babylon's with z negated).
- `build.sh [replay] [frontier]` builds `lean/Cube/DragLaunch.lean` natively (oracle and Slang kernel, after
  `slang/gen.sh`) and replays it the way `Cube.tick` holds a cube: `holdPoses`, `seedDriven`, `step`.

## Isolation (the recorded drag, one factor switched at a time)
| variant | neighbours moved > 1 m | worst neighbour m | its peak m/s |
|---|---|---|---|
| live: kernel, sleep, grab jump, seedDriven, drive 100 m/s | 8 | 56.69 | 44.02 |
| Lean oracle in place of the kernel | 8 | 57.74 | 44.02 |
| island sleep off | 8 | 56.69 | 44.02 |
| no grab jump (hand starts at the cube) | 3 | 1.63 | 11.28 |
| no seedDriven | 0 | 0.00 | 0.00 (the cube passes unseen) |
| drive capped at 6 / 10 / 20 / 40 m/s | 0 / 0 / 3 / 4 | 0.51 / 0.71 / 1.92 / 23.18 | 2.21 / 3.12 / 7.45 / 15.13 |
| **fixed engine** (kernel; oracle the same) | **0** | **0.34** | **1.53** |

## Frontier (`build.sh live-drag.replay frontier`)
Written before the run. Level = (grab jump 0 or 2.6 m along the recorded jump, hand drag speed 1, 6 or 20 m/s);
problem = seed → grabbed cube (one with 2 or more neighbours within 0.6 m) and drag azimuth; 8 seeds a level, Slang
kernel, sleep on. The hand jumps, is still 0.25 s, drags 0.5 s, is still 0.5 s, and lets go. Success is all of:
S1 no other cube faster than the hand + 1 m/s; S2 no other cube's centre within 0.15 m of the held cube's path over a
tick; S3 the held cube within 5 cm of the hand at the release; S4 (jump 0) within 0.25 m of the moving hand.
Winner rule: most successes; a tie goes to the simpler player. Cells are [successes, S1, S2, S3, S4 failures].

| player | of 48 | j0 v1 | j0 v6 | j0 v20 | j2.6 v1 | j2.6 v6 | j2.6 v20 |
|---|---|---|---|---|---|---|---|
| live, drive 100 m/s | 28 | 8 | 6 [S1 2] | 5 [S4 3] | 2 [S1 6] | 2 [S1 6] | 5 [S1 3] |
| cap 6 m/s | 21 | 8 | 5 | 0 | 0 | 8 | 0 |
| cap 10 m/s | 21 | 8 | 5 | 0 | 0 | 8 | 0 |
| 1.25 × hand, min 2 m/s | 28 | 8 | 6 | 5 | 0 [S3 8] | 1 [S3 7] | 8 |
| **1.25 × hand, min 3 m/s** | **38** | 8 | 6 | 5 | 3 [S1 5] | 8 | 8 |
| 1.25 × hand, min 4 m/s | 37 | 8 | 6 | 5 | 2 | 8 | 8 |
| **ENGINE `holdPoses` (the fix)** | **38** | identical to min 3, cell for cell | | | | | |
| planted: frozen hold | 0 | S3/S4 catch 8/8 at every level | | | | | |
| planted: drive 1 m/s | 8 | S3/S4 catch 8/8 where the hand is faster | | | | | |
| planted: no seedDriven | 43 | S2 catches 2/8, only at j0 v20 | | | | | |

## Not settled
- **S2 is not calibrated.** No seedDriven only tunnels where the drag crosses a neighbour, so its lane finds it 2/8
  (it was 1/8 before S2 became a swept test). S2 results count for nothing yet.
- **j2.6 v1 is infeasible on the server alone:** S3 needs the cube 2.6 m away within 1.25 s (> 2 m/s) while S1 lets a
  1 m/s hand push neighbours at 2 m/s at most. The remaining 5/8 there need the page to stop jumping its hand.
- **Shared by every player, the next frontier:** at j0 v6 a neighbour leaves faster than hand + 1 m/s in 2/8, and at
  j0 v20 the held cube trails the hand by more than 0.25 m in 3/8.
- One recorded drag; the island is the live one at that moment. Rotation drive uses the same capped reach.

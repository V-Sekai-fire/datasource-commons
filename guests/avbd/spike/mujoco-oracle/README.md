# MuJoCo as the oracle (2026-12-07)

`mjc_oracle.c` (MuJoCo 4.0.1, Apache-2.0, nixpkgs) steps a dumped start state (`AVBD_DUMP=<file>` on the bench,
`JOLT_DUMP` on interactor-jolt-guest's bench) of the same 0.2 m cubes (Y-up, mass 4, friction 1) at 16 substeps per
1/64 s tick, solref 5 ms; `compare.py <layout> <dump> <oracle end>` gives the per-cube distance from the oracle and the
frontier pass rule on both.

**Oracle validity.** On seed 0 (no jitter) MuJoCo holds every stack within 0.4 mm of the analytic rest height and 0 mm
sideways, so it agrees with the exact answer. On the jittered seeds it does not: the harness's yaw jitter turns
cubes that sit 1 mm apart, and the 64 block starts with 162 overlapping pairs; MuJoCo pushes them apart (69 mm spread,
any friction setting), AVBD resolves them softly. Compare engines on seed 0 until the harness jitter clears its
neighbours.

**What it found.** AVBD sank 2.2 mm with one cube and 22.5 mm at the top of an 8-tower (MuJoCo 0.4): the contact
kernel's C0 carried the 2 mm detection margin as a rest depth (avbd-demo3d's COLLISION_MARGIN), plus about 1 mm per
layer from ALPHA 0.99. Split into REST_DEPTH (0.5 mm) and ALPHA 0.9 (`restgrid.sh`, `rg_*.txt`):

| seed 0, max distance from oracle | before | after |
|---|---|---|
| 8 tower | 22.0 mm | 7.3 mm |
| 55 chair | 22.4 mm | 7.4 mm |
| 64 block | 12.6 mm | 8.9 mm |
| 125 block | 17.1 mm | 14.1 mm |

Frontier with the new defaults (`rg_newdefault.txt`): every level 8/8 (the 125 block was 7/8), defects 1-3 caught
72/72 each (defect 2's wide margin is also its rest depth). Same 3 iterations, same cost.
Left: about 0.9 mm sag per layer and 8-13 mm sideways drift in the blocks, where MuJoCo has 0.

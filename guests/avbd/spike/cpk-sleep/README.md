# Scaled-down CPK with island sleep (2026-12-07)

CPK target: 156,716 players x 20 entities, about 3.1 M entities, 2 ms tick. Scaled model: layout 8, players of 20
cubes (2 x 2 x 5 stack) on a 2 m grid. Score: cores for the full CPK at 2 ms = 3.1 M x (ms per tick / cubes) / 2 ms,
one core, steady state (second half of 1200 ticks). `AVBD_SLEEP=1` turns on island sleep: a cube is quiet while
every point moves under 0.03 m/s, an island sleeps once all its cubes have been quiet 32 ticks (0.5 s), and wakes
on an op or when a broadphase pair joins it to an awake island. Only naturally stationary islands sleep.
`AVBD_POKE_SECONDS=R`: each player shoves one of its cubes at 1.5 m/s about once every R seconds.

256 players (5120 cubes), seed 1:

| run | ms/tick | worst ms | awake at end | ns/entity | cores for CPK |
|---|---|---|---|---|---|
| all awake | 10.25 | 20.1 | 5120 | 2001 | 3137 |
| sleep, no pokes | 2.32 | 3.8 | 0 | 453 | 710 |
| sleep, poke every 60 s | 2.71 | 5.2 | 81 | 530 | 831 |
| sleep, poke every 10 s | 4.29 | 128.0 | 437 | 837 | 1312 |

Resting cubes still cost about 450 ns each (broadphase, island mask, gather and scatter over every body). Owner
2026-12-07: rest cost stays like the incumbent's (resting objects keep costing and keep being sent); effort goes to
awake cost and the worst tick (wake storms).

Gates (`rg_pitch_awake.txt`, `rg_pitch_sleep.txt`): every frontier level 8/8 awake and asleep, defects 1-3 caught
72/72 each. MuJoCo oracle (seed 1, now that starts never overlap): blocks 3.3-4.3 mm awake, 3.9-5.0 mm asleep;
chair 7.6 / 9.0 mm; sleep freezes the last fraction of a millimetre of settling.

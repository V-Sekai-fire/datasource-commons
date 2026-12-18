# Differential suite: AVBD against Jolt and MuJoCo (2026-12-07)

Same start state (`scenes.py` writes `<scene>.start`: px py pz qw qx qy qz vx vy vz wx wy wz per cube, x 1e9) into
all three engines: the AVBD bench (`AVBD_START`, `AVBD_TRACE`), interactor-jolt-guest's bench (`JOLT_START`,
`JOLT_TRACE`) and `mjc_trace.c` (MuJoCo 4.0.1, 16 substeps, the reference). `run.sh` runs them, `diff.py` prints the
end and worst error against MuJoCo and the first tick AVBD strays (over 5 mm and over twice Jolt's error).

First run (ALPHA 0.9, rest depth 0.5 mm):

| scene | AVBD end | Jolt end | |
|---|---|---|---|
| fall | 0.5 mm | 20 mm | |
| spin | 34 mm | 34 mm | both against MuJoCo's first tick |
| rest | 0.6 mm | 0.0 mm | |
| slide mu 1, 2 m/s | 51 mm | 7 mm | AVBD friction |
| corner drop | 2.5 mm | 0.2 mm | |
| tower of 8 | 7.7 mm | 47 mm | |
| throw 7 m/s into 5-tower | 891 mm, 180 deg | 50 mm | squeeze-out: breaks no-interpenetration |

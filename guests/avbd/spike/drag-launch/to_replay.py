#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee
# SPDX-License-Identifier: MIT
"""Turn a recorded live drag (record94.mjs JSON) into the replay the Lean harness reads, all integers:
line 1: n held   (cubes on the held cube's island, the held cube's index among them)
n lines: x y z   (each cube's wire position, micrometres)
then lines: t x y z  (the hand: microseconds after the grab, wire micrometres; Babylon z is the wire's -z)
The last two hand samples are the hold before the release and the release itself."""
import json, sys
r = json.load(open(sys.argv[1]))
isl = r["island"]
held = next(i for i, c in enumerate(isl) if c["gid"] == r["held"]["gid"])
um = lambda v: int(round(v * 1e6))
out = [f"{len(isl)} {held}"] + [" ".join(str(um(v)) for v in c["p"]) for c in isl]
t0 = r["hand"][0][0]
for t, p in r["hand"]:
    if p is None: continue
    out.append(f"{int(round((t - t0) * 1000))} {um(p[0])} {um(p[1])} {um(-p[2])}")
open(sys.argv[2], "w").write("\n".join(out) + "\n")

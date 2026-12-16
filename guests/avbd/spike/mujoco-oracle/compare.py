# compare.py <layout> <engine dump> <mujoco end> : per-cube distance from the oracle, and the frontier pass rule on both.
import math, sys
layout, dump, oracle = int(sys.argv[1]), sys.argv[2], sys.argv[3]

def chair_levels():
    out = []
    for level in range(3): out += [level] * 4
    for level in range(6): out += [level] * 2
    for level in range(4): out += [level] * 2
    out += [3] * 4
    for level in range(4): out += [level] * 2
    for level in range(4, 7): out += [level] * 2
    for level in range(4, 6): out += [level] * 2
    return out + [7]

def read(path):
    start, end, cur = [], [], None
    rows = [l.split() for l in open(path) if l.strip()]
    if any(r[0] == "end" for r in rows):
        k = [r[0] for r in rows].index("end")
        start, end = rows[:k], rows[k + 1:]
    else:
        end = rows
    f = lambda rs: [list(map(float, r[1:])) for r in rs]
    return f(start), f(end)

start, mine = read(dump)
_, ref = read(oracle)
n = len(mine)
side = max(k for k in range(1, 33) if k ** 3 <= n)
levels = chair_levels() if layout == 7 else [i if layout == 5 else (i // (side * side) if layout == 6 else ((i % 20) // 4 if layout == 8 else 0)) for i in range(n)]
rest = 0.1 if layout == 7 else 0.1   # cube centre at rest on level 0
pitch = 0.2

def rule(poses):
    worst_dy = worst_dh = 0.0
    ok = True
    for i, p in enumerate(poses):
        dy = abs(p[1] - (rest + pitch * levels[i]))
        dh = math.hypot(p[0] - start[i][0], p[2] - start[i][2])
        worst_dy, worst_dh = max(worst_dy, dy), max(worst_dh, dh)
        ok &= dy <= 0.005 * (levels[i] + 1) and dh <= 0.02
    return ok, worst_dy, worst_dh

def angle(a, b):
    dot = abs(sum(x * y for x, y in zip(a[3:], b[3:])))
    return math.degrees(2 * math.acos(min(1.0, dot)))

dist = [math.dist(a[:3], b[:3]) for a, b in zip(mine, ref)]
ang = [angle(a, b) for a, b in zip(mine, ref)]
worst = max(range(n), key=lambda i: dist[i])
ok_m, dy_m, dh_m = rule(mine)
ok_r, dy_r, dh_r = rule(ref)
print(f"vs oracle: max {1000 * max(dist):.2f} mm (cube {worst}, level {levels[worst]}), mean {1000 * sum(dist) / n:.2f} mm, "
      f"max angle {max(ang):.2f} deg | engine pass {ok_m} dy {1000 * dy_m:.1f} dh {1000 * dh_m:.1f} mm | "
      f"oracle pass {ok_r} dy {1000 * dy_r:.1f} dh {1000 * dh_r:.1f} mm")

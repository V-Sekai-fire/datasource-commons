# Worst interpenetration in a pose trace ("tick cube px py pz qw qx qy qz" per line): cube against cube by the
# separating axis test (the smallest overlap over the 15 axes), cube against the floor y = 0.
# Usage: penetration.py <trace> [half=0.1] [limit_mm=1]; prints the worst and RESULT, exits 1 over the limit.
import itertools, math, sys
from collections import defaultdict

path, half = sys.argv[1], float(sys.argv[2]) if len(sys.argv) > 2 else 0.1
limit = float(sys.argv[3]) / 1000 if len(sys.argv) > 3 else 0.001


def axes(qw, qx, qy, qz):
    return [(1 - 2 * (qy * qy + qz * qz), 2 * (qx * qy + qw * qz), 2 * (qx * qz - qw * qy)),
            (2 * (qx * qy - qw * qz), 1 - 2 * (qx * qx + qz * qz), 2 * (qy * qz + qw * qx)),
            (2 * (qx * qz + qw * qy), 2 * (qy * qz - qw * qx), 1 - 2 * (qx * qx + qy * qy))]


dot = lambda a, b: a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
cross = lambda a, b: (a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0])


def depth(a, b):
    (pa, ua), (pb, ub) = a, b
    t = tuple(pb[k] - pa[k] for k in range(3))
    if dot(t, t) > (4 * half) ** 2:
        return 0.0
    best = math.inf
    for l in ua + ub + [cross(x, y) for x in ua for y in ub]:
        n = math.sqrt(dot(l, l))
        if n < 1e-9:
            continue
        l = tuple(c / n for c in l)
        overlap = sum(half * abs(dot(u, l)) for u in ua + ub) - abs(dot(t, l))
        if overlap <= 0:
            return 0.0
        best = min(best, overlap)
    return best


ticks = defaultdict(dict)
for line in open(path):
    f = line.split()
    if len(f) == 9:
        ticks[int(f[0])][int(f[1])] = ((float(f[2]), float(f[3]), float(f[4])), axes(*map(float, f[5:9])))
worst = (0.0, None)
for t, cubes in sorted(ticks.items()):
    for i, (p, u) in cubes.items():
        low = p[1] - half * sum(abs(v[1]) for v in u)
        if -low > worst[0]:
            worst = (-low, f"tick {t} cube {i} floor")
    for (i, a), (j, b) in itertools.combinations(sorted(cubes.items()), 2):
        d = depth(a, b)
        if d > worst[0]:
            worst = (d, f"tick {t} cubes {i} {j}")
print(f"worst penetration {worst[0] * 1000:.3f} mm at {worst[1]}")
print(f"RESULT: {'PASS' if worst[0] <= limit else 'FAIL'}")
sys.exit(0 if worst[0] <= limit else 1)

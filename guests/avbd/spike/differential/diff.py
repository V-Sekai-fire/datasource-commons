# diff.py <scene>: AVBD and Jolt traces against MuJoCo, per tick; the first tick AVBD strays, and analytic checks.
import math, sys
scene = sys.argv[1]

def load(path):
    out = {}
    for l in open(path):
        t, i, *p = l.split()
        out[(int(t), int(i))] = list(map(float, p))
    return out

ref, avbd, jolt = load(f"{scene}.mj"), load(f"{scene}.avbd"), load(f"{scene}.jolt")
ticks = max(t for t, _ in ref)
cubes = max(i for _, i in ref) + 1

def err(trace, t):
    d = [math.dist(trace[(t, i)][:3], ref[(t, i)][:3]) for i in range(cubes) if (t, i) in trace]
    a = [math.degrees(2 * math.acos(min(1, abs(sum(x * y for x, y in zip(trace[(t, i)][3:], ref[(t, i)][3:])))))) for i in range(cubes) if (t, i) in trace]
    return (max(d) if d else float("nan")), (max(a) if a else float("nan"))

first = None
worst_a = worst_j = (0, 0, 0)
for t in range(1, ticks + 1):
    ea, aa = err(avbd, t)
    ej, aj = err(jolt, t)
    if ea > worst_a[0]: worst_a = (ea, aa, t)
    if ej > worst_j[0]: worst_j = (ej, aj, t)
    if first is None and ea > max(0.005, 2 * ej):
        first = (t, ea, ej)
ea, aa = err(avbd, ticks)
ej, aj = err(jolt, ticks)
print(f"{scene:7s} end: avbd {1000*ea:7.2f} mm {aa:5.1f} deg | jolt {1000*ej:7.2f} mm {aj:5.1f} deg | "
      f"worst avbd {1000*worst_a[0]:.1f} mm @t{worst_a[2]}, jolt {1000*worst_j[0]:.1f} mm @t{worst_j[2]} | "
      + (f"avbd strays at t{first[0]} ({1000*first[1]:.1f} vs jolt {1000*first[2]:.1f} mm)" if first else "avbd never strays"))

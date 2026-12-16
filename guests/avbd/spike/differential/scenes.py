# Writes the differential suite's start files: <scene>.start, one cube per line, 13 values x 1e9.
import math

def quat_axis(axis, degrees):
    h = math.radians(degrees) / 2
    n = math.sqrt(sum(a * a for a in axis))
    return [math.cos(h)] + [math.sin(h) * a / n for a in axis]

def cube(p, q=(1, 0, 0, 0), v=(0, 0, 0), w=(0, 0, 0)):
    return list(p) + list(q) + list(v) + list(w)

tilt = quat_axis((0, 0, 1), 20)
corner_low = 0.1 * (math.cos(math.radians(20)) + math.sin(math.radians(20)))
SCENES = {
    "fall": ([cube((0, 2.0, 0))], 60),
    "spin": ([cube((0, 5.0, 0), w=(0, 5, 0))], 30),
    "rest": ([cube((0, 0.1, 0))], 120),
    "slide": ([cube((0, 0.1, 0), v=(2, 0, 0))], 60),
    "corner": ([cube((0, corner_low + 0.05, 0), q=tilt)], 120),
    "tower8": ([cube((0, 0.1 + 0.2 * k, 0)) for k in range(8)], 300),
    "throw": ([cube((0, 0.1 + 0.2 * k, 0)) for k in range(5)] + [cube((-1.0, 0.3, 0), v=(7, 0, 0))], 90),
    "drag": ([cube((0, 0.1 + 0.2 * k, 0)) for k in range(5)] + [cube((-1.0, 0.3, 0))], 128),
}
for name, (cubes, ticks) in SCENES.items():
    with open(f"{name}.start", "w") as f:
        for c in cubes:
            f.write(" ".join(str(round(x * 1e9)) for x in c) + "\n")
    with open(f"{name}.ticks", "w") as f:
        f.write(f"{ticks}\n")
print(" ".join(SCENES))

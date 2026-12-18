# Ladder rung 3: 2-D boxes with rotation, one tick = integer interval constraints for Turbo (int64 build, native).
# Generalised coordinates per body (unit mass): x, y and phi = theta * rho (rho = s / sqrt 6, so the mass matrix is the
# identity), all in nm. Contacts (a corner of one box against the floor or the top face of the box below) are linearised
# about the tick's start pose; Jacobian rows are scaled by K and rounded to integers, and a rounding slack per coordinate
# keeps the integer system exactly feasible. Frictionless. Each tick: warm (last tick's flags and impulses fixed), then
# local repair, then cold search. Prints per-tick nodes and time, and whether the active contacts' Delassus matrix is a
# Z-matrix (every off-diagonal <= 0: the lattice case).
import math, re, subprocess, sys

SOLVE = sys.argv[1]
SCENE = sys.argv[2]
TICKS = int(sys.argv[3])
S = 500_000_000                       # cube side, nm
RHO = S / math.sqrt(6)
GRAV = 2_725_000                      # g dt^2 at 60 Hz, nm
K = 1000                              # Jacobian scale
M = 10**13                            # big M for impulses and gaps
BOUND = 10**15
TOL = 50_000 * K                      # an active contact may stay open up to 50 um (gap units are nm * K)
MARGIN = 20_000_000                   # candidate contacts within 2 cm
OPS = {"+": 0, "*": 1, "≤": 5}

if SCENE == "tilt":
    th = 0.05
    bodies = [[0.0, S / 2 * math.cos(th) + S / 2 * math.sin(th), th]]
elif SCENE == "stagger":
    bodies = [[0.0, S / 2, 0.0], [100_000_000.0, 1.5 * S, 0.0], [200_000_000.0, 2.5 * S, 0.0]]
elif SCENE == "tiltstack":
    bodies = [[0.0, S / 2, 0.0], [50_000_000.0, 1.5 * S + 6_300_000, 0.05]]
else:
    raise SystemExit("scene: tilt | stagger | tiltstack")
pose = [[float(v) for v in b] for b in bodies]   # x, y nm; theta rad
vel = [[0.0, 0.0, 0.0] for _ in bodies]          # nm and phi-nm per tick


def corners(b):
    x, y, th = pose[b]
    c, s = math.cos(th), math.sin(th)
    return [(x + dx * c - dy * s, y + dx * s + dy * c) for dx, dy in ((-S / 2, -S / 2), (S / 2, -S / 2), (S / 2, S / 2), (-S / 2, S / 2))]


def find_contacts():
    found = []  # (key, a, b or None, point, normal)
    for a in range(len(pose)):
        for ci, (px, py) in enumerate(corners(a)):
            if py < MARGIN:
                found.append(((a, ci, -1), a, None, (px, py), (0.0, 1.0)))
        for b in range(len(pose)):
            if b == a:
                continue
            xb, yb, thb = pose[b]
            n = (-math.sin(thb), math.cos(thb))
            for ci, (px, py) in enumerate(corners(a)):
                lx = (px - xb) * math.cos(thb) + (py - yb) * math.sin(thb)
                ly = -(px - xb) * math.sin(thb) + (py - yb) * math.cos(thb)
                if abs(lx) <= S / 2 and S / 2 - MARGIN < ly < S / 2 + MARGIN and pose[a][1] > yb:
                    found.append(((a, ci, b), a, b, (px, py), n))
    return found


def jac_row(body, point, n):
    x, y, _ = pose[body]
    rx, ry = point[0] - x, point[1] - y
    return [round(K * n[0]), round(K * n[1]), round(K * (rx * n[1] - ry * n[0]) / RHO)]


def build(contacts, warm, free):
    var, code, const = [], [], {}

    def new(lo, hi):
        var.append((lo, hi))
        return len(var) - 1

    def k(c):
        if c not in const:
            const[c] = new(c, c)
        return const[c]

    def linear(terms, lo=-BOUND, hi=BOUND):  # sum of (coefficient, variable)
        acc = None
        for c, v in terms:
            if c == 0:
                continue
            t = v if c == 1 else new(-BOUND, BOUND)
            if c != 1:
                code.append(("*", t, k(c), v))
            if acc is None:
                acc = t
            else:
                s = new(-BOUND, BOUND)
                code.append(("+", s, acc, t))
                acc = s
        return acc if acc is not None else k(0)

    one, Mc = k(1), k(M)
    dq = [[new(-BOUND, BOUND) for _ in range(3)] for _ in pose]  # coordinate change this tick
    rows, flags, lams = [], [], []
    for idx, (key, a, b, point, n) in enumerate(contacts):
        ja = jac_row(a, point, n)
        jb = [-v for v in jac_row(b, point, n)] if b is not None else None
        g0 = round(K * (point[1] if b is None else (n[0] * (point[0] - pose[b][0]) + n[1] * (point[1] - pose[b][1]) - S / 2)))
        terms = [(ja[i], dq[a][i]) for i in range(3)] + ([(jb[i], dq[b][i]) for i in range(3)] if jb else [])
        gap = new(0, M)
        code.append(("+", gap, k(g0), linear(terms)))  # gap = g0 + J dq
        w = warm.get(key) if idx not in free else None
        lam = new(*((w[1], w[1]) if w else (0, M)))
        flag = new(*((w[0], w[0]) if w else (0, 1)))
        nb, tb, tg = new(0, 1), new(0, M), new(0, M)
        code += [("+", one, flag, nb), ("*", tb, Mc, flag), ("*", tg, Mc, nb), ("≤", k(1), lam, tb)]
        open_gap = new(0, M + TOL)
        code += [("+", open_gap, tg, k(TOL)), ("≤", k(1), gap, open_gap)]
        rows.append((a, ja, b, jb))
        flags.append(flag)
        lams.append(lam)
    for body in range(len(pose)):  # K (dq - dq_hat) = sum J^T lambda + rounding slack
        for i in range(3):
            dq_hat = round(vel[body][i] - (GRAV if i == 1 else 0))
            terms = []
            for (a, ja, b, jb), lam in zip(rows, lams):
                if a == body:
                    terms.append((ja[i], lam))
                if b == body:
                    terms.append((jb[i], lam))
            push = linear(terms)
            slack = new(-K, K)
            lhs = new(-BOUND, BOUND)
            code += [("*", lhs, k(K), dq[body][i]), ("+", lhs, k(K * dq_hat), linear([(1, push), (1, slack)]))]
    header = [len(var), len(code), 2, -1, 0, 10000, 1, 200000, 0, len(flags)]
    text = " ".join(map(str, header + [x for lh in var for x in lh] + [x for c in code for x in (OPS[c[0]], c[1], c[2], c[3])]
                         + [0, 0, 0, len(flags), 1, 0, 0, 0] + (flags or [0])))
    return text, dq, flags, lams, rows


def run(text):
    open("in3.txt", "w").write(text + "\n")
    subprocess.run(["rm", "-f", "ck3"])
    r = subprocess.run(["taskset", "-c", "6", SOLVE, "in3.txt", "ck3", "0"], capture_output=True, text=True)
    us = float(re.search(r"solve_us ([0-9.]+)", r.stderr).group(1))
    blk = re.search(r"block 0 solutions (\d+) bound \S+ nodes (\d+)", r.stdout)
    store = [tuple(map(int, l.split())) for l in r.stdout.split("best ")[1].split("\n")[1:] if l.strip()] if "best 0" in r.stdout else None
    return us, int(blk.group(1)), int(blk.group(2)), store


warm, worst, total, failed = {}, 0.0, 0.0, False
for t in range(TICKS):
    contacts = find_contacts()
    keys = [c[0] for c in contacts]
    text, dq, flags, lams, rows = build(contacts, warm, set())
    us, sols, nodes, store = run(text)
    mode = "warm"
    if sols == 0 and warm:
        moving = {i for i in range(len(pose)) if max(abs(v) for v in vel[i]) > 1000}
        free = {i for i, c in enumerate(contacts) if c[1] in moving or c[2] in moving or c[0] not in warm}
        text, dq, flags, lams, rows = build(contacts, warm, free)
        u2, sols, n2, store = run(text)
        us, nodes, mode = us + u2, nodes + n2, f"repair{len(free)}"
    if sols == 0:
        text, dq, flags, lams, rows = build(contacts, {}, set())
        u2, sols, n2, store = run(text)
        us, nodes, mode = us + u2, nodes + n2, mode + "->cold"
    if sols == 0:
        print(f"tick {t}: NO SOLUTION ({mode}, {nodes} nodes, {len(contacts)} contacts)")
        failed = True
        break
    warm = {key: (store[f][0], store[l][0]) for key, f, l in zip(keys, flags, lams)}
    active = [i for i, f in enumerate(flags) if store[f][0] == 1]
    positive = 0
    for i in active:
        for j in active:
            if i < j:
                a1, j1, b1, k1 = rows[i]
                a2, j2, b2, k2 = rows[j]
                w = 0
                for body, r1 in ((a1, j1), (b1, k1)):
                    for body2, r2 in ((a2, j2), (b2, k2)):
                        if body is not None and body == body2:
                            w += sum(x * y for x, y in zip(r1, r2))
                positive += w > 0
    for body in range(len(pose)):
        d = [store[dq[body][i]][0] for i in range(3)]
        vel[body] = [float(v) for v in d]
        pose[body][0] += d[0]
        pose[body][1] += d[1]
        pose[body][2] += d[2] / RHO
    worst, total = max(worst, us), total + us
    if t < 4 or mode != "warm" or t % 15 == 0:
        print(f"tick {t:3d} {mode:16s} nodes {nodes:6d} {us:10.1f} us contacts {len(contacts)} active {len(active)} "
              f"positive-offdiag {positive} theta {[round(p[2], 4) for p in pose]} y {[round(p[1] / 1e6, 2) for p in pose]} mm")
ticks = t + 1 if not failed else t
print(f"scene {SCENE} ticks {ticks} mean {total / max(ticks, 1):.1f} us worst {worst:.1f} us {'FAIL' if failed else 'done'} "
      f"final theta {[round(p[2], 4) for p in pose]} x {[round(p[0] / 1e6, 1) for p in pose]} mm y {[round(p[1] / 1e6, 1) for p in pose]} mm")

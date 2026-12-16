# Ladder rung 3 with the rotation star (2-D form): each box is the star's points, the origin c and the four axis ends
# c +- h ex, c +- h ey (the 3-D star adds +- h ez: 7 points). Masses c 1/3, ends 1/6 each give the cube's mass and
# inertia exactly. Unknowns are the points' displacements; 2 x corner = 2c + s1 (p+x - p-x) + s2 (p+y - p-y), so a floor
# contact is an exact integer row. Rigidity: 7 linearised distance rows (2 x 5 - 3) with free multipliers, their
# direction from the tick's start, scaled by K and rounded. After the solve the points are fitted rigidly (weighted
# Kabsch over the star) and the fit sets the velocity. Frictionless, floor contacts only.
import math, os, re, subprocess, sys

SOLVE, SCENE, TICKS = sys.argv[1], sys.argv[2], int(sys.argv[3])
S = 500_000_000
H = S // 2
GRAV = 2_725_000
K = 1000
M = 10**13
BOUND = 10**15
TOL = int(os.environ.get("TOL", "2000"))             # nm an active contact may stay open
RIGID_TOL = int(os.environ.get("RIGID_TOL", "1000"))  # nm * K a linearised distance may drift
RIGID = os.environ.get("RIGID", "1") == "1"
STOPN = int(os.environ.get("STOPN", "5000"))
FLAGV, VALV = int(os.environ.get("FLAGV", "1")), int(os.environ.get("VALV", "3"))
MARGIN = 20_000_000
OPS = {"+": 0, "*": 1, "≤": 5}
WEIGHT = [2, 1, 1, 1, 1]                 # point masses in sixths: c, +x, -x, +y, -y
LOCAL = [(-1, -1), (1, -1), (1, 1), (-1, 1)]
PAIRS = [(0, 1), (0, 2), (0, 3), (0, 4), (1, 3), (3, 2), (2, 4)]   # 7 rigid distances


def star(x, y, th):
    c, s = math.cos(th), math.sin(th)
    return [[x, y], [x + H * c, y + H * s], [x - H * c, y - H * s], [x - H * s, y + H * c], [x + H * s, y - H * c]]


def corner_weights(s1, s2):   # twice the corner as a combination of the 5 points
    return [2, s1, -s1, s2, -s2]


if SCENE == "tilt":
    th = 0.05
    starts = [(0.0, H * math.cos(th) + H * math.sin(th), th)]
elif SCENE == "tilt3":
    starts = [(i * 700_000_000.0, H * math.cos(t) + H * math.sin(t), t) for i, t in enumerate((0.02, 0.05, 0.1))]
else:
    raise SystemExit("scene: tilt | tilt3")
pts = [star(*s) for s in starts]
vel = [[[0.0, 0.0] for _ in range(5)] for _ in starts]


def corner(b, s1, s2):
    w = corner_weights(s1, s2)
    return [sum(wi * p[i] for wi, p in zip(w, pts[b])) / 2 for i in range(2)]


def contacts_now():
    return [((a, ci), a, ci) for a in range(len(pts)) for ci, (s1, s2) in enumerate(LOCAL) if corner(a, s1, s2)[1] < MARGIN]


def build(contacts, warm, free):
    var, code, const = [], [], {}

    def new(lo, hi):
        var.append((lo, hi))
        return len(var) - 1

    def k(c):
        if c not in const:
            const[c] = new(c, c)
        return const[c]

    def linear(terms):
        acc = None
        for c, v in terms:
            if c == 0:
                continue
            t = v
            if c != 1:
                t = new(-BOUND, BOUND)
                code.append(("*", t, k(c), v))
            if acc is None:
                acc = t
            else:
                s = new(-BOUND, BOUND)
                code.append(("+", s, acc, t))
                acc = s
        return acc if acc is not None else k(0)

    one, Mc = k(1), k(M)
    d = [[[new(-BOUND, BOUND) for _ in range(2)] for _ in range(5)] for _ in pts]
    pushes = [[[[] for _ in range(2)] for _ in range(5)] for _ in pts]
    flags, lams = [], []
    for idx, (key, a, ci) in enumerate(contacts):   # 2 K gap = 2 K corner_y
        w = corner_weights(*LOCAL[ci])
        coef = [(a, p, 1, K * w[p]) for p in range(5)]
        g0 = round(2 * K * corner(a, *LOCAL[ci])[1])
        gap = new(0, M)
        code.append(("+", gap, k(g0), linear([(c, d[b][p][i]) for b, p, i, c in coef])))
        wv = warm.get(key) if idx not in free else None
        lam = new(*((wv[1], wv[1]) if wv else (0, M)))
        flag = new(*((wv[0], wv[0]) if wv else (0, 1)))
        nb, tb, tg, og = new(0, 1), new(0, M), new(0, M), new(0, M + 2 * K * TOL)
        code += [("+", one, flag, nb), ("*", tb, Mc, flag), ("*", tg, Mc, nb), ("≤", k(1), lam, tb),
                 ("+", og, tg, k(2 * K * TOL)), ("≤", k(1), gap, og)]
        for b, p, i, c in coef:
            pushes[b][p][i].append((c, lam))
        flags.append(flag)
        lams.append(lam)
    if RIGID:
        for body in range(len(pts)):
            for i, j in PAIRS:
                pi, pj = pts[body][i], pts[body][j]
                length = math.hypot(pi[0] - pj[0], pi[1] - pj[1])
                e = [round(K * (pi[q] - pj[q]) / length) for q in range(2)]
                row = [(body, i, q, e[q]) for q in range(2)] + [(body, j, q, -e[q]) for q in range(2)]
                stretch = new(-RIGID_TOL, RIGID_TOL)
                code.append(("+", stretch, k(0), linear([(c, d[b][p][q]) for b, p, q, c in row])))
                mu = new(-M, M)
                for b, p, q, c in row:
                    pushes[b][p][q].append((c, mu))
    for body in range(len(pts)):   # K^2 m_p (d - d_hat) = sum J^T lambda + slack, m_p in sixths
        for p in range(5):
            for i in range(2):
                dhat = round(vel[body][p][i] - (GRAV if i == 1 else 0))
                scale = K * K * WEIGHT[p]
                lhs = new(-BOUND, BOUND)
                slack = new(-scale, scale)
                code += [("*", lhs, k(scale), d[body][p][i]),
                         ("+", lhs, k(scale * dhat), linear([(1, linear(pushes[body][p][i])), (1, slack)]))]
    header = [len(var), len(code), 2, -1, 0, 10000, 1, STOPN, 0, max(len(flags), 1)]
    text = " ".join(map(str, header + [x for lh in var for x in lh] + [x for c in code for x in (OPS[c[0]], c[1], c[2], c[3])]
                         + [0, FLAGV, 0, max(len(flags), 1), 1, VALV, 0, 0] + (flags or [0])))
    return text, d, flags, lams


def run(text):
    open("in5.txt", "w").write(text + "\n")
    subprocess.run(["rm", "-f", "ck5"])
    r = subprocess.run(["taskset", "-c", "4", SOLVE, "in5.txt", "ck5", "0"], capture_output=True, text=True)
    us = float(re.search(r"solve_us ([0-9.]+)", r.stderr).group(1))
    blk = re.search(r"block 0 solutions (\d+) bound \S+ nodes (\d+)", r.stdout)
    store = [tuple(map(int, l.split())) for l in r.stdout.split("best ")[1].split("\n")[1:] if l.strip()] if "best 0" in r.stdout else None
    return us, int(blk.group(1)), int(blk.group(2)), store


def fit(moved):   # weighted Kabsch over the star (2-D)
    total = sum(WEIGHT)
    cx = sum(w * q[0] for w, q in zip(WEIGHT, moved)) / total
    cy = sum(w * q[1] for w, q in zip(WEIGHT, moved)) / total
    ref = star(0.0, 0.0, 0.0)
    a = b_ = 0.0
    for w, q, r in zip(WEIGHT, moved, ref):
        qx, qy = q[0] - cx, q[1] - cy
        a += w * (qx * r[0] + qy * r[1])
        b_ += w * (qy * r[0] - qx * r[1])
    norm = math.hypot(a, b_)
    cs, sn = a / norm, b_ / norm
    return [[cx + cs * r[0] - sn * r[1], cy + sn * r[0] + cs * r[1]] for r in ref]


def angle(body):
    c, px = pts[body][0], pts[body][1]
    return math.atan2(px[1] - c[1], px[0] - c[0])


warm, worst, total, failed, t = {}, 0.0, 0.0, False, 0
for t in range(TICKS):
    contacts = contacts_now()
    keys = [c[0] for c in contacts]
    text, d, flags, lams = build(contacts, warm, set())
    us, sols, nodes, store = run(text)
    mode = "warm" if warm else "cold"
    if sols == 0 and warm:
        text, d, flags, lams = build(contacts, {}, set())
        u2, sols, n2, store = run(text)
        us, nodes, mode = us + u2, nodes + n2, "warm->cold"
    if sols == 0:
        print(f"tick {t}: NO SOLUTION ({mode}, {nodes} nodes, {len(contacts)} contacts)")
        failed = True
        break
    warm = {key: (store[f][0], store[l][0]) for key, f, l in zip(keys, flags, lams)}
    active = sum(store[f][0] for f in flags)
    for body in range(len(pts)):
        moved = [[pts[body][p][i] + store[d[body][p][i]][0] for i in range(2)] for p in range(5)]
        rigid = fit(moved)
        vel[body] = [[rigid[p][i] - pts[body][p][i] for i in range(2)] for p in range(5)]
        pts[body] = rigid
    worst, total = max(worst, us), total + us
    if t < 4 or mode != "warm" or t % 15 == 0:
        print(f"tick {t:3d} {mode:11s} nodes {nodes:6d} {us:10.1f} us contacts {len(contacts)} active {active} "
              f"theta {[round(angle(b), 4) for b in range(len(pts))]} y {[round(pts[b][0][1] / 1e6, 2) for b in range(len(pts))]} mm")
ticks = t if failed else t + 1
print(f"scene {SCENE} ticks {ticks} mean {total / max(ticks, 1):.1f} us worst {worst:.1f} us {'FAIL' if failed else 'done'} "
      f"theta {[round(angle(b), 4) for b in range(len(pts))]} y {[round(pts[b][0][1] / 1e6, 1) for b in range(len(pts))]} mm")

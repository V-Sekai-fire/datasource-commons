# Ladder rung 3, rotation-star form: each 2-D box is three equal-mass points (centre c, axis ends p1 = c + h ex,
# p2 = c + h ey; mass 1/3 each gives the cube's inertia exactly), so the unknowns are point positions only. A corner is
# the integer combination (1 - s1 - s2) c + s1 p1 + s2 p2, so a floor contact is exactly linear with integer
# coefficients: no angle, no lever arm, no rounding. Box-on-box contacts use the lower box's face normal from the tick's
# start, scaled by K and rounded. Rigidity is not in the solve: after it, each body's points are fitted rigidly
# (2-D Kabsch over the three points, the rotation star's fit) and the fit sets the velocity. Frictionless.
import math, re, subprocess, sys

SOLVE, SCENE, TICKS = sys.argv[1], sys.argv[2], int(sys.argv[3])
S = 500_000_000                       # cube side, nm
H = S // 2
GRAV = 2_725_000                      # g dt^2 at 60 Hz, nm
K = 1000
M = 10**13
BOUND = 10**15
TOL = 2_000                           # an active contact may stay open up to 2 um (integer divisibility needs slack)
MARGIN = 20_000_000
FLAGV = int(__import__("os").environ.get("FLAGV", "1")); VALV = int(__import__("os").environ.get("VALV", "3"))
OPS = {"+": 0, "*": 1, "≤": 5}
LOCAL = [(-1, -1), (1, -1), (1, 1), (-1, 1)]  # corner signs (s1, s2)


def frame(x, y, th):
    c, s = math.cos(th), math.sin(th)
    return [[x, y], [x + H * c, y + H * s], [x - H * s, y + H * c]]


if SCENE == "tilt":
    th = 0.05
    starts = [(0.0, H * math.cos(th) + H * math.sin(th), th)]
elif SCENE == "tilt3":
    starts = [(i * 700_000_000.0, H * math.cos(t) + H * math.sin(t), t) for i, t in enumerate((0.02, 0.05, 0.1))]
elif SCENE == "stagger":
    starts = [(0.0, H, 0.0), (100_000_000.0, 3.0 * H, 0.0), (200_000_000.0, 5.0 * H, 0.0)]
elif SCENE == "tiltstack":
    starts = [(0.0, H, 0.0), (50_000_000.0, 3.0 * H + 6_300_000, 0.05)]
else:
    raise SystemExit("scene: tilt | tilt3 | stagger | tiltstack")
pts = [frame(*s) for s in starts]          # per body: 3 points [x, y], nm (float, fitted rigid)
vel = [[[0.0, 0.0] for _ in range(3)] for _ in starts]


def corner(b, s1, s2):
    c, p1, p2 = pts[b]
    w = (1 - s1 - s2, s1, s2)
    return [sum(wi * p[i] for wi, p in zip(w, (c, p1, p2))) for i in range(2)]


def contacts_now():
    found = []
    for a in range(len(pts)):
        for ci, (s1, s2) in enumerate(LOCAL):
            px, py = corner(a, s1, s2)
            if py < MARGIN:
                found.append(((a, ci, -1), a, ci, None, (0.0, 1.0)))
            for b in range(len(pts)):
                if b == a or pts[a][0][1] <= pts[b][0][1]:
                    continue
                c, p1, p2 = pts[b]
                ex = [(p1[i] - c[i]) / H for i in range(2)]
                ey = [(p2[i] - c[i]) / H for i in range(2)]
                lx = (px - c[0]) * ex[0] + (py - c[1]) * ex[1]
                ly = (px - c[0]) * ey[0] + (py - c[1]) * ey[1]
                if abs(lx) <= H and H - MARGIN < ly < H + MARGIN:
                    found.append(((a, ci, b), a, ci, b, (ey[0], ey[1])))
    return found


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
    d = [[[new(-BOUND, BOUND) for _ in range(2)] for _ in range(3)] for _ in pts]   # point displacement this tick
    pushes = [[[[] for _ in range(2)] for _ in range(3)] for _ in pts]
    flags, lams = [], []
    for idx, (key, a, ci, b, n) in enumerate(contacts):
        s1, s2 = LOCAL[ci]
        w = (1 - s1 - s2, s1, s2)
        if b is None:   # floor: gap = corner_y, exact integer row (scaled by K so both kinds share units)
            coef = [(a, p, 1, K * w[p]) for p in range(3)]
            g0 = round(K * corner(a, s1, s2)[1])
        else:           # gap = n . (corner_a - c_b) - H, n from the start pose; the face moves with b's centre only
            nk = [round(K * n[0]), round(K * n[1])]
            coef = [(a, p, i, nk[i] * w[p]) for p in range(3) for i in range(2)] + [(b, 0, i, -nk[i]) for i in range(2)]
            pa, cb = corner(a, s1, s2), pts[b][0]
            g0 = round(K * (n[0] * (pa[0] - cb[0]) + n[1] * (pa[1] - cb[1]) - H))
        gap = new(0, M)
        code.append(("+", gap, k(g0), linear([(c, d[body][p][i]) for body, p, i, c in coef])))
        wv = warm.get(key) if idx not in free else None
        lam = new(*((wv[1], wv[1]) if wv else (0, M)))
        flag = new(*((wv[0], wv[0]) if wv else (0, 1)))
        nb, tb, tg, og = new(0, 1), new(0, M), new(0, M), new(0, M + K * TOL)
        code += [("+", one, flag, nb), ("*", tb, Mc, flag), ("*", tg, Mc, nb), ("≤", k(1), lam, tb),
                 ("+", og, tg, k(K * TOL)), ("≤", k(1), gap, og)]
        for body, p, i, c in coef:
            pushes[body][p][i].append((c, lam))
        flags.append(flag)
        lams.append(lam)
    RIGID_TOL = int(__import__("os").environ.get("RIGID_TOL", "1000"))  # nm * K the linearised distance may drift
    if __import__("os").environ.get("RIGID", "1") == "1":
        for body in range(len(pts)):   # linearised rigidity: e_ij . (d_i - d_j) = 0 for the three point pairs, free multiplier
            for i, j in ((0, 1), (0, 2), (1, 2)):
                pi, pj = pts[body][i], pts[body][j]
                length = math.hypot(pi[0] - pj[0], pi[1] - pj[1])
                e = [round(K * (pi[q] - pj[q]) / length) for q in range(2)]
                row = [(body, i, q, e[q]) for q in range(2)] + [(body, j, q, -e[q]) for q in range(2)]
                stretch = new(-RIGID_TOL, RIGID_TOL)
                code.append(("+", stretch, k(0), linear([(c, d[b][p][q]) for b, p, q, c in row])))
                mu = new(-M, M)
                for b, p, q, c in row:
                    pushes[b][p][q].append((c, mu))
    for body in range(len(pts)):   # K^2 (d - d_hat) = sum J^T lambda + slack  (lambda in gap units)
        for p in range(3):
            for i in range(2):
                dhat = round(vel[body][p][i] - (GRAV if i == 1 else 0))
                lhs = new(-BOUND, BOUND)
                slack = new(-K * K, K * K)
                code += [("*", lhs, k(K * K), d[body][p][i]),
                         ("+", lhs, k(K * K * dhat), linear([(1, linear(pushes[body][p][i])), (1, slack)]))]
    header = [len(var), len(code), 2, -1, 0, 10000, 1, int(__import__("os").environ.get("STOPN", "5000")), 0, max(len(flags), 1)]
    text = " ".join(map(str, header + [x for lh in var for x in lh] + [x for c in code for x in (OPS[c[0]], c[1], c[2], c[3])]
                         + [0, FLAGV, 0, max(len(flags), 1), 1, VALV, 0, 0] + (flags or [0])))
    return text, d, flags, lams


def run(text):
    open("in3s.txt", "w").write(text + "\n")
    subprocess.run(["rm", "-f", "ck3s"])
    r = subprocess.run(["taskset", "-c", "5", SOLVE, "in3s.txt", "ck3s", "0"], capture_output=True, text=True)
    us = float(re.search(r"solve_us ([0-9.]+)", r.stderr).group(1))
    blk = re.search(r"block 0 solutions (\d+) bound \S+ nodes (\d+)", r.stdout)
    store = [tuple(map(int, l.split())) for l in r.stdout.split("best ")[1].split("\n")[1:] if l.strip()] if "best 0" in r.stdout else None
    return us, int(blk.group(1)), int(blk.group(2)), store


def fit(body, moved):  # rigid fit of the three moved points (2-D Kabsch, equal weights)
    cx = sum(q[0] for q in moved) / 3
    cy = sum(q[1] for q in moved) / 3
    ref = frame(0.0, 0.0, 0.0)
    rc = [sum(q[i] for q in ref) / 3 for i in range(2)]
    a = b_ = 0.0
    for q, r in zip(moved, ref):
        qx, qy, rx, ry = q[0] - cx, q[1] - cy, r[0] - rc[0], r[1] - rc[1]
        a += qx * rx + qy * ry
        b_ += qy * rx - qx * ry
    norm = math.hypot(a, b_)
    cs, sn = a / norm, b_ / norm
    return [[cx + cs * (r[0] - rc[0]) - sn * (r[1] - rc[1]), cy + sn * (r[0] - rc[0]) + cs * (r[1] - rc[1])] for r in ref]


def angle(body):
    c, p1, _ = pts[body]
    return math.atan2(p1[1] - c[1], p1[0] - c[0])


warm, worst, total, failed, t = {}, 0.0, 0.0, False, 0
for t in range(TICKS):
    contacts = contacts_now()
    keys = [c[0] for c in contacts]
    text, d, flags, lams = build(contacts, warm, set())
    us, sols, nodes, store = run(text)
    mode = "warm" if warm else "cold"
    if sols == 0 and warm:
        free = {i for i, c in enumerate(contacts) if c[0] not in warm or max(abs(v) for q in vel[c[1]] for v in q) > 1000}
        text, d, flags, lams = build(contacts, warm, free)
        u2, sols, n2, store = run(text)
        us, nodes, mode = us + u2, nodes + n2, f"repair{len(free)}"
    if sols == 0 and warm:
        text, d, flags, lams = build(contacts, {}, set())
        u2, sols, n2, store = run(text)
        us, nodes, mode = us + u2, nodes + n2, mode + "->cold"
    if sols == 0:
        print(f"tick {t}: NO SOLUTION ({mode}, {nodes} nodes, {len(contacts)} contacts)")
        failed = True
        break
    warm = {key: (store[f][0], store[l][0]) for key, f, l in zip(keys, flags, lams)}
    active = sum(store[f][0] for f in flags)
    for body in range(len(pts)):
        moved = [[pts[body][p][i] + store[d[body][p][i]][0] for i in range(2)] for p in range(3)]
        rigid = fit(body, moved)
        vel[body] = [[rigid[p][i] - pts[body][p][i] for i in range(2)] for p in range(3)]
        pts[body] = rigid
    worst, total = max(worst, us), total + us
    if t < 4 or mode not in ("warm",) or t % 15 == 0:
        print(f"tick {t:3d} {mode:14s} nodes {nodes:6d} {us:10.1f} us contacts {len(contacts)} active {active} "
              f"theta {[round(angle(b), 4) for b in range(len(pts))]} y {[round(pts[b][0][1] / 1e6, 2) for b in range(len(pts))]} mm")
ticks = t if failed else t + 1
print(f"scene {SCENE} ticks {ticks} mean {total / max(ticks, 1):.1f} us worst {worst:.1f} us {'FAIL' if failed else 'done'} "
      f"theta {[round(angle(b), 4) for b in range(len(pts))]} x {[round(pts[b][0][0] / 1e6, 1) for b in range(len(pts))]} mm "
      f"y {[round(pts[b][0][1] / 1e6, 1) for b in range(len(pts))]} mm")

# Ladder rung 2: a 1-D brick pyramid stepped tick by tick with Turbo (native, timed in process), a brick dropped onto
# the apex. Each tick: warm (last tick's contact flags and impulses fixed); if that is bot, cold search.
import subprocess, sys, re
SOLVE = sys.argv[1]; W = int(sys.argv[2]); TICKS = int(sys.argv[3]); DROP = int(sys.argv[4])  # drop height um
REPAIR = int(sys.argv[5]) if len(sys.argv) > 5 else 0  # 1: on warm failure free only contacts touching moving bricks
S, G, M, B = 500_000, 2_725, 10_000_000, 1_000_000_000
OPS = {"+": 0, "*": 1, "≤": 5}
bricks = [(L, j) for L in range(W) for j in range(W - L)] + [("top", 0)]
supports = {}
for (L, j) in bricks:
    if L == "top": supports[(L, j)] = [(W - 1, 0)]
    elif L == 0: supports[(L, j)] = ["floor", "floor"]
    else: supports[(L, j)] = [(L - 1, j), (L - 1, j + 1)]
contacts = [(br, s) for br in bricks for s in supports[br]]
y = {br: (br[0] + 1) * S if br[0] != "top" else (W + 1) * S + DROP for br in bricks}
vel = {br: 0 for br in bricks}
def build(warm, free=frozenset()):
    var, code, const = [], [], {}
    def new(lo, hi): var.append((lo, hi)); return len(var) - 1
    def k(c):
        if c not in const: const[c] = new(c, c)
        return const[c]
    one, Mc, zero = k(1), k(M), k(0)
    yv = {br: new(-B, B) for br in bricks}
    below = {br: [] for br in bricks}; above = {br: [] for br in bricks}
    flags, lams = [], []
    for ci, (br, s) in enumerate(contacts):
        lo_hi = warm[ci] if warm and ci not in free else None
        lam = new(*(lo_hi[1], lo_hi[1]) if lo_hi else (0, M)); gap, p = new(0, M), new(-B, B)
        b = new(*(lo_hi[0], lo_hi[0]) if lo_hi else (0, 1)); nb, tb, tg = new(0, 1), new(0, M), new(0, M)
        bottom = k(0) if s == "floor" else yv[s]
        code += [("+", p, bottom, gap), ("+", yv[br], p, k(S)), ("+", one, b, nb), ("*", tb, Mc, b), ("*", tg, Mc, nb),
                 ("≤", k(1), lam, tb), ("≤", k(1), gap, tg)]
        below[br].append(lam)
        if s != "floor": above[s].append(lam)
        flags.append(b); lams.append(lam)
    def total(ts):
        acc = ts[0]
        for t in ts[1:]:
            s_ = new(-B, B); code.append(("+", s_, acc, t)); acc = s_
        return acc
    for br in bricks:
        yhat = k(y[br] + vel[br] - G)  # dt folded into units: vel in um per tick
        a = new(-B, B)
        code += [("+", a, yhat, total(below[br] + [zero])), ("+", a, yv[br], total(above[br] + [zero]))]
    header = [len(var), len(code), 2, -1, 0, 10000, 1, 2_000_000, 0, len(flags)]
    text = " ".join(map(str, header + [x for lh in var for x in lh] + [x for c in code for x in (OPS[c[0]], c[1], c[2], c[3])]
                         + [0, 0, 0, len(flags), 1, 0, 0, 0] + flags))
    return text, yv, flags, lams
def run(text):
    open("in.txt", "w").write(text + "\n")
    subprocess.run(["rm", "-f", "ck"])
    r = subprocess.run(["taskset", "-c", "6", SOLVE, "in.txt", "ck", "0"], capture_output=True, text=True)
    us = float(re.search(r"solve_us ([0-9.]+)", r.stderr).group(1))
    blk = re.search(r"block 0 solutions (\d+) bound \S+ nodes (\d+)", r.stdout)
    store = [tuple(map(int, l.split())) for l in r.stdout.split("best ")[1].split("\n")[1:] if l.strip()] if "best 0" in r.stdout else None
    return us, int(blk.group(1)), int(blk.group(2)), store
warm = None; worst = 0; total_us = 0; colds = 0
for t in range(TICKS):
    text, yv, flags, lams = build(warm); us, sols, nodes, store = run(text); mode = "warm" if warm else "cold"
    if warm and sols == 0 and REPAIR:
        moving = {br for br in bricks if vel[br] != 0 or y[br] + vel[br] - G != y[br]}
        moving = {br for br in bricks if vel[br] != 0}
        free = frozenset(ci for ci, (br, s_) in enumerate(contacts) if br in moving or s_ in moving)
        rt, yv, flags, lams = build(warm, free); us2, sols, nodes2, store = run(rt); us += us2; nodes += nodes2; mode = f"repair{len(free)}"
    if warm and sols == 0:
        cold_text, yv, flags, lams = build(None); us2, sols, nodes2, store = run(cold_text); us += us2; nodes += nodes2; mode = "warm->cold"; colds += 1
    if sols == 0: print(f"tick {t}: NO SOLUTION ({mode}, {nodes} nodes)"); break
    warm = [(store[f][0], store[l][0]) for f, l in zip(flags, lams)]
    for br in bricks:
        ny = store[yv[br]][0]; vel[br] = ny - y[br]; y[br] = ny
    worst = max(worst, us); total_us += us
    active = sum(1 for f, _ in warm if f)
    if t < 5 or mode != "warm" or t % 20 == 0:
        print(f"tick {t:3d} {mode:10s} nodes {nodes:5d} {us:9.1f} us  top y {y[('top',0)]-(W+1)*S:9d} um  active {active}/{len(contacts)}")
ok = abs(y[("top",0)] - y[(W-1,0)] - S) == 0 if sols else False
print(f"gate {'PASS' if sols and ok else 'FAIL'} bricks {len(bricks)} contacts {len(contacts)} ticks {t+1} mean {total_us/(t+1):.1f} us worst {worst:.1f} us cold fallbacks {colds}")

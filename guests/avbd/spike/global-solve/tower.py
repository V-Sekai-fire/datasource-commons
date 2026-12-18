# One tick of a resting 1-D cube tower as an integer constraint problem for Turbo (the integer codec):
# positions and gaps in um, contact impulses as um of position change (equal masses), int32 bounds.
# Body i (1..N) rests on i-1 (0 = floor, fixed at 0). Per contact i: lambda_i >= 0, gap_i >= 0, and
# complementarity through a boolean b_i: lambda_i <= M b_i, gap_i <= M (1 - b_i). Search branches on b.
import sys
N = int(sys.argv[1]); value_order = int(sys.argv[2]) if len(sys.argv) > 2 else 0
S, G, M, INF = 500_000, 2_725, 10_000_000, 2_147_483_647  # cube 0.5 m, g dt^2 at 60 Hz, big-M 10 m
var = []; code = []
def new(lo, hi): var.append((lo, hi)); return len(var) - 1
const = {}
def k(c):
    if c not in const: const[c] = new(c, c)
    return const[c]
one, Mc = k(1), k(M)
y = [k(0)] + [new(-1_000_000_000, 1_000_000_000) for _ in range(N)]
lam = [None] + [new(0, M) for _ in range(N)] + [k(0)]
b = [None] + [new(0, 1) for _ in range(N)]
for i in range(1, N + 1):
    yhat = k(i * S - G)
    a = new(-1_000_000_000, 1_000_000_000)
    code.append(("+", a, yhat, lam[i]))         # a = yhat + lambda_i
    code.append(("+", a, y[i], lam[i + 1]))     # a = y_i + lambda_{i+1}   (y_i = yhat + lambda_i - lambda_{i+1})
    gap, p = new(0, M), new(-1_000_000_000, 1_000_000_000)
    code.append(("+", p, y[i - 1], gap))        # p = y_{i-1} + gap_i
    code.append(("+", y[i], p, k(S)))           # y_i = p + S
    nb, tb, tg = new(0, 1), new(0, M), new(0, M)
    code.append(("+", one, b[i], nb))           # 1 = b + nb
    code.append(("*", tb, Mc, b[i]))
    code.append(("*", tg, Mc, nb))
    code.append(("≤", k(1), lam[i], tb))       # lambda_i <= M b_i (reified, held true)
    code.append(("≤", k(1), gap, tg))          # gap_i <= M (1 - b_i)
print("bot 0"); print(f"variables {len(var)}")
for lo, hi in var: print(lo, hi)
print(f"bytecodes {len(code)}")
for op, x, yy, z in code: print(op, x, yy, z)
print("strategies 2"); print(f"0 {value_order} {N} " + " ".join(str(b[i]) for i in range(1, N + 1))); print("1 0 0")
print("objective 1 0")
print(f"# expect lambda_i = {G}*(N-i+1), y_i = i*S", file=sys.stderr)

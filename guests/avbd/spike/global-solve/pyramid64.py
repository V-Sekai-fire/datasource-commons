# One tick of a resting brick pyramid (vertical only) as integer constraints for Turbo: layer L has W-L bricks, brick j
# rests on bricks j and j+1 below (layer 0 on the floor, two contacts each). Each brick: y = yhat + sum(lambda below) -
# sum(lambda above); each contact: gap = y_top - y_bottom - S >= 0, lambda >= 0, complementarity by a boolean.
import sys
W = int(sys.argv[1]); value_order = int(sys.argv[2]) if len(sys.argv) > 2 else 0
import os
S, G, M = 500_000, 2_725, 10_000_000
OFF = int(os.environ.get("OFF", "0")); B = int(os.environ.get("BOUND", "1000000000"))
var, code, const = [], [], {}
def new(lo, hi): var.append((lo, hi)); return len(var) - 1
def k(c):
    if c not in const: const[c] = new(c, c)
    return const[c]
one, Mc, zero = k(1), k(M), k(0)
y, below, above, bs = {}, {}, {}, []
for L in range(W):
    for j in range(W - L): y[L, j] = new(-B, B); below[L, j] = []; above[L, j] = []
def contact(top, bottom_y):
    lam, gap, p, b, nb, tb, tg = new(0, M), new(0, M), new(-B, B), new(0, 1), new(0, 1), new(0, M), new(0, M)
    code.extend([("+", p, bottom_y, gap), ("+", y[top], p, k(S)), ("+", one, b, nb), ("*", tb, Mc, b), ("*", tg, Mc, nb),
                 ("≤", k(1), lam, tb), ("≤", k(1), gap, tg)])
    bs.append(b); return lam
for L in range(W):
    for j in range(W - L):
        for s in range(2):
            if L == 0: lam = contact((L, j), k(OFF))
            else: lam = contact((L, j), y[L - 1, j + s]); above[L - 1, j + s].append(lam)
            below[L, j].append(lam)
def total(terms):  # chain of + bytecodes, returns the sum variable
    acc = terms[0]
    for t in terms[1:]:
        s = new(-B, B); code.append(("+", s, acc, t)); acc = s
    return acc
for (L, j), yy in y.items():
    yhat = k(OFF + (L + 1) * S - G)
    up = total(below[L, j] + [zero]); down = total(above[L, j] + [zero])
    a = new(-B, B)
    code.append(("+", a, yhat, up)); code.append(("+", a, yy, down))  # y = yhat + up - down
print("bot 0"); print(f"variables {len(var)}")
for lo, hi in var: print(lo, hi)
print(f"bytecodes {len(code)}")
for c in code: print(*c)
print("strategies 2"); print(f"0 {value_order} {len(bs)} " + " ".join(map(str, bs))); print("1 0 0"); print("objective 1 0")
print(f"bricks {len(y)} contacts {len(bs)}", file=sys.stderr)

# Spike: block-coloured Gauss–Seidel, parametric over cores

Question: how much faster is one island's tick when the AVBD solve runs as block-coloured Gauss–Seidel on T cores?

- `slang/AvbdSlang/Solve.lean`: the solve kernel gets phases (sizes[4]): 0 step start, 1 primal over a body range,
  2 dual over a contact range, 3 step end, 4 the whole step on one core (the old kernel). A contact reads the cached
  constraint value when its other end has a later colour, or the same colour and a later index; with every colour 0
  this is the old index order, so `AVBD_K=1` is bit-identical to main.
- `guest/avbd_host.cpp`: `AVBD_K` contiguous index blocks, coloured greedily in block order over the pair contacts
  between them. Each sweep runs colour by colour; the blocks of one colour are spread over `AVBD_THREADS` pthreads
  (spin barrier), then the duals split into T ranges. No contact joins two blocks of one colour, so the answer
  depends on K, never on T.

## Results (`coresweep.txt`; native, ms per tick, mean of seeds 1–3, pinned with taskset)
| Level | K=1, T=1 | Best | Gain |
|---|---|---|---|
| 124 floor | 0.109 | 0.088 (K=2, T=2) | 1.24× |
| 64 block | 0.277 | 0.267 (K=4, T=2) | 1.04× |
| 125 block | 0.597 | 0.552 (K=4, T=2) | 1.08× |
| 216 block | 1.108 | 1.019 (K=4, T=2) | 1.09× (fails at every K: needs more iterations) |

- Determinism: every K gives the same digest at T = 1, 2, 4; K = 1 equals main's digest.
- Frontier (7 levels × 8 seeds, 3 planted defects): K=4 T=2 passes 7/7, catches 21/21. K=8 T=4 passes 6/7 (the
  8-tower 5/8 at 3 iterations; the coloured-jacobi spike found K = 8 needs 4), catches 21/21.
- T = 4 and K = 16 usually lose to T = 2: barriers per colour cost more than the work they split.

## Why the gain is small
Only the solve's primal and dual sweeps are threaded. The contact kernel, the Lean broadphase and allocation, and the
step start and end still run on one core, so Amdahl caps the gain. Next for cores: the contact kernel per pair
(no colouring needed) and the step start/end per body. On the 124 target the native tick already fits (125 block
0.6 ms); the live path's gap is the interpreted rules (~65× native), which only the JIT closes.

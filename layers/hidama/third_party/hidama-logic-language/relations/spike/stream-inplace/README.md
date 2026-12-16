# Spike: stream nodes rewritten in place

Question: the kernel's heap grows with the steps a search takes, not with the
streams still live. Can `whnf` rewrite the nodes it consumes instead, with the
same answers in the same order, and can a check tell when that is unsafe?

## Why

Measured on the native runtime (`kanren_search.cpp` at 19fc767, every
`alloc_0` counted by its caller), V-Sekai-fire/garrison-sandbox-fire's
`tools/braid/cycle_b.vsrel`, which runs out of the 24M-word heap at 89 of its 90
answers:

| Allocated by | Nodes | Share of the heap |
| --- | ---: | ---: |
| `mplus` stream nodes | 1,012,256 | about 42% |
| `imm` stream nodes | 990,453 | about 41% |
| other stream nodes (`bind`, `unit`, waits) | about 200,000 | about 8% |
| `key_copy` (complexity.md #3) | 484,965 words | 2.0% |

`whnf` (Search.lean, the `fk =? sMPLUS` and `sBIND` cases) allocates a new
`imm` and a new `mplus` at every interleaving step, `imm (mplus b a.inner)`, and
drops the node it consumed; nothing reclaims it until the run ends. That is
O(steps) heap. It is not a row of `notes/complexity.md`; #4's "170 heap words a
branch" is part of it.

## The model

`Spike.lean` is a heap of stream nodes and the kernel's forcing rules for
`mplus` (with its swap), `bind`, `imm` and a relation call (an `imm` of a call
node). It runs each program two ways:

- `alloc`, the kernel today: new nodes at every step, none reclaimed.
- `inplace`: the step rewrites the node it consumed and the child it returned,
  and a node consumed for good (a call once expanded, an `mplus` whose left
  side ended, a `cons` the driver read) goes to a free list that allocation
  takes from first.

In place is safe only while each node has one owner. The checked run counts,
before every rewrite, the pointers to the node from the nodes reachable from
the roots. A node being forced does not own the child it is forcing: that
pointer is stale until the child's result comes back, as the kernel's `whnf`
reads the node's other fields from its `C` stack. The planted program `dup`
puts one stream on both sides of an `mplus`, as a copied child pointer would
(the kernel's `wait_map` and tabling copies).

## Run

```sh
nix develop -c bash -c 'lake build && .lake/build/bin/spike'
```

The devshell (`flake.nix`) carries nixpkgs's `lean4` (4.35.0); the model uses
Lean's core library only. The native build runs the whole spike in about 40 ms
(`lean --run` interprets it and is far slower).

## Results (2026-12-13, WSL x86_64 desk)

| Program | Answers | Identical order | Steps | `alloc` peak (nodes) | `inplace` peak (nodes) |
| --- | ---: | --- | ---: | ---: | ---: |
| perm n=3 | 6 | yes | 208 | 242 | 28 |
| perm n=4 | 24 | yes | 980 | 1,229 | 76 |
| perm n=5 | 120 | yes | 5,579 | 7,460 | 241 |
| perm n=6 | 720 | yes | 37,686 | 53,133 | 930 |
| filtered n=4 | 6 | yes | 1,130 | 1,426 | 77 |
| filtered n=5 | 30 | yes | 6,326 | 8,443 | 242 |
| filtered n=6 | 180 | yes | 42,164 | 59,028 | 931 |

`filtered` is `cycle_b`'s shape: every order, then a test. The `alloc` peak
grows with the steps (about x7 a step of n); the `inplace` peak grows with the
live streams (about x3.9), 57 times smaller at n=6.

- Checked `inplace` runs of `filtered` n=3 and n=4: 0 violations.
- Planted `dup`: `alloc` gives 12 answers, `inplace` 6, and the check records
  a violation: caught.
- A first version of the check also flagged the clean programs (5 and 23
  violations): it counted the stale pointer of a node being forced. Excluding
  that field cleared them and left the planted catch.

## Verdict

Rewriting in place keeps the answers and their order and turns the stream heap
from O(steps) to O(live streams) on this model. For the kernel it holds only
where a node has one owner.

- [ ] Tabling in the model: tables, waits, reuse copies.
- [ ] The substitution's versions and ticks in the model.
- [ ] The paths that copy a child pointer (`wait_map`, the tabling master and
  reuse copies) keep allocating, or copy before they write.
- [ ] The kernel change runs the same ownership check against its examples.
- [x] The first ownership check's false positives (the stale pointer of a node
  being forced): removed.

# Parked: the grouping families at level 2

Status: parked (operator, 2026-12-13). Level 2 of the growth frontier (`vsrel_feed growth` with
`VSREL_GROWTH_SIZES=512,1024,2048,4096`) is 32/64 on main: the four lex families complete 4,096 items, the four
grouping families (`flat`, `nested`, `blocks`, `alts`) do not. Rounds 5 to 8 in CHANGELOG.md hold the runs.

## What was measured

- The usable heap is 27,131,904 words (419 * 2^16 less the reserved and keep areas), so 4,096 items need at most
  about 6,620 heap words an item.
- Grouping's heap an item is constant across sizes (an arena: nothing is reclaimed, about 5 words a search step).
  Before round 8's bind packing (which took lex about 5% down): `flat` 12,068 to 12,222, `alts` 12,896 to 14,412,
  `nested` 14,881 to 16,143, `blocks` 16,350 to 17,805 words an item. Grouping needs about half.
- Where `flat`'s heap went at 1,024 tokens (round 7, by allocation caller): stream nodes 26% (bind 32% of them,
  imm 22%, unit 20%, mplus 12%), term cells 24% (69% of them from `copy_term`, table answers copied in and out),
  call and answer keys 21% (`key_copy`), clones 8.6%, substitution extensions 4.2%, states 3.6%.
- A call's key is the whole remaining token tree, about 66 words a token; the key buffer is 2^18 words (round 8), so
  keys alone stop `flat` near 4,000 tokens.
- Tried and not kept: sharing terms with no variable in `copy_term` (round 7, branch `kernel/ground-share`): heap 4%
  to 14% smaller, no cell moved at level 2.

## What was not measured

- Grouping's heap an item after round 8's bind packing.
- The live fraction of the heap (what the search still reaches) at any point of a run; the shares above only suggest
  that streams, clones and temporaries, about 60%, are garbage soon after they are made.

## Keys as interned ids (complexity.md #3)

Each distinct subterm stored once, and a key or a stored answer becomes ids.

- How a subterm is found: to be decided (the call trie's array-mapped tries over `[tag, child ids]` words are one
  candidate; no hashing, by complexity.md's rule).
- Keys with variables (numbered by first occurrence): to be decided.
- Answers: to be decided (stored as ids and rebuilt on use, or shared when they have no variable).
- Expected share: up to the keys' 21% and most of `copy_term`'s 17%; by itself this does not halve grouping's heap.

## A precise copying collector

Reclaim what the search no longer reaches.

- Object layouts: to be decided (29 allocation sites in Search.lean, several of them raw variable-size arrays with no
  header).
- Roots: to be decided (the registers, the stacks `S_`, `C_`, `EV`, `OC`, `RS`, `CP_`, `TR_`, the tables, and the
  persistent bindings `B_` with rerooting).
- When to collect: to be decided.

## Resume condition

Resumes when the operator unparks it, or when a vsrel program stops with `!memory` at a size its driver cannot cut
into pieces. Keys as ids come first (the cheaper player); the collector follows if they fall short.

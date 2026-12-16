# Changelog: the growth frontier of vsrel

Each round of frontier learning (the frontier-learning skill): what was tried, whether frontier success rose, and what
was kept. The frontier is `vsrel_feed growth` (feed/Feed/Growth.lean): levels are input families of the shrubbery
lexer and grouping, eight seeds each, sizes 128 to 1024 run in one piece; success is fixed before each round. The map
of what to try is notes/complexity.md.

## Round 11: shared ground terms, answers checked against the stored terms

A new level, from garrison-sandbox-fire's `tools/aoi/check.sh`: its 3D geometry
runs out of the fixed heap (`!memory`) at Garrison's pin and on main alike, not
a regression; AOI was written against the 8x heap, which was removed, and its
worst case needs 1.67x. The heap is an arena freed only by ticks and by the
depth-first mode, and the stream search copies instead of mutating.

- **P1** `copy_term` shares a pair with no variable (`ground`, cached in the
  pair's second word) instead of copying it.
- **P2** `answer_eq`: a new answer is checked against the stored answer terms
  in `key_term`'s order (stored variables are slots numbered by first
  occurrence, so they compare without a map), so no key copy is kept per
  answer: the `e + 5`/`e + 6` arrays are no longer written.

Planted lane: `VKR_PLANT_ANSWER_NEW` (R14 bit 16) makes every stored answer a
mismatch, so every answer is new; it must change `path_tabled`
(`tests/run_tests.sh`).

Results (native, the 8x-heap measurement runtime, the same answers and steps):
halo case 1 45.2M heap words to 26.5M (fits the 27.5M heap); box case 3 33.8M
to 29.1M; `box_extra` case 4 1.52x to 1.31x; `box_covered` case 4 1.46x to
1.25x. The full AOI run stopped before the halo and ring scenarios, so the
3D geometry still does not fit every case. `tests/run_tests.sh` passes all 87 checks (Ubuntu 24.04, riscv64 gcc 13),
the planted lane included; `build.sh` does not build `yamlld_to_json` (a lake
executable in `front/`), so it was built with lake beforehand. Kept: less heap, the
same answers. Next: the wait arrays (`wait_merge` 4.0M words, 88 a merge;
`wait_map` 2.6M), then stream nodes and clones.

## Round 10: a guard chain read whole

Round 9's depth-first search read only an arm's first guard. A KHR `switch` with two or more cases guards its default
arm with a chain of disequalities (`n != 100`, `n != 200`, ...); at `n = 200` the first passes and the second fails,
so both arms looked viable, a choice point stayed open, and the next loop call handed the program back to the stream
search: garrison-sandbox-fire's capacity model ran out of heap again (its wire loop: 600 iterations, 1.3M words).
Found by bisecting that model; a debug host printed the hand-back at step 6,022 of a 2-case switch loop.

- **P1** `viable` reads an arm through its conjunctions guard by guard (the goals after a conjunction's first wait on
  the upper half of `RS`), keeping an equality's bindings for the guards after it and undoing them when the arm is
  decided.

Results (native): a 3-case switch loop of 100,000 iterations 35,163 heap words, where round 9 ran out (23.6M);
`examples/khr_switch_loop` (400 iterations, so its drawing runs to the end) 9,783 against 126,166; a 2-case switch loop of 20,000 from 5.78M words to 36,003; khr_loops 1,858 to 1,049. Every other
example the same answers and heap as round 9; FlatZinc unchanged. Kept. The gate checks khr_switch_loop's heap under
2^16, which round 9's runtime fails.

## Round 9: KHR loops run in the memory they keep

A new level, outside the shrubbery feeds: a KHR `while` loop. Measured before any change (main 9183e66, native):
each iteration kept about 262 heap words (stream nodes 113, terms 52, `dup_state` 48, `ext` 32; 1,000 iterations
262,233 words, 64,000 16.8M), so 256,000 iterations ran out (`!memory`), and garrison-sandbox-fire's capacity model
had to be cut into one program a viewer. Success, fixed after that measurement and before the change: a loop of
200,000 iterations finishes under 2^17 heap words with the same answers, and every example, FlatZinc problem and
feed unchanged. The player, in the kernel (Search.lean):

- The depth-first mode runs every program with no tick (it ran only one-relation programs): a relation call runs in
  place, in a new frame `[n, slot...]`; goal nodes carry their frame and choice points theirs (7 words).
- A disjunction whose arm's leading guards already fail (an equality or disequality, through conjunctions) takes the
  other arm with no choice point, so a KHR branch, loop or `math/eq` leaves none.
- At a call with no choice point open, the heap is compacted once it grows past twice its last live size (at least
  2^16 words): the goals, the log and the variables are copied above the top, every binding resolved, variables
  renumbered and a variable's older sets dropped, then slid down; the trail and `B` are cleared.
- A call with a choice point open, or of a tabled relation (every user relation), hands the program back to the
  stream search, which skips the answers already printed: with no choice point open the search is one path, so the
  answers and their order are the interleaving search's.

Results (native, this desk): `examples/khr_long_loop` (200,000 iterations, a logic variable bound before the loop)
32,224 heap words, total 1,199,980 (4 × (3,846 × 78 + 7) by hand); main ran out of heap on it. A 256,000-iteration
loop: 10,365 words where main ran out; 26 steps an iteration where main took 106. Every example and its `.expected`, and the FlatZinc problems, unchanged against main;
`vsrel_feed cost` lex and group at levels 2, 4 and 8: the same steps and heap as main (they bail at their first
tabled call), time 4-9% lower. Kept.

Planted, both caught: a depth-first search that never collects (`VKR_PLANT_NO_GC`) runs out of heap on
khr_long_loop; a collection that copies variables without their bindings (`VKR_PLANT_GC_UNRESOLVED`) loses its
answer. The first planted lane tried, a plain loop, did not catch the second: KHR values live in the variable store
already walked, so khr_long_loop binds a logic variable before its loop.

Not measured: the FlowRV guest (CI's gate), the growth frontier's success rates (the cost command showed the same
steps and heap), a tabled relation that could run depth first (none does: they hand back at once).

## Round 8: the runtime's budget from measured peaks; written before the frontier run

Level 2 as round 7 defined it (sizes 512 to 4,096; base main 8/64, measured on this desk today). Kept when level 2's
frontier success rises over 8/64 and level 1 stays 64/64. The players:

- **P1** the 112 MiB budget redistributed by measured use. Peaks over 531 runs (examples, FlatZinc, the MicroC check,
  garrison's tools/aoi and tools/braid models, and level-2 runs; the last word written, so a lower bound): `S_` 30,
  `C_` 2,207, `EV` 28, `OC` 16, `RS` 1,776, `CP_` 130, `TR_` 47 words; `B_` 457,405 of 1,048,576. `S_`, `C_`, `OC`
  and `RS` become 2^16 words, `CP_` 6 * 2^14, `TR_` 2^17 (its own size, no longer `BIND_WORDS`); each keeps at least
  30 times its peak, and an overflow is `!memory`, never silent. The heap takes the rest: 24 * 2^20 to 421 * 2^16
  words (+9.6%). Examples, FlatZinc, cycle_b, the MicroC check and tools/aoi unchanged (seen before this entry).
- **P2** P1 and round 7's P1 (ground terms shared by `copy_term`, branch `kernel/ground-share`): the lex families
  stopped at 5,869 words an item against about 5,900 needed, within either player's reach.

Results of P1 and P2, then a third player registered before its run: level 2 P1 16/64 (lex `words` 0/8 to 8/8), P2
16/64 (ground sharing adds nothing again). Lex `operators` and `code` then stopped at 4,096 short by about 5%
(6,764 and 6,599 words an item); the heap's last 1.1M words were the keep areas (`KEEP_WORDS`, 2 * 2^19: 0 words
used over 613 runs), and lex `code` stopped in `kput` (the key buffer, 2^17). Seen with the cost command before this
entry: packing a bind into 4 words (goal and frame at 1 and 3; `wait_map` writes `entry` only to a master) takes
lex's heap an item about 5% down with every check unchanged.

- **P3** P1, a bind packed into 4 words, the keep areas 2^17 words each, and the key buffer 2^18 (the heap 419 *
  2^16 words, the budget unchanged). The key buffer is a bound raised again: keys still grow with the input (#3).

Result: P1 and P3 kept, P2 not. Level 2: P3 32/64 (all four lex families 8/8 at 4,096; the grouping families 0/8,
about twice the heap an item they need); level 1 64/64 for P1, P2 and P3 (P1's first level-1 run was spoiled by a
cost command sharing its build directory's `feed/src.vsrel`; rerun clean). Every planted lane 0/8. Examples,
FlatZinc, cycle_b and the MicroC check unchanged; garrison tools/aoi one case more complete (9 lines with incomplete
runs, from 10). What grouping needs at 4,096: about half its heap a token; the rest of the constant is the arena
(nothing reclaimed) and keys that grow with the input (#3).
## Round 7: level 2 (sizes 512 to 4,096), and ground terms shared; written before the frontier run

Level 1 (sizes to 1,024) is mastered (round 6: 64/64). Level 2: the same levels, seeds, players and planted lanes at
sizes 512, 1,024, 2,048 and 4,096 (`VSREL_GROWTH_SIZES`, new in `feed/Feed/Growth.lean`). Base: main (eb64116).
Kept when level 2's frontier success rises over the base, measured on this desk the same day, and level 1 stays 64/64.

- **P1** a term with no variable anywhere in its structure is shared by `copy_term`, not copied (terms are not
  changed once built); a pair memoizes it in its spare word `t + 1` (`ground`: a post-order, each pair decided once).

Seen before this entry (the cost command, seed 0): on main every family runs out of the heap (24M words) by 4,096
items at a constant 5,900 to 18,000 words an item, and `flat` and `blocks` also overflow the key buffer at 4,096
(`kput`); `flat` at 1,024 spends its heap on stream nodes 26%, term cells 24% (69% of them `copy_term`'s), call keys
21% (`key_copy`), clones 9%. With P1: heap an item falls 4% to 14% (flat 12,068 to 10,913; lex words 6,124 to 5,858)
and no family completes 4,096; examples, FlatZinc, cycle_b (21 MB) and the MicroC check unchanged.

Result: level 2 base 8/64, P1 8/64 (only lex `string` completes 4,096); level 1 64/64 for both. P1 not kept: the
answers are the same and the heap 4% to 14% smaller, but no cell moves. Kept on branch `kernel/ground-share`. What
level 2 needs: heap an item under about 5,870 words (24M words over 4,096 items) for every family, against 5,900 to
16,000 now. The heap is an arena with nothing reclaimed, so it grows with steps (about 5 words a step); sharing,
sizing and interning each take a share of the constant, and none takes a factor of 2 to 3. Reclaiming what the
search no longer reaches does: a precise copying collector is possible because every heap object's layout is known
(a term by its tag, a stream node by `ssz`, a table entry by its fixed fields).

## Round 6: stream nodes sized by kind, and the call-key buffer within the budget; written before the frontier run

Base: main (be0605a, round 5's kernel: 48/64). Success, levels, seeds, sizes and the planted lanes as in round 5;
kept when frontier success rises over the base measured on this desk the same day. Players, each against the base
and the second with the first:

- **P1** a stream node takes its kind's words (`ssz`: imm 3, cons and mplus 4, bind and call 6, master 7, reuse 8,
  wait 10; a cons is 4 because `whnf` turns a cons into an mplus in place), and masters and reuse nodes are copies of
  their source's size (`clone`) instead of 10 words each.
- **P2** the call-key buffer `K_` from 2^16 to 2^17 words, within the runtime's 112 MiB budget (0.46 MiB was free).
  A bound raised, not an order: a tabled call's key is the whole remaining token tree, about 66 words a token, so
  `flat` at 1,028 tokens needs about 68,000 words. Complexity #3 (keys as interned ids) removes that order.

Seen before this entry (the cost command, seed 0 only, not the frontier): with P1 the heap a token of `flat` falls
from about 15,800 to 12,000 words and `blocks` completes at 1,101 tokens; `flat` at 1,028 stops in `kput` (the key
buffer, peak 8,618, 17,050, 34,194 words at 132, 258 and 513 tokens), not in the heap. Examples, FlatZinc, cycle_b
and the MicroC check unchanged with P1.

Result: both kept. Frontier success 48/64 (base, this desk) to 56/64 with P1 (`blocks` 0/8 to 8/8) and 64/64 with
P1 and P2 (`flat` 0/8 to 8/8); every planted lane 0/8 in all three runs; steps grow with exponents about 1.03. The
four grouping levels and the four lexing levels are mastered at sizes to 1,024: the next level is the same families
to 4,096, where the keys' order (#3) decides. Also measured: examples, FlatZinc and the MicroC check unchanged;
cycle_b 90 answers, 23 MB (27 MB before); garrison tools/aoi unchanged (10 lines with incomplete runs on base and
candidate: its 3D cases are term copies into tables, #3).

## Round 5: stream nodes rewritten in place (#38); written before the frontier run

The change: `whnf` (Search.lean) rewrites the `mplus` or `bind` node it consumes, and the `imm` or `cons` it got from
forcing that node's left child, instead of allocating two new nodes and dropping both (issue #38: about 83% of
cycle_b's heap). Cases: `mplus` over an `imm` (with its swap) or a `cons`, the same after a resumed wait
(`fMPLUSB`), and `bind` over an `imm` or a `cons` (the `cons` node becomes the `mplus` of the head's goal stream and
the rewritten `bind`). The master and wait copies keep allocating (they share children; the spike's open item).
Order, stated: the change was found by measuring issue #38's own program (garrison's tools/braid/cycle_b.vsrel)
before this round was written; that measurement is reported below, not counted as the frontier.

Success, fixed now, the same definition as rounds 2 to 4 (`vsrel_feed growth`, eight seeds a level, sizes 128 to
1024): every size gives the C++ reader's answer, and the step, heap and wall-time exponents are at most 1.2.
Frontier success is the passing seeds of the 64. Base: main (77c0b75; its kernel is 5b6a4cc's), built with the same compilers on this desk
and run now (the record's 32/64 is from another desk). Kept when the candidate's frontier success is higher than
the base's. Planted lanes, both must fail: the list-fed lane (every seed), and the build from before the call trie
(f81e433) as the planted runtime (every lexer seed, as in round 3).

Also measured, outside the frontier: the examples and the FlatZinc problems (answers unchanged), cycle_b whole on
the stock heap, and garrison's tools/aoi 3D cases (incomplete runs counted).

Result: kept. Frontier success 32/64 (base, measured here) to 48/64. Grouping's `nested` and `alts` levels went from
0/8 to 8/8 (step, heap and time exponents 0.99 to 1.08); the lexer's four levels stay 8/8; `flat` and `blocks` stay
0/8, out of heap only at 1024 tokens (16 runs each). The planted lanes fail as they must: the list-fed lane on every
seed, the pre-call-trie runtime on every lexer seed (time exponents 1.42 to 1.45). Outside the frontier: the examples
and FlatZinc problems unchanged; cycle_b gives all 90 answers (base: 89, then out of heap) in a 27 MB process (base
98 MB), its first 89 the base's in order; garrison's tools/aoi: lines with an incomplete run 25 to 10, ok lines 19
to 33. What fills the heap now, measured on an aoi 3D case that still runs out: terms (`mk`, mostly through
`copy_term`, 56%) and table keys (`key_copy`, 37.5%); stream nodes 5%. Next on the map: #3, a global trie of
interned terms, so tables hold terms without copying them.

The same branch adds KHR's bitwise operations to the kernel's `arith` (`and`, `or`, `xor` on int and bool, `lsl`,
`asr`; vkrc routes them; examples/khr_bitwise.vsrel against values computed in C), so a logical shift right can be
written from them: `and(asr(x, s), xor(lsl(asr(2147483648, s), 1), 4294967295))`, equal to `x >> s` on 6.4 million
cases and both int readings.

## Round 4: a `conde`'s branch chosen by its guard (not kept)

Branch `dev/conde-select` (2f038b7): `disj_select` in Search.lean reads each branch's guard (`x == c`, `x != c`, or
`x == c` lowered through `math/eq` into a boolean slot) and, when the slot is bound, evaluates only the branch that can
match. Answers unchanged: the examples, the FlatZinc problems, and the lexer and grouping of every source equal the
C++ reader's. The pre-select runtime is the planted runtime. Grouping, flat, seed 0, at 132 to 1028 tokens: steps a
token 1957 to 2098 before, 1288 to 1479 after; heap a token 23k to 26k before, 20k to 23k after. One 1028-token run
still outgrows the 24M-word heap, so grouping stays 0/8 and frontier success stays 32/64. Not kept: the heap is
copying terms into tables and answers (#3), not branches. Next on the map: #3, a global trie.

## Round 3: a wall-time gate (#35)

The runtime's linear table lookup made time grow as the square of the input while steps and heap stayed linear, so
round 2's success definition (answers equal the C++ reader's; step and heap exponents at most 1.2) passed it. Success
now also needs the wall-time exponent at most 1.2, and the build from before the call trie is a planted runtime that
must fail. Result, eight seeds: the four lexer levels 8/8 (time exponents 0.88 to 0.95); the planted runtime fails
every lexer seed (time exponents 1.44 to 1.51); the list-fed planted lane fails every seed. Grouping's four levels
stay 0/8: its time and steps are linear, but at about 26k heap words a token one 1024-token run outgrows the heap.
Frontier success 32/64. Next on the map: #4, branch selection for `conde` (most of grouping's steps and heap a token).

## Round 2: the call trie (#34)

`table_find` (65% of a grouping run's time) became a call trie of array-mapped tries with lazy expansion. Answers
unchanged; wall time doubles with the input (the lexer's time exponent 0.90, was 1.45); heap +1 to 2%. Kept. The
frontier's success did not yet measure time, so this round's rise shows only in round 3.

## Round 1: the lexer a character at a time (#33)

The list-recursive lexer copied the rest of the line into every tabled call: steps and heap ×3.2 to ×4.3 a doubling.
`lex_feed` reads a character at a time with seven numbers of state, fed as a balanced tree. The four lexer levels 0/8
to 8/8 (step exponents 0.86 to 0.98, heap 0.88 to 1.00); the same step fed as a list, the planted lane, fails every
seed. Grouping 0/8 (heap at 1024 tokens). Kept.

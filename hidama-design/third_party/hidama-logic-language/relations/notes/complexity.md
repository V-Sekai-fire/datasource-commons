# Orders of growth, and their optimal replacements

Every cost in the pipeline, what it is today, and what replaces it. n is the input's size, T the tables of a run, A a
table's answers, |k| a call key's words, v a term's distinct variables. *Measured* entries come from bpftrace
(`profile:hz` samples and uprobe counts on the native runtime) or the growth frontier (`vsrel_feed growth`); *read*
entries come from the code. Replacements use no hashing (bit tests and `popcount` only), stay deterministic, and are
written in Lean, C or vsrel.

| # | where | today | replacement | target |
|---|---|---|---|---|
| 1 | kernel `table_find` | was O(T·\|k\|) a call, O(n²) a run, 65% of the time (measured) | **done**: a call trie over the key words `[rel, length, key...]`, its maps bitmap-and-`popcount` array-mapped tries on the word's bits, leaves expanded lazily where keys share words (XSB's subgoal tries, ART's lazy expansion) | O(\|k\|) (measured: wall time ×2.0 a doubling where it was ×3.7, the lexer's time exponent 0.90 where it was 1.45; `table_find` gone from the profile; heap +1 to 2%) |
| 2 | kernel answer check (`whnf`) | O(A·\|a\|) an answer, O(A²) a table (read) | an answer trie per call with substitution factoring: only the call variables' bindings (XSB) | O(\|bindings\|) |
| 3 | kernel `key_copy`, `copy_term`, `kput`, `cp` | whole terms copied into every table and answer; the heap's constant (measured) | a global trie: each distinct subterm stored once, keys become ids (YapTab's GT-ST) | O(new subterms) an insert |
| 4 | a `conde`'s branch choice | O(branches): about 25 steps and 170 heap words a branch (measured) | first-argument indexing: branches that start `x == constant` become a jump table on the constant's id (an AMT) | O(1). Tried in round 4 (branch `dev/conde-select`, not kept): a guard selector cut grouping's steps a token by about 30% and heap a token by about 15% (measured), but heap stays about 23k words a token, so grouping stays 0/8; #3 is the heap's constant |
| 5 | kernel `key_term` variable numbering | O(v²) a key (read) | an array indexed by variable id, cleared by epoch stamps | O(v) |
| 6 | kernel `copy_term` variable map `MP` | O(v²) an answer (read) | the same stamped array | O(v) |
| 7 | kernel `wait_resume`, `wait_map` | O(waiters) a resume (read) | a ready queue per table: a consumer is queued when its table gains an answer | O(1) a ready consumer |
| 8 | kernel `eval` op 11 (a KHR variable's get) | O(sets so far) a get (read) | a persistent AMT from variable id to value in the state, path-copied where states fork | O(log₃₂ V) |
| 9 | kernel `walk` | O(binding chain) (read) | bind a variable to the walked end, so chains stay one link | O(1) amortized |
| 10 | kernel `reroot` | O(diffs between versions) (read) | Baker's rerooting while search stays on one branch; Dietz's fully persistent arrays if profiles show thrashing under interleaving | O(1) amortized, O(log log m) worst |
| 11 | host answer printer | O(V²) numbering, O(L²) log dedupe (read) | stamped arrays indexed by variable id and log key | O(V), O(L) |
| 12 | compiler `json()` type placeholders | O(occurrences × \|body\|) (read) | assign the type indices first, emit once | O(\|body\|) |
| 13 | compiler `decl` dedupe | O(D) a node (read) | an ordered map on interned op ids | O(log D) |
| 14 | compiler `--shrubbery`, `--sexp` printing | O(n·depth) (read) | one output buffer, appended in order | O(n) |
| 15 | vkrc `fold` | O(n log n) (read) | catenable lists (Okasaki's thesis, §7.2.1) or difference lists | O(n) |
| 16 | vkrc JSON field lookup | O(keys) (read) | sorted keys, binary search | O(log keys) |
| 17 | std/shrubbery.vsrel's lexer | a list down the characters: O(n²) heap and steps (measured: ×3.2 to ×4.3 a doubling) | `lex_feed`: a character at a time, a few numbers of state, fed as a balanced tree | O(n) steps and heap (measured: exponents 0.86 to 0.98) |
| 18 | `lex_feed`, `group_feed` argument copying | O(n log n) tree copying; O(n·d) stack copying in grouping, d the nesting (read) | with #3, subtrees and frames are ids | O(n) |
| 19 | relations/feed `balanced`, `flat` | O(n log n) (read) | build and flatten with an accumulator | O(n) |
| 20 | relations/feed: the library compiled again every piece | O(n/P × \|library\|) (read) | compile once; the runtime gives the program its input as data, looked up through #1 | O(n + \|library\|) |

#1 and #2 remove the squares; #3 and #4 most of the constant (heap a token, cost a choice). #5 to #11 are local to
the kernel and the host. #12 to #16 are in the C++ compiler and vkrc, which the Lean bootstrap replaces
(notes/bootstrap.md): they are fixed there, not in the C++.

## Sources

- XSB's subgoal and answer tries, substitution factoring: Swift and Warren, "XSB: Extending Prolog with Tabled Logic
  Programming", TPLP (arXiv 1012.5123), citing Ramakrishnan et al. 1999.
- Global tries: Raimundo and Rocha, "Global Trie for Subterms" (arXiv 1112.3780).
- Hash array mapped tries in tabling: Areias and Rocha, "A Simple and Efficient Lock-Free Hash Trie Design for
  Concurrent Tabling", TPLP (arXiv 1405.2850), after Bagwell, "Ideal Hash Trees" (2001).
- The call trie in a tabling library: Desouter, Van Dooren and Schrijvers, "Tabling as a Library with Delimited
  Control" (arXiv 1507.08087).
- Hash tables for tables (B-Prolog): Zhou, "Linear Tabling Strategies and Optimizations" (arXiv 0705.3468).
- Catenable lists, numerical representations: Okasaki, "Purely Functional Data Structures", CMU-CS-96-177 (1996).
- Not fetched, cited from memory: Okasaki and Gill, "Fast Mergeable Integer Maps" (1998); Dietz, "Fully Persistent
  Arrays" (1989).

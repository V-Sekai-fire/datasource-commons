-- SPDX-License-Identifier: Apache-2.0
import LeanSlang
/-!
# The microKanren search, as a Slang kernel

The whole search of `vkr_runtime.cpp` (Hemann and Friedman's streams, delayed calls, Byrd's tabling, the goal
interpreter over the bytecode of `vkr.h`) written over int buffers, since Slang has no recursion and no heap.
Pointers become heap indices (0 is null); each recursive routine keeps an explicit stack.

Buffers (all int): `W` the program words, `H` the heap, `R` the registers, `S` the term stack (inst, unify,
key, copy), `C` the stream stack (whnf), `EV` the goal stack (eval), `K` the variant key, `KV` its variables,
`MP` copy_term's variable map, `OC` the occurs check's stack, `B` the bindings, `RS` reroot's stack, `CP` the
depth-first mode's choice points and `TR` its trail.

The substitution is a persistent array by Baker's rerooting: `B[var]` holds the bindings of one version, the
root, and every other version is a chain of diffs to it. A version node is `[kind, var, value, next]`: kind 1
the root (its array is `B`), kind 2 a diff (this version is `next` with `B[var] = value`). A lookup in the root
is one read; using another version first reroots to it, reversing the diffs on the way, so a search that moves
one level at a time pays one diff per move. `H[40]` is the empty version.

Depth-first mode (commands 6 and 7) runs a program with no tick as a depth-first search. A binding is written to
`B` and recorded on the trail; a choice point keeps the alternative, its frame, the goals after it, the trail top,
the heap top, the log and the variables. Backtracking undoes the trail and resets the heap top: the failed branch
allocated everything above the mark, so its memory is one arena, freed at once. A disjunction whose arm's leading
guards already fail takes the other arm with no choice point, so a KHR branch or loop leaves none. A relation call
runs in place while no choice point is open; with none open the search is one path, so its answers come in the
interleaving search's order, and the heap is compacted there (gc: the live goals, log and variables copied, every
binding resolved, the rest freed), so a loop runs in the memory it keeps, not the memory it touched. A call with a
choice point open, or of a tabled relation, hands the program back to the stream search (R11 = 2).

Heap objects, in words:
  term   [tag, id, lo, hi]          TV id; TI/TF the 64 bits lo, hi; TB/TS id; TP lo = first, hi = rest
  sub    [var, term, next]          varb [index, term, next]      log [fmt, n, terms, next]
  state  [sub, counter, vars, log]
  stream [kind, state, a, b, goal, frame, entry, index, susps, nsusp]   reuse: b the end of its answers, -1 unread
  entry  [rel, nparams, key, keylen, answers, keys, keylens, count, cap, next]     susp [entry, seen, stream]
Fixed: `H[8]` a scratch root, `H[16]` the empty list, `H[24]` the empty stream, `H[64..]` where a failed
allocation lands while the error unwinds.

Registers: 0 heap top, 1 error (1 memory, 2 budget, 3 bytecode, 4 stream, 5 tabled term), 2 budget, 3 tables,
4 key length, 5 key variables, 6 map size, 7 command, 8-10 arguments, 11 result, 12 state out, 13 the stream,
34 the table of constant terms, 14 planted defects (bit 1 mplus without its swap, bit 2 unify takes a pair's rest first,
bit 4 the collection keeps bindings unresolved, bit 8 no collection), 15-23 the sizes of
H, S, C, EV, K, MP, OC, B, RS; depth-first mode: 24 on, 25 goals, 26 log, 27 variables, 28 choice points, 29 trail
top, 31 collections, 32-33 the sizes of CP and TR, 36 the collected heap's base, 37 the next variable id, 38 the
words at which to collect, 39 the collection's next variable id.

Commands: 1 init (R8 heap base; R12 the empty state), 2 start (relation R8, arguments R9, state R10),
3 next answer (R11 1 with its state in R12, else 0), 4 unify R8 and R9 under the substitution R10, 5 reroot
to version R8 (so `B` holds its bindings, for the host to read), 6 run relation 0 depth-first to its first
answer (R11 1 with its state in R12, else 0), 7 its next answer.
-/
namespace KanrenSlang.Search
open LeanSlang

abbrev E := SlangExpr
abbrev St := SlangStmt
instance : Add E := ⟨.bin "+"⟩
instance : Sub E := ⟨.bin "-"⟩
instance : Mul E := ⟨.bin "*"⟩
instance : OfNat E k := ⟨.var (toString k)⟩
def v (s : String) : E := .var s
def c (f : String) (a : List E) : E := .call f a
def eqE (a b : E) : E := .bin "==" a b
def neE (a b : E) : E := .bin "!=" a b
def ltE (a b : E) : E := .bin "<" a b
def leE (a b : E) : E := .bin "<=" a b
def gtE (a b : E) : E := .bin ">" a b
def geE (a b : E) : E := .bin ">=" a b
def andE (a b : E) : E := .bin "&&" a b
def orE (a b : E) : E := .bin "||" a b
def band (a b : E) : E := .bin "&" a b
infix:50 " =? " => eqE
infix:50 " !=? " => neE
infix:50 " <? " => ltE
infix:50 " <=? " => leE
infix:50 " >? " => gtE
infix:50 " >=? " => geE
infixr:35 " &&? " => andE
infixr:30 " ||? " => orE
def tern (q a b : E) : E := .ternary q a b
def set (a b : E) : St := .assign a b
infixr:20 " ≔ " => set
def I : SlangType := .scalar .int
def I64 : SlangType := .named "int64_t"
def F64 : SlangType := .named "double"
def int (n : String) (e : E) : St := .declare I n (some e)
def iff (q : E) (t e : List St) : St := .ifThen q t e
def when (q : E) (t : List St) : St := .ifThen q t []
def loop (q : E) (b : List St) : St := .whileLoop q b
def ret (e : E) : St := .ret (some e)
def retv : St := .ret none
def run (e : E) : St := .expr e
/-- `if q1 { b1 } else if q2 { b2 } ... else { d }` -/
def cond : List (E × List St) → List St → St
  | [], d => iff (.litBool true) d []
  | [(q, b)], d => iff q b d
  | (q, b) :: rest, d => iff q b [cond rest d]

def buf (n : String) (i : E) : E := .index (v n) i
def H := buf "H"
def W := buf "W"
def R := buf "R"
def S := buf "S"
def C := buf "C"
def EV := buf "EV"
def K := buf "K"
def KV := buf "KV"
def MP := buf "MP"
def OC := buf "OC"
def B := buf "B"
def RS := buf "RS"
def CP := buf "CP"
def TR := buf "TR"
def ok0 : E := R 1 =? 0

-- term tags, stream kinds, goals, constants, arithmetic (vkr.h)
def TV : E := 1
def TI : E := 2
def TF : E := 3
def TB : E := 4
def TS : E := 5
def TN : E := 6
def TP : E := 7
def sNIL : E := 1
def sCONS : E := 2
def sIMM : E := 3
def sMPLUS : E := 4
def sBIND : E := 5
def sCALL : E := 6
def sWAIT : E := 7
def sREUSE : E := 8
def sMASTER : E := 9
def fMPLUSB : E := 20
def ROOT : E := 8
def NILT : E := 16
def SNIL : E := 24
def JUNK : E := 64

structure P where
  name : String
  ty : SlangType := I
  io : Bool := false
def p (n : String) : P := { name := n }
def pio (n : String) : P := { name := n, io := true }
def fnT (ty : SlangType) (name : String) (ps : List P) (body : List St) : SlangFunctionDecl :=
  { retType := ty, name
    params := ps.map fun q => { name := q.name, type := q.ty, qualifier := if q.io then .qInOut else .qIn }
    body }
def fn := fnT I
def fnv := fnT (.named "void")
def die (code : E) : St := run (c "die" [code])

def dieF := fnv "die" [p "code"] [when ok0 [R 1 ≔ v "code"]]
def allocF :=
  let t := v "t"; let n := v "n"
  fn "alloc" [p "n"] [int "t" (R 0), when (t + n >? R 15) [die 1, ret JUNK], R 0 ≔ t + n, ret t]
def mkF :=
  let t := v "t"
  fn "mk" [p "tag"] [int "t" (c "alloc" [4]), H t ≔ v "tag", H (t + 1) ≔ 0, ret t]
def ld64F := fnT I64 "ld64" [p "a"]
  [ret (c "int64_t" [.bin "|" (c "uint64_t" [c "uint" [H (v "a")]]) (.bin "<<" (c "uint64_t" [c "uint" [H (v "a" + 1)]]) 32)])]
def st64F := fnv "st64" [p "a", { name := "x", ty := I64 }]
  [H (v "a") ≔ c "int" [c "uint" [c "uint64_t" [v "x"]]],
   H (v "a" + 1) ≔ c "int" [c "uint" [.bin ">>" (c "uint64_t" [v "x"]) 32]]]
def ldfF := fnT F64 "ldf" [p "a"] [ret (c "asdouble" [c "uint" [H (v "a")], c "uint" [H (v "a" + 1)]])]
def stfF := fnv "stf" [p "a", { name := "x", ty := F64 }]
  [.declare (.scalar .uint) "lo" none, .declare (.scalar .uint) "hi" none,
   run (c "asuint" [v "x", v "lo", v "hi"]), H (v "a") ≔ c "int" [v "lo"], H (v "a" + 1) ≔ c "int" [v "hi"]]

/-- Make version `v0` the root: reverse the diffs from it to the current root, nearest the root first. -/
def rerootF :=
  let sp := v "sp"; let x := v "x"; let d := v "d"; let r := v "r"; let i := v "i"; let old := v "old"
  fnv "reroot" [p "v0"] [
    when (H (v "v0") =? 1) [retv],
    int "sp" 0, int "x" (v "v0"),
    loop (H x =? 2 &&? ok0) [when (sp >? R 23 - 1) [die 1, retv], RS sp ≔ x, sp ≔ sp + 1, x ≔ H (x + 3)],
    loop (sp >? 0 &&? ok0) [
      sp ≔ sp - 1, int "d" (RS sp), int "r" (H (d + 3)), int "i" (H (d + 1)),
      int "old" (B i), B i ≔ H (d + 2),
      H r ≔ 2, H (r + 1) ≔ i, H (r + 2) ≔ old, H (r + 3) ≔ d, H d ≔ 1]]
/-- Follows bindings until an unbound variable or a non-variable: one read per binding, in the root. Version 0
    is the empty substitution (copy_term's templates, whose variables are never bound). -/
def walkF :=
  let t := v "t"; let b := v "b"; let id := v "id"
  fn "walk" [p "t0", p "s"] [
    when (v "s" !=? 0) [run (c "reroot" [v "s"])],
    int "t" (v "t0"),
    loop (H t =? TV &&? ok0) [
      when (v "s" =? 0 &&? R 24 =? 0) [ret t],
      int "id" (H (t + 1)),
      when (id <? 0 ||? id >? R 22 - 1) [ret t],
      int "b" (B id),
      when (b =? 0) [ret t],
      t ≔ b],
    ret t]
/-- Version `s` with variable `x` bound to `t`: the new version is the root, and `s` becomes a diff to it. -/
def extF :=
  let n := v "n"; let s := v "s"; let x := v "x"
  fn "ext" [p "s", p "x", p "t"] [
    when (x <? 0 ||? x >? R 22 - 1) [die 1, ret s],
    when (R 24 =? 1) [
      when (R 29 >? R 33 - 1) [die 1, ret s],
      B x ≔ v "t", TR (R 29) ≔ x, R 29 ≔ R 29 + 1, ret s],
    run (c "reroot" [s]),
    int "n" (c "alloc" [4]), H n ≔ 1, H (n + 1) ≔ 0, H (n + 2) ≔ 0, H (n + 3) ≔ 0,
    int "old" (B x), B x ≔ v "t",
    H s ≔ 2, H (s + 1) ≔ x, H (s + 2) ≔ v "old", H (s + 3) ≔ n,
    ret n]

/-- Whether the variable `vid` occurs in `t0` under `s`: the occurs check, so every term stays a finite tree. -/
def occursF :=
  let sp := v "sp"; let t := v "t"
  fn "occurs" [p "vid", p "t0", p "s"] [
    int "sp" 1, OC 0 ≔ v "t0",
    loop (sp >? 0 &&? ok0) [
      sp ≔ sp - 1, int "t" (c "walk" [OC sp, v "s"]),
      cond [
        (H t =? TV, [when (H (t + 1) =? v "vid") [ret 1]]),
        (H t =? TP, [when (sp + 2 >? R 21) [die 1, ret 1], OC sp ≔ H (t + 3), OC (sp + 1) ≔ H (t + 2), sp ≔ sp + 2])] []],
    ret 0]

/-- microKanren's unify with the occurs check: binds the walked variable side, a pair's first before its rest; on
    failure the caller keeps its old substitution, so nothing is undone. -/
def unifyF :=
  let sp := v "sp"; let u := v "u"; let w := v "w"; let tu := v "tu"; let tw := v "tw"; let s := v "s"
  fn "unify" [p "u0", p "v0", pio "s"] [
    int "sp" 1, S 0 ≔ v "u0", S 1 ≔ v "v0",
    loop (sp >? 0 &&? ok0) [
      sp ≔ sp - 1,
      int "u" (c "walk" [S (2 * sp), s]), int "w" (c "walk" [S (2 * sp + 1), s]),
      int "tu" (H u), int "tw" (H w),
      cond [
        ((tu =? TV &&? tw =? TV) &&? H (u + 1) =? H (w + 1), []),
        (tu =? TV, [when (tw =? TP &&? c "occurs" [H (u + 1), w, s] =? 1) [ret 0], s ≔ c "ext" [s, H (u + 1), w]]),
        (tw =? TV, [when (tu =? TP &&? c "occurs" [H (w + 1), u, s] =? 1) [ret 0], s ≔ c "ext" [s, H (w + 1), u]]),
        (tu !=? tw, [ret 0]),
        (tu =? TI ||? tu =? TF, [when (H (u + 2) !=? H (w + 2) ||? H (u + 3) !=? H (w + 3)) [ret 0]]),
        (tu =? TB ||? tu =? TS, [when (H (u + 1) !=? H (w + 1)) [ret 0]]),
        (tu =? TP, [
          when (2 * sp + 4 >? R 16) [die 1, ret 0],
          iff (band (R 14) 2 =? 0)
            [S (2 * sp) ≔ H (u + 3), S (2 * sp + 1) ≔ H (w + 3), S (2 * sp + 2) ≔ H (u + 2), S (2 * sp + 3) ≔ H (w + 2)]
            [S (2 * sp) ≔ H (u + 2), S (2 * sp + 1) ≔ H (w + 2), S (2 * sp + 2) ≔ H (u + 3), S (2 * sp + 3) ≔ H (w + 3)],
          sp ≔ sp + 2])] []],
    ret 1]

def konstF :=
  let k := v "k"; let t := v "t"; let kind := v "kind"
  fn "konst_new" [p "i"] [
    int "k" (5 + 3 * W 1 + 3 * v "i"), int "kind" (W k), int "t" 0,
    cond [
      (kind =? 1, [t ≔ c "mk" [TI], H (t + 2) ≔ W (k + 1), H (t + 3) ≔ W (k + 2)]),
      (kind =? 2, [t ≔ c "mk" [TF], H (t + 2) ≔ W (k + 1), H (t + 3) ≔ W (k + 2)]),
      (kind =? 3, [t ≔ c "mk" [TB], H (t + 1) ≔ tern (W (k + 1) !=? 0) 1 0])]
      [t ≔ c "mk" [TS], H (t + 1) ≔ W (k + 1)],
    ret t]

/-- Constant `i`'s term: built once, at init, and shared (terms are immutable). -/
def konstSharedF := fn "konst" [p "i"] [ret (H (R 34 + v "i"))]

/-- A term template instantiated in a frame; `pc` advances past it. Holes are heap addresses still to fill. -/
def instF :=
  let sp := v "sp"; let pc := v "pc"; let k := v "k"; let t := v "t"; let hole := v "hole"
  fn "inst" [pio "pc", p "frame"] [
    int "sp" 1, S 0 ≔ ROOT,
    loop (sp >? 0 &&? ok0) [
      sp ≔ sp - 1, int "hole" (S sp), int "k" (W pc), pc ≔ pc + 1, int "t" NILT,
      cond [
        (k =? 1, [t ≔ H (v "frame" + W pc), pc ≔ pc + 1]),
        (k =? 2, [t ≔ c "konst" [W pc], pc ≔ pc + 1]),
        (k =? 4, [t ≔ NILT])]
        [when (sp + 2 >? R 16) [die 1, ret NILT],
         t ≔ c "mk" [TP], S sp ≔ t + 3, S (sp + 1) ≔ t + 2, sp ≔ sp + 2],
      H hole ≔ t],
    ret (H ROOT)]
def skipTermF :=
  let n := v "pending"; let pc := v "pc"; let k := v "k"
  fnv "skip_term" [pio "pc"] [
    int "pending" 1,
    loop (n >? 0) [
      n ≔ n - 1, int "k" (W pc), pc ≔ pc + 1,
      cond [(k =? 1 ||? k =? 2, [pc ≔ pc + 1]), (k =? 3, [n ≔ n + 2])] []]]
def skipGoalF :=
  let n := v "pending"; let pc := v "pc"; let op := v "op"; let m := v "m"
  let sk : St := run (c "skip_term" [pc])
  fn "skip_goal" [p "pc0"] [
    int "pc" (v "pc0"), int "pending" 1,
    loop (n >? 0 &&? ok0) [
      n ≔ n - 1, int "op" (W pc), pc ≔ pc + 1,
      cond [
        (op =? 1 ||? op =? 2, []),
        (op =? 3 ||? op =? 4, [sk, sk]),
        (op =? 5 ||? op =? 6, [pc ≔ pc + 1 + W pc, n ≔ n + 1]),
        (op =? 7 ||? op =? 9, [pc ≔ pc + 1, int "m" (W pc), pc ≔ pc + 1, loop (m >? 0) [m ≔ m - 1, sk]]),
        (op =? 8, [pc ≔ pc + 1, sk, sk, sk]),
        (op =? 10 ||? op =? 11, [pc ≔ pc + 1, sk])]
        [die 3, ret pc]],
    ret pc]

-- streams
/-- A stream node's words by kind: its last field used (a bind packs its goal and frame at 1 and 3), and a cons is 4 because `whnf` turns a cons into an mplus in
    place. Masters and reuse nodes are copies of a node (`clone`), so they take their source's size. -/
def sszF :=
  let k := v "k"
  fn "ssz" [p "k"] [ret (tern (k =? sWAIT) 10 (tern (k =? sREUSE) 8 (tern (k =? sMASTER) 7
    (tern (k =? sCALL) 6 (tern (k =? sIMM) 3 4)))))]
def snF :=
  let s := v "s"; let i := v "i"
  fn "sn" [p "kind"] [int "z" (c "ssz" [v "kind"]), int "s" (c "alloc" [v "z"]), int "i" 0,
    loop (i <? v "z") [H (s + i) ≔ 0, i ≔ i + 1], H s ≔ v "kind", ret s]
/-- A copy of a stream node, its own size. -/
def cloneF :=
  fn "clone" [p "src"] [int "z" (c "ssz" [H (v "src")]), int "s" (c "alloc" [v "z"]), run (c "cp" [v "s", v "src", v "z"]),
    ret (v "s")]
def cpF :=
  let i := v "i"
  fnv "cp" [p "d", p "src", p "n"] [int "i" 0, loop (i <? v "n") [H (v "d" + i) ≔ H (v "src" + i), i ≔ i + 1]]
def unitF := fn "unit" [p "st"] [int "s" (c "sn" [sCONS]), H (v "s" + 1) ≔ v "st", H (v "s" + 2) ≔ SNIL, ret (v "s")]
def mplusF := fn "mplus" [p "a", p "b"] [int "s" (c "sn" [sMPLUS]), H (v "s" + 2) ≔ v "a", H (v "s" + 3) ≔ v "b", ret (v "s")]
def bindF := fn "bind" [p "a", p "g", p "f"]
  [int "s" (c "sn" [sBIND]), H (v "s" + 2) ≔ v "a", H (v "s" + 1) ≔ v "g", H (v "s" + 3) ≔ v "f", ret (v "s")]
def immF := fn "imm" [p "a"] [int "s" (c "sn" [sIMM]), H (v "s" + 2) ≔ v "a", ret (v "s")]
def dupStateF := fn "dup_state" [p "st"] [int "n" (c "alloc" [4]), run (c "cp" [v "n", v "st", 4]), ret (v "n")]
def withSubF := fn "with_sub" [p "st", p "sub"] [int "n" (c "dup_state" [v "st"]), H (v "n") ≔ v "sub", ret (v "n")]

-- variant keys: a term's canonical words, variables numbered by first appearance
def kputF := fnv "kput" [p "x"] [when (R 4 >? R 19 - 1) [die 1, retv], K (R 4) ≔ v "x", R 4 ≔ R 4 + 1]
def keyTermF :=
  let sp := v "sp"; let t := v "t"; let tag := v "tag"; let i := v "i"
  let put (e : E) : St := run (c "kput" [e])
  fnv "key_term" [p "t0", p "s"] [
    int "sp" 1, S 0 ≔ v "t0",
    loop (sp >? 0 &&? ok0) [
      sp ≔ sp - 1, int "t" (c "walk" [S sp, v "s"]), int "tag" (H t), put tag,
      cond [
        (tag =? TV, [
          int "i" 0,
          loop ((i <? R 5 &&? i <? 1024) &&? KV i !=? t) [i ≔ i + 1],
          when (i =? R 5) [when (i <? 1024) [KV i ≔ t], R 5 ≔ R 5 + 1],
          put i]),
        (tag =? TI ||? tag =? TF, [put (H (t + 2)), put (H (t + 3))]),
        (tag =? TB ||? tag =? TS, [put (H (t + 1))]),
        (tag =? TP, [when (sp + 2 >? R 16) [die 1, retv], S sp ≔ H (t + 3), S (sp + 1) ≔ H (t + 2), sp ≔ sp + 2])] []]]
def keyArgsF :=
  let i := v "i"
  fnv "key_args" [p "args", p "n", p "s"] [
    R 4 ≔ 0, R 5 ≔ 0, int "i" 0,
    loop (i <? v "n") [run (c "key_term" [H (v "args" + i), v "s"]), i ≔ i + 1],
    when (R 5 >? 1024) [die 5]]
def keyEqF :=
  let i := v "i"
  fn "key_eq" [p "k", p "len"] [
    when (v "len" !=? R 4) [ret 0], int "i" 0,
    loop (i <? v "len") [when (H (v "k" + i) !=? K i) [ret 0], i ≔ i + 1], ret 1]
/-- Whether table `e`'s answer `i` is the answer whose key is in `K` (length `R 4`), read from the stored terms in
    the order `key_term` writes: a stored answer is `copy_term`'s copy, in the same order, so its variables are slots
    numbered by first occurrence, which is the number the key gives a variable. No key is kept per answer. -/
def answerEqF :=
  let sp := v "sp"; let t := v "t"; let tag := v "tag"; let j := v "j"; let kk := v "kk"; let n := v "n"
  let want (x : E) : List St := [when (j >=? R 4) [ret 0], when (K j !=? x) [ret 0], j ≔ j + 1]
  fn "answer_eq" [p "e", p "i"] [
    int "n" (H (v "e" + 1)), int "sp" 0, int "j" 0, int "kk" (n - 1),
    loop (kk >=? 0) [
      when (sp + 1 >? R 16) [die 1, ret 0], S sp ≔ H (H (v "e" + 4) + v "i" * n + kk), sp ≔ sp + 1, kk ≔ kk - 1],
    loop (sp >? 0 &&? ok0) ([sp ≔ sp - 1, int "t" (S sp), int "tag" (H t)] ++ want tag ++ [
      cond [
        (tag =? TV, want (band (H (t + 1)) 2147483647)),
        (tag =? TI ||? tag =? TF, want (H (t + 2)) ++ want (H (t + 3))),
        (tag =? TB ||? tag =? TS, want (H (t + 1))),
        (tag =? TP, [when (sp + 2 >? R 16) [die 1, ret 0], S sp ≔ H (t + 3), S (sp + 1) ≔ H (t + 2), sp ≔ sp + 2])] []]),
    ret (tern (j =? R 4) 1 0)]
def keyCopyF :=
  let i := v "i"; let k := v "k"
  fn "key_copy" [] [int "k" (c "alloc" [R 4 + 1]), int "i" 0, loop (i <? R 4 &&? ok0) [H (k + i) ≔ K i, i ≔ i + 1], ret k]

/-- Whether a term has no variable anywhere in its structure (bindings are not followed), 1 or 2; a pair memoizes it
    in its spare word `t + 1` (0 until known). A post-order over the stack `S` from `base`: a pair is pushed at most
    twice, and a decided pair is not entered again, so the work is a pair's once over the run. -/
def groundF :=
  let sp := v "sp"; let t := v "t"; let a := v "a"; let b := v "b"
  let leaf (x : E) : E := tern (H x =? TP) (H (x + 1)) (tern (H x =? TV) 2 1)
  fn "ground" [p "t0", p "base"] [
    when (H (v "t0") !=? TP) [ret (tern (H (v "t0") =? TV) 2 1)],
    when (H (v "t0" + 1) !=? 0) [ret (H (v "t0" + 1))],
    int "sp" (v "base"), S sp ≔ v "t0", sp ≔ sp + 1,
    loop (sp >? v "base" &&? ok0) [
      int "t" (S (sp - 1)), int "a" (leaf (H (t + 2))), int "b" (leaf (H (t + 3))),
      iff (a =? 2 ||? b =? 2) [H (t + 1) ≔ 2, sp ≔ sp - 1]
        [iff (a =? 1 &&? b =? 1) [H (t + 1) ≔ 1, sp ≔ sp - 1]
          [when (sp + 2 >? R 16) [die 1, ret 2],
           when (a =? 0) [S sp ≔ H (t + 2), sp ≔ sp + 1],
           when (b =? 0) [S sp ≔ H (t + 3), sp ≔ sp + 1]]]],
    ret (H (v "t0" + 1))]

/-- A term copied with its unbound variables replaced: by template slots (id `slot | 1<<31`) to store, or by fresh
    variables of `st` to reuse. The map `MP` (size `R6`) is kept across the arguments of one answer. -/
def copyTermF :=
  let sp := v "sp"; let t := v "t"; let r := v "r"; let i := v "i"; let found := v "found"; let nv := v "nv"
  let pp := v "pp"; let st := v "st"
  fn "copy_term" [p "t0", p "s", p "st", p "store"] [
    int "sp" 1, S 0 ≔ ROOT, S 1 ≔ v "t0",
    loop (sp >? 0 &&? ok0) [
      sp ≔ sp - 1, int "hole" (S (2 * sp)), int "t" (c "walk" [S (2 * sp + 1), v "s"]), int "r" t,
      cond [
        (H t =? TV, [
          int "i" 0, int "found" 0,
          loop (i <? R 6 &&? found =? 0) [when (MP (2 * i) =? t) [r ≔ MP (2 * i + 1), found ≔ 1], i ≔ i + 1],
          when (found =? 0) [
            when (2 * R 6 + 2 >? R 20) [die 1, ret NILT],
            int "nv" (c "mk" [TV]),
            iff (v "store" !=? 0) [H (nv + 1) ≔ c "int" [.bin "|" (c "uint" [R 6]) (v "2147483648u")]]
              [H (nv + 1) ≔ H (st + 1), H (st + 1) ≔ H (st + 1) + 1],
            MP (2 * R 6) ≔ t, MP (2 * R 6 + 1) ≔ nv, R 6 ≔ R 6 + 1, r ≔ nv]]),
        -- a term with no variable in its structure is shared, not copied: terms are not changed once built
        (H t =? TP &&? c "ground" [t, 2 * sp + 4] =? 1, []),
        (H t =? TP, [
          when (2 * sp + 4 >? R 16) [die 1, ret NILT],
          int "pp" (c "mk" [TP]), r ≔ pp,
          S (2 * sp) ≔ pp + 3, S (2 * sp + 1) ≔ H (t + 3), S (2 * sp + 2) ≔ pp + 2, S (2 * sp + 3) ≔ H (t + 2),
          sp ≔ sp + 2])] [],
      H (v "hole") ≔ r],
    ret (H ROOT)]
/-- The call trie: a table is found by its key's words `[rel, length, key...]`, a trie level a word. A trie node is
    `[entry, map]`; a map is an array-mapped trie on the word's bits, 5 bits a level for 7 levels, each node
    `[bitmap, child...]` with a child a set bit, found by counting the bits below it: no hashing. A child at the
    last level is a trie node, or `-e` for a leaf: the table `e`, whose key copy holds the words below it, so a key
    costs nodes only where it shares words with another (lazy expansion). A lookup reads each word of the key once,
    whatever the number of tables. Tables only grow until the heap is reset, so nodes grow in place. The root is
    `R 35`, cleared when the tables (`R 3`) are. -/
def amtIdx (w l : E) : E := c "int" [band (.bin ">>" (c "uint" [w]) (c "uint" [5 * l])) (v "31u")]
def amtBelow (bm ix : E) : E :=
  c "int" [c "countbits" [band (c "uint" [bm]) (.bin "-" (.bin "<<" (v "1u") (c "uint" [ix])) (v "1u"))]]
def amtHas (bm ix : E) : E := band (.bin ">>" (c "uint" [bm]) (c "uint" [ix])) (v "1u") !=? v "0u"
def amtLacks (bm ix : E) : E := band (.bin ">>" (c "uint" [bm]) (c "uint" [ix])) (v "1u") =? v "0u"
/-- Word `j` of the key in `K` of relation `rel`, and of table `e`'s key. -/
def qwordF := fn "qword" [p "rel", p "j"] [
  when (v "j" =? 0) [ret (v "rel")], when (v "j" =? 1) [ret (R 4)], ret (K (v "j" - 2))]
def ewordF := fn "eword" [p "e", p "j"] [
  when (v "j" =? 0) [ret (H (v "e"))], when (v "j" =? 1) [ret (H (v "e" + 3))], ret (H (H (v "e" + 2) + v "j" - 2))]
/-- The child of trie node `t` for word `w`: a trie node, `-e` a leaf, or 0. -/
def trieGetF :=
  let a := v "a"; let l := v "l"; let ix := v "ix"; let bm := v "bm"
  fn "trie_get" [p "t", p "w"] [
    int "a" (H (v "t" + 1)), int "l" 0,
    loop (l <? 7 &&? a !=? 0) [
      int "ix" (amtIdx (v "w") l), int "bm" (H a),
      when (amtLacks bm ix) [ret 0],
      a ≔ H (a + 1 + amtBelow bm ix), l ≔ l + 1],
    ret a]
/-- The address of trie node `t`'s child slot for word `w`, its map grown to have one (the slot then holds 0). -/
def trieSlotF :=
  let slot := v "slot"; let a := v "a"; let l := v "l"; let ix := v "ix"; let bm := v "bm"; let pos := v "pos"
  let n := v "n"; let na := v "na"; let i := v "i"
  fn "trie_slot" [p "t", p "w"] [
    int "slot" (v "t" + 1), int "l" 0,
    loop (l <? 7 &&? ok0) [
      int "a" (H slot), int "ix" (amtIdx (v "w") l), int "bm" (tern (a =? 0) 0 (H a)), int "pos" (amtBelow bm ix),
      iff (a !=? 0 &&? amtHas bm ix) [slot ≔ a + 1 + pos] [
        int "n" (c "int" [c "countbits" [c "uint" [bm]]]), int "na" (c "alloc" [n + 2]),
        H na ≔ c "int" [.bin "|" (c "uint" [bm]) (.bin "<<" (v "1u") (c "uint" [ix]))],
        int "i" 0, loop (i <? pos &&? ok0) [H (na + 1 + i) ≔ H (a + 1 + i), i ≔ i + 1],
        H (na + 1 + pos) ≔ 0,
        loop (i <? n &&? ok0) [H (na + 2 + i) ≔ H (a + 1 + i), i ≔ i + 1],
        H slot ≔ na, slot ≔ na + 1 + pos],
      l ≔ l + 1],
    ret slot]
def trieNodeNewF := fn "trie_node" [] [int "t" (c "alloc" [2]), H (v "t") ≔ 0, H (v "t" + 1) ≔ 0, ret (v "t")]
/-- The table of the key in `K` (length `R 4`) of relation `rel`, or 0. -/
def keyNodeF :=
  let t := v "t"; let j := v "j"
  fn "key_node" [p "rel"] [
    when (R 35 =? 0) [ret 0],
    int "t" (R 35), int "j" 0,
    loop (t >? 0 &&? j <? R 4 + 2) [t ≔ c "trie_get" [t, c "qword" [v "rel", j]], j ≔ j + 1],
    when (t >? 0 ||? t =? 0) [ret 0],
    int "e" (0 - t),
    iff (H (v "e") =? v "rel" &&? c "key_eq" [H (v "e" + 2), H (v "e" + 3)] =? 1) [ret (v "e")] [ret 0]]
/-- Table `e`, whose key is the one in `K` of relation `rel` and in no table yet, put in the trie. -/
def keyPutF :=
  let t := v "t"; let j := v "j"; let slot := v "slot"; let ch := v "ch"; let f := v "f"; let wq := v "wq"
  let wf := v "wf"; let go := v "go"
  fnv "key_put" [p "rel", p "e"] [
    when (R 35 =? 0) [R 35 ≔ c "trie_node" []],
    int "t" (R 35), int "j" 0, int "go" 1,
    loop (go =? 1 &&? ok0) [
      int "slot" (c "trie_slot" [t, c "qword" [v "rel", j]]), int "ch" (H slot),
      cond [
        (ch =? 0, [H slot ≔ 0 - v "e", go ≔ 0]),
        (ch >? 0, [t ≔ ch, j ≔ j + 1])]
        -- a leaf with another key: expand the words both keys share, then a leaf for each where they differ
        [int "f" (0 - ch), j ≔ j + 1, int "nt" (c "trie_node" []), H slot ≔ v "nt", t ≔ v "nt",
         loop (go =? 1 &&? ok0) [
           int "wq" (c "qword" [v "rel", j]), int "wf" (c "eword" [f, j]),
           iff (wq =? wf) [
             int "s2" (c "trie_slot" [t, wq]), int "n2" (c "trie_node" []), H (v "s2") ≔ v "n2", t ≔ v "n2", j ≔ j + 1]
             [int "s1" (c "trie_slot" [t, wf]), H (v "s1") ≔ 0 - f,
              int "s3" (c "trie_slot" [t, wq]), H (v "s3") ≔ 0 - v "e", go ≔ 0]]]],
    retv]
def tableFindF :=
  fn "table_find" [p "rel", p "args", p "n", p "s"] [
    run (c "key_args" [v "args", v "n", v "s"]),
    when (R 3 =? 0) [R 35 ≔ 0],
    ret (c "key_node" [v "rel"])]

-- waiting streams: consumers suspended on a table until it grows
def wait1F :=
  let w := v "w"; let a := v "arr"; let x := v "x"
  fn "wait1" [p "e", p "seen", p "f"] [
    int "w" (c "sn" [sWAIT]), int "arr" (c "alloc" [1]), H (w + 8) ≔ a, H (w + 9) ≔ 1,
    int "x" (c "alloc" [3]), H x ≔ v "e", H (x + 1) ≔ v "seen", H (x + 2) ≔ v "f", H a ≔ x, ret w]
/-- A ready consumer resumes; the rest keep waiting behind it. 0 when none is ready. -/
def waitResumeF :=
  let w := v "w"; let i := v "i"; let j := v "j"; let nw := v "nw"; let arr := v "arr"; let x := v "x"
  let rest := v "rest"; let ra := v "ra"; let cnt := v "cnt"
  fn "wait_resume" [p "w"] [
    int "nw" (H (w + 9)), int "arr" (H (w + 8)), int "i" 0,
    loop (i <? nw) [
      int "x" (H (arr + i)),
      when (H (H x + 7) !=? H (x + 1)) [
        when (nw =? 1) [ret (H (x + 2))],
        int "rest" (c "sn" [sWAIT]), int "ra" (c "alloc" [nw]), H (rest + 8) ≔ ra, int "cnt" 0, int "j" 0,
        loop (j <? nw &&? ok0) [when (j !=? i) [H (ra + cnt) ≔ H (arr + j), cnt ≔ cnt + 1], j ≔ j + 1],
        H (rest + 9) ≔ cnt, ret (c "mplus" [H (x + 2), rest])],
      i ≔ i + 1],
    ret 0]
def waitMergeF :=
  let w := v "w"; let i := v "i"; let arr := v "arr"; let na := v "na"; let nb := v "nb"
  fn "wait_merge" [p "a", p "b"] [
    int "w" (c "sn" [sWAIT]), int "na" (H (v "a" + 9)), int "nb" (H (v "b" + 9)),
    int "arr" (c "alloc" [na + nb]), H (w + 8) ≔ arr, H (w + 9) ≔ na + nb, int "i" 0,
    loop (i <? na &&? ok0) [H (arr + i) ≔ H (H (v "a" + 8) + i), i ≔ i + 1], i ≔ 0,
    loop (i <? nb &&? ok0) [H (arr + na + i) ≔ H (H (v "b" + 8) + i), i ≔ i + 1],
    ret w]
/-- Each suspended consumer of `w`, wrapped in a stream of `kind` (bind or master) over its own. -/
def waitMapF :=
  let r := v "r"; let i := v "i"; let arr := v "arr"; let nw := v "nw"; let x := v "x"; let f := v "f"
  fn "wait_map" [p "w", p "kind", p "goal", p "frame", p "entry"] [
    int "r" (c "sn" [sWAIT]), int "nw" (H (v "w" + 9)), int "arr" (c "alloc" [nw]),
    H (r + 8) ≔ arr, H (r + 9) ≔ nw, int "i" 0,
    loop (i <? nw &&? ok0) [
      int "x" (c "alloc" [3]), run (c "cp" [x, H (H (v "w" + 8) + i), 3]),
      -- a bind is [kind, goal, stream, frame]; a master keeps its goal, frame (args) and entry at 4, 5 and 6
      int "f" (c "sn" [v "kind"]), H (f + 2) ≔ H (x + 2),
      iff (v "kind" =? sBIND) [H (f + 1) ≔ v "goal", H (f + 3) ≔ v "frame"]
        [H (f + 4) ≔ v "goal", H (f + 5) ≔ v "frame", H (f + 6) ≔ v "entry"],
      H (x + 2) ≔ f, H (arr + i) ≔ x, i ≔ i + 1],
    ret r]

/-- KHR arithmetic on two walked terms `x`, `y`: the result term, or 0 when it does not apply (an operand not a
    number, mixed types, float division). aop 8 to 12 are KHR's bitwise operations, `and`, `or`, `xor`, `lsl` and
    `asr`, on ints (32-bit two's complement; a shift takes its amount's low 5 bits, `asr` keeps the sign), and the
    first three on booleans as logic; they do not apply to floats. -/
def arithF :=
  let x := v "x"; let y := v "y"; let tx := v "tx"; let ty := v "ty"; let r := v "r"; let aop := v "aop"
  let a := v "a"; let b := v "b"; let q := v "q"
  fn "arith" [p "aop", p "x", p "y"] [
    int "tx" (H x), int "ty" (H y), int "r" 0,
      when ((tx =? TB &&? ty =? TB) &&? (aop =? 8 ||? (aop =? 9 ||? aop =? 10))) [
        r ≔ c "mk" [TB], int "p" (H (x + 1)), int "q" (H (y + 1)),
        cond [(aop =? 8, [H (r + 1) ≔ tern (v "p" !=? 0 &&? v "q" !=? 0) 1 0]),
              (aop =? 9, [H (r + 1) ≔ tern (v "p" !=? 0 ||? v "q" !=? 0) 1 0])]
          [H (r + 1) ≔ tern ((v "p" !=? 0) !=? (v "q" !=? 0)) 1 0]],
      when (tx =? TF &&? aop >? 7) [ret 0],
      when ((tx =? TI ||? tx =? TF) &&? tx =? ty) [
        cond [
          (aop =? 4 ||? aop =? 5, [
            r ≔ c "mk" [TB],
            iff (tx =? TI)
              [.declare I64 "a" (some (c "ld64" [x + 2])), .declare I64 "b" (some (c "ld64" [y + 2])),
               H (r + 1) ≔ tern (aop =? 4) (tern (a <? b) 1 0) (tern (a <=? b) 1 0)]
              [.declare F64 "a" (some (c "ldf" [x + 2])), .declare F64 "b" (some (c "ldf" [y + 2])),
               H (r + 1) ≔ tern (aop =? 4) (tern (a <? b) 1 0) (tern (a <=? b) 1 0)]]),
          (tx =? TI, [
            -- KHR_interactivity's int: 32-bit two's complement, wrapping (unsigned arithmetic, since signed
            -- overflow is undefined in C++); division truncates, by zero gives 0, INT_MIN / -1 is INT_MIN
            r ≔ c "mk" [TI], int "a" (H (x + 2)), int "b" (H (y + 2)), int "q" 0,
            let u (e : E) : E := c "uint" [e]
            cond [
              (aop =? 1, [q ≔ c "int" [u a + u b]]), (aop =? 2, [q ≔ c "int" [u a - u b]]),
              (aop =? 3, [q ≔ c "int" [u a * u b]]),
              (aop =? 8, [q ≔ c "int" [band (u a) (u b)]]), (aop =? 9, [q ≔ c "int" [.bin "|" (u a) (u b)]]),
              (aop =? 10, [q ≔ c "int" [.bin "^" (u a) (u b)]]),
              (aop =? 11, [q ≔ c "int" [.bin "<<" (u a) (band (u b) (v "31u"))]]),
              (aop =? 12, [q ≔ .bin ">>" a (c "int" [band (u b) (v "31u")])]),
              (b =? 0, []),
              ((a =? v "(-2147483647 - 1)") &&? b =? v "(-1)", [when (aop =? 6) [q ≔ a]]),
              (aop =? 6, [q ≔ .bin "/" a b])]
              [q ≔ .bin "%" a b],
            H (r + 2) ≔ q, H (r + 3) ≔ tern (q <? 0) (v "(-1)") 0]),
          (aop =? 6 ||? aop =? 7, [])]
          [r ≔ c "mk" [TF],
           .declare F64 "a" (some (c "ldf" [x + 2])), .declare F64 "b" (some (c "ldf" [y + 2])),
           .declare F64 "q" (some (a * b)),
           when (aop =? 1) [q ≔ a + b], when (aop =? 2) [q ≔ a - b],
           run (c "stf" [r + 2, q])]],
    ret r]

/-- The goal at `pc0` in `frame` and `st`, to a stream. Conjunction and disjunction keep their pending halves on
    `EV`: [5, second goal] binds the first's stream, [6, second goal] then [7, first stream] build the mplus. -/
def evalF :=
  let sp := v "sp"; let pc := v "pc"; let mode := v "mode"; let res := v "res"; let op := v "op"; let st := v "st"
  let frame := v "frame"; let sub := v "sub"; let okv := v "ok"; let fk := v "fk"; let fv := v "fv"
  let x := v "x"; let y := v "y"; let z := v "z"; let tx := v "tx"; let ty := v "ty"; let r := v "r"
  let aop := v "aop"; let a := v "a"; let b := v "b"; let q := v "q"; let i := v "i"; let n := v "n"
  let l := v "l"; let terms := v "terms"; let ns := v "ns"; let bb := v "bb"; let tt := v "tt"
  let push (k e : E) : List St := [when (sp + 2 >? R 18) [die 1, ret SNIL], EV sp ≔ k, EV (sp + 1) ≔ e, sp ≔ sp + 2]
  let unitIf : List St := [iff (okv =? 1) [res ≔ c "unit" [c "with_sub" [st, sub]]] [res ≔ SNIL]]
  fn "eval" [p "pc0", p "frame", p "st"] [
    int "sp" 0, int "pc" (v "pc0"), int "mode" 0, int "res" SNIL,
    loop ok0 [
      iff (mode =? 0) [
        when (R 2 =? 0) [die 2, ret SNIL], R 2 ≔ R 2 - 1,
        int "op" (W pc), pc ≔ pc + 1, mode ≔ 1, res ≔ SNIL,
        cond [
          (op =? 1, [res ≔ c "unit" [st]]),
          (op =? 2, []),
          (op =? 3 ||? op =? 4, [
            int "x" (c "inst" [pc, frame]), int "y" (c "inst" [pc, frame]), int "sub" (H st),
            int "ok" (c "unify" [x, y, sub]),
            iff (op =? 3) unitIf [iff (okv =? 1) [res ≔ SNIL] [res ≔ c "unit" [st]]]]),
          (op =? 5 ||? op =? 6, push op (pc + 1 + W pc) ++ [pc ≔ pc + 1, mode ≔ 0]),
          (op =? 7, [
            int "r" (W pc), int "n" (W (pc + 1)), pc ≔ pc + 2, int "a" (c "alloc" [n + 1]), int "i" 0,
            loop (i <? n &&? ok0) [int "tt" (c "inst" [pc, frame]), H (a + i) ≔ tt, i ≔ i + 1],
            int "q" (c "sn" [sCALL]), H (q + 4) ≔ r, H (q + 5) ≔ a, H (q + 1) ≔ st, res ≔ c "imm" [q]]),
          (op =? 8, [
            int "aop" (W pc), pc ≔ pc + 1,
            int "x" (c "walk" [c "inst" [pc, frame], H st]), int "y" (c "walk" [c "inst" [pc, frame], H st]),
            int "z" (c "inst" [pc, frame]), int "r" (c "arith" [aop, x, y]),
            when (r !=? 0) ([int "sub" (H st), int "ok" (c "unify" [z, r, sub])] ++ unitIf)]),
          (op =? 9, [
            int "l" (c "alloc" [4]), H l ≔ W pc, H (l + 1) ≔ W (pc + 1), pc ≔ pc + 2, int "n" (H (l + 1)),
            int "terms" (c "alloc" [n + 1]), H (l + 2) ≔ terms, int "i" 0,
            loop (i <? n &&? ok0) [int "tt" (c "inst" [pc, frame]), H (terms + i) ≔ tt, i ≔ i + 1],
            H (l + 3) ≔ H (st + 3), int "ns" (c "dup_state" [st]), H (ns + 3) ≔ l, res ≔ c "unit" [ns]]),
          (op =? 10, [
            int "bb" (c "alloc" [3]), H bb ≔ W pc, pc ≔ pc + 1, int "tt" (c "inst" [pc, frame]),
            H (bb + 1) ≔ c "walk" [tt, H st], H (bb + 2) ≔ H (st + 2),
            int "ns" (c "dup_state" [st]), H (ns + 2) ≔ bb, res ≔ c "unit" [ns]]),
          (op =? 11, [
            int "i" (W pc), pc ≔ pc + 1, int "tt" (c "inst" [pc, frame]), int "bb" (H (st + 2)),
            loop (bb !=? 0 &&? H bb !=? i) [bb ≔ H (bb + 2)],
            int "x" NILT, when (bb !=? 0) [x ≔ H (bb + 1)],
            int "sub" (H st), int "ok" (c "unify" [tt, x, sub])] ++ unitIf)]
          [die 3, ret SNIL]]
        [when (sp =? 0) [ret res],
         sp ≔ sp - 2, int "fk" (EV sp), int "fv" (EV (sp + 1)),
         cond [
           (fk =? 5, [res ≔ c "bind" [res, fv, frame]]),
           (fk =? 6, [EV sp ≔ 7, EV (sp + 1) ≔ res, sp ≔ sp + 2, pc ≔ fv, mode ≔ 0])]
           [res ≔ c "mplus" [fv, res]]]],
    ret SNIL]

/-- A stream computed to NIL, CONS, IMM or WAIT. `C` holds [kind, node, saved] for each stream whose own
    stream is being computed first (mplus, its second half, bind, master). -/
def whnfF :=
  let sp := v "sp"; let cur := v "cur"; let mode := v "mode"; let res := v "res"; let k := v "k"
  let fk := v "fk"; let node := v "node"; let saved := v "saved"; let a := v "a"; let ak := v "ak"
  let r := v "r"; let cs := v "cs"; let b := v "b"; let bk := v "bk"; let g := v "g"; let f := v "f"
  let m := v "m"; let e := v "e"; let n := v "n"; let rest := v "rest"; let ast := v "ast"; let asub := v "asub"
  let cached := v "cached"; let i := v "i"; let cap := v "cap"; let nn := v "nn"; let na := v "na"
  let kk := v "kk"; let found := v "found"; let st := v "st"
  let sub := v "sub"; let okv := v "ok"; let nx := v "nx"; let rel := v "rel"; let base := v "base"
  let w0 := v "w0"; let np := v "np"; let ns := v "ns"; let body := v "body"; let args := v "args"
  let cst := v "cst"; let tv := v "tv"; let ct := v "ct"; let e2 := v "e2"
  let push (kind nd sv : E) : List St :=
    [when (sp + 3 >? R 17) [die 1, ret SNIL], C sp ≔ kind, C (sp + 1) ≔ nd, C (sp + 2) ≔ sv, sp ≔ sp + 3]
  let frameFill : List St := [
    int "f" (c "alloc" [ns + 1]), int "st" (c "dup_state" [cst]), int "i" 0,
    loop (i <? ns &&? ok0) [
      iff (i <? np) [H (f + i) ≔ H (args + i)]
        [int "tv" (c "mk" [TV]), H (tv + 1) ≔ H (st + 1), H (st + 1) ≔ H (st + 1) + 1, H (f + i) ≔ tv],
      i ≔ i + 1]]
  let entryMaster : List St := [
    int "rest" (c "clone" [node]), H (rest + 2) ≔ H (a + 2),
    int "e" (H (node + 6)), int "n" (H (e + 1)), int "ast" (H (a + 1)), int "asub" (H ast),
    run (c "key_args" [H (node + 5), n, asub]),
    int "cached" 0, int "i" 0,
    -- R14 bit 16 is planted (tests/run_tests.sh): no stored answer ever matches, so every answer is new
    loop (i <? H (e + 7) &&? cached =? 0) [when (band (R 14) 16 =? 0) [cached ≔ c "answer_eq" [e, i]], i ≔ i + 1],
    iff (cached =? 1) [cur ≔ rest, mode ≔ 0] [
      when (H (e + 7) =? H (e + 8)) [
        int "cap" (tern (H (e + 8) !=? 0) (H (e + 8) * 2) 8), int "nn" (tern (n !=? 0) n 1),
        int "na" (c "alloc" [cap * nn]),
        i ≔ 0, loop (i <? H (e + 7) * n &&? ok0) [H (na + i) ≔ H (H (e + 4) + i), i ≔ i + 1],
        H (e + 4) ≔ na, H (e + 8) ≔ cap],
      R 6 ≔ 0, i ≔ 0,
      loop (i <? n &&? ok0) [
        int "ct" (c "copy_term" [H (H (node + 5) + i), asub, ast, 1]), H (H (e + 4) + H (e + 7) * n + i) ≔ ct, i ≔ i + 1],
      H (e + 7) ≔ H (e + 7) + 1,
      int "cs" (c "sn" [sCONS]), H (cs + 1) ≔ ast, H (cs + 2) ≔ rest, res ≔ cs]]
  fn "whnf" [p "s0"] [
    int "sp" 0, int "cur" (v "s0"), int "mode" 0, int "res" SNIL,
    loop ok0 [
      iff (mode =? 0) [
        when (R 2 =? 0) [die 2, ret SNIL], R 2 ≔ R 2 - 1, int "k" (H cur),
        cond [
          ((k =? sNIL ||? k =? sCONS) ||? (k =? sIMM ||? k =? sWAIT), [res ≔ cur, mode ≔ 1]),
          ((k =? sMPLUS ||? k =? sBIND) ||? k =? sMASTER, push k cur 0 ++ [cur ≔ H (cur + 2)]),
          (k =? sREUSE, [
            -- the consumer's next cached answer, copied with fresh variables and unified with its arguments; as
            -- core.logic's reuse, it reads the answers cached when it starts, and later ones by resuming
            int "e" (H (cur + 6)), int "n" (H (e + 1)), int "found" 0,
            when (H (cur + 3) <? 0) [H (cur + 3) ≔ H (e + 7)],
            loop ((found =? 0 &&? H (cur + 7) <? H (cur + 3)) &&? ok0) [
              int "i" (H (cur + 7)), H (cur + 7) ≔ i + 1,
              int "st" (c "dup_state" [H (cur + 1)]), R 6 ≔ 0, int "sub" (H st), int "ok" 1, int "kk" 0,
              loop (kk <? n &&? okv =? 1) [
                int "ct" (c "copy_term" [H (H (e + 4) + i * n + kk), 0, st, 0]),
                okv ≔ c "unify" [H (H (cur + 5) + kk), ct, sub], kk ≔ kk + 1],
              when (okv =? 1) [
                H st ≔ sub, int "nx" (c "clone" [cur]),
                int "cs" (c "sn" [sCONS]), H (cs + 1) ≔ st, H (cs + 2) ≔ nx, res ≔ cs, mode ≔ 1, found ≔ 1]],
            when (found =? 0) [
              int "nx" (c "clone" [cur]), H (nx + 3) ≔ v "(-1)",
              res ≔ c "wait1" [e, H (cur + 3), nx], mode ≔ 1]]),
          (k =? sCALL, [
            int "rel" (H (cur + 4)), int "base" (5 + 3 * rel), int "w0" (W base),
            int "np" (band w0 2147483647), int "ns" (W (base + 1)), int "body" (W (base + 2)),
            int "args" (H (cur + 5)), int "cst" (H (cur + 1)),
            iff (w0 <? 0) [
              int "e" (c "table_find" [rel, args, np, H cst]),
              iff (e !=? 0) [
                int "r" (c "sn" [sREUSE]), H (r + 6) ≔ e, H (r + 7) ≔ 0, H (r + 5) ≔ args, H (r + 1) ≔ cst,
                H (r + 3) ≔ v "(-1)", cur ≔ r] ([
                int "e2" (c "alloc" [10]), H e2 ≔ rel, H (e2 + 1) ≔ np, int "kk" (c "key_copy" []), H (e2 + 2) ≔ kk,
                H (e2 + 3) ≔ R 4, H (e2 + 4) ≔ 0, H (e2 + 5) ≔ 0, H (e2 + 6) ≔ 0, H (e2 + 7) ≔ 0, H (e2 + 8) ≔ 0,
                H (e2 + 9) ≔ R 3, R 3 ≔ e2, run (c "key_put" [rel, e2])] ++ frameFill ++ [
                int "m" (c "sn" [sMASTER]), int "ct" (c "eval" [body, f, st]), H (m + 2) ≔ ct, H (m + 6) ≔ e2,
                H (m + 5) ≔ args, cur ≔ m])]
              (frameFill ++ [cur ≔ c "eval" [body, f, st]])])]
          [die 4, ret SNIL]]
        [when (sp =? 0) [ret res],
         sp ≔ sp - 3, int "fk" (C sp), int "node" (C (sp + 1)), int "saved" (C (sp + 2)), int "a" res, int "ak" (H a),
         cond [
           (fk =? sMPLUS, [cond [
             (ak =? sNIL, [cur ≔ H (node + 3), mode ≔ 0]),
             (ak =? sWAIT, [int "r" (c "wait_resume" [a]),
               iff (r !=? 0) [res ≔ c "imm" [c "mplus" [H (node + 3), r]]]
                 (push fMPLUSB node a ++ [cur ≔ H (node + 3), mode ≔ 0])]),
             -- in place (#38): node and a have no other owner once forced, so node becomes the new mplus and a
             -- the imm over it, instead of two new nodes and two dropped ones
             (ak =? sIMM, [int "x" (H (a + 2)), int "b" (H (node + 3)),
               iff (band (R 14) 1 =? 0) [H (node + 2) ≔ b, H (node + 3) ≔ v "x"] [H (node + 2) ≔ v "x", H (node + 3) ≔ b],
               H (a + 2) ≔ node, res ≔ a])]
             [H (node + 2) ≔ H (a + 2), H (a + 2) ≔ node, res ≔ a]]),
           (fk =? fMPLUSB, [cond [
             (ak =? sWAIT, [res ≔ c "wait_merge" [a, saved]]),
             (ak =? sNIL, [res ≔ saved]),
             -- in place, as for sMPLUS: node (the mplus whose left was the wait) and a are reused
             (ak =? sIMM, [H (node + 2) ≔ saved, H (node + 3) ≔ H (a + 2), H (a + 2) ≔ node, res ≔ a])]
             [H (node + 2) ≔ H (a + 2), H (node + 3) ≔ saved, H (a + 2) ≔ node, res ≔ a]]),
           (fk =? sBIND, [int "g" (H (node + 1)), int "f" (H (node + 3)), cond [
             (ak =? sNIL, [res ≔ SNIL]),
             (ak =? sIMM, [H (node + 2) ≔ H (a + 2), H (a + 2) ≔ node, res ≔ a]),
             (ak =? sWAIT, [int "r" (c "wait_resume" [a]),
               iff (r !=? 0) [res ≔ c "imm" [c "bind" [r, g, f]]] [res ≔ c "wait_map" [a, sBIND, g, f, 0]]])]
             -- a cons: node becomes bind(tail, g, f) and a the mplus of the head's goal stream and node
             [int "e" (c "eval" [g, f, H (a + 1)]), H (node + 2) ≔ H (a + 2),
              int "i" 0, loop (i <? 4) [H (a + i) ≔ 0, i ≔ i + 1], H a ≔ sMPLUS, H (a + 2) ≔ e, H (a + 3) ≔ node,
              cur ≔ a, mode ≔ 0]])]
           [cond [
             (ak =? sNIL, [res ≔ SNIL]),
             (ak =? sIMM, [int "m" (c "clone" [node]), H (m + 2) ≔ H (a + 2), res ≔ c "imm" [m]]),
             (ak =? sWAIT, [int "r" (c "wait_resume" [a]),
               iff (r !=? 0) [int "m" (c "clone" [node]), H (m + 2) ≔ r, res ≔ c "imm" [m]]
                 [res ≔ c "wait_map" [a, sMASTER, 0, H (node + 5), H (node + 6)]]])]
             entryMaster]]],
    ret SNIL]


/-- A goal stack node: [pc, frame, next]. -/
def pushF := fn "push" [p "pc", p "fr", p "next"]
  [int "n" (c "alloc" [3]), H (v "n") ≔ v "pc", H (v "n" + 1) ≔ v "fr", H (v "n" + 2) ≔ v "next", ret (v "n")]

/-- Depth-first mode: whether the goal at `pc0` in `fr` can succeed, read from its leading guards: 0 when every
    path through it meets an equality or disequality that fails now, else 1. An arm is read through its conjunctions
    guard by guard (the goals after a conjunction's first wait on `RS` from its middle), an equality's bindings kept
    for the guards after it; a disjunction met first is read arm by arm. Nothing it binds or allocates is kept. -/
def viableF :=
  let sp := v "sp"; let pc := v "pc"; let op := v "op"; let any := v "any"; let q := v "q"; let okv := v "ok"
  let np := v "np"; let pb := v "pb"; let go := v "go"; let pass := v "pass"
  let undo (mark : E) : St := loop (R 29 >? mark) [R 29 ≔ R 29 - 1, B (TR (R 29)) ≔ 0]
  fn "viable" [p "pc0", p "fr"] [
    int "h0" (R 0), int "s0" 0, int "sp" 1, RS 0 ≔ v "pc0", int "any" 0, int "pb" (.bin ">>" (R 23) 1),
    loop ((sp >? 0 &&? any =? 0) &&? ok0) [
      sp ≔ sp - 1, int "pc" (RS sp), int "tm" (R 29), int "np" 0, int "go" 1,
      loop ((go =? 1 &&? any =? 0) &&? ok0) [
        int "op" (W pc),
        cond [
          (op =? 5, [iff (pb + np + 1 >? R 23) [any ≔ 1]
            [RS (pb + np) ≔ pc + 2 + W (pc + 1), np ≔ np + 1, pc ≔ pc + 2]]),
          (op =? 6 &&? np =? 0, [
            iff (sp + 2 >? pb) [any ≔ 1] [RS sp ≔ pc + 2, RS (sp + 1) ≔ pc + 2 + W (pc + 1), sp ≔ sp + 2], go ≔ 0]),
          (op =? 2, [go ≔ 0]),
          (op =? 3 ||? op =? 4, [
            int "q" (pc + 1), int "x" (c "inst" [q, v "fr"]), int "y" (c "inst" [q, v "fr"]), int "t1" (R 29),
            int "ok" (c "unify" [v "x", v "y", v "s0"]),
            when (op =? 4) [undo (v "t1")],
            int "pass" (tern ((op =? 3) =? (okv =? 1)) 1 0),
            cond [
              (pass =? 0, [go ≔ 0]),
              (np =? 0, [any ≔ 1])]
              [np ≔ np - 1, pc ≔ RS (pb + np)]])]
          [any ≔ 1]],
      undo (v "tm")],
    R 0 ≔ v "h0",
    ret any]

/-- Depth-first garbage collection: a term (walked through `B`) copied above the heap top, at its final address
    (`delta` below where it is written). Copied terms are forwarded (tag 15, the final address in word 1), so shared
    subterms stay shared; an unbound variable is renamed once, `B[id] = -1 - final`. Terms below `R 36` (the
    constants) stay where they are. -/
def gcTermF :=
  let sp := v "sp"; let t := v "t"; let r := v "r"; let n := v "n"; let b := v "b"; let id := v "id"
  let d := v "delta"
  fn "gc_term" [p "t0", p "delta"] [
    int "sp" 1, S 0 ≔ ROOT, S 1 ≔ v "t0",
    loop (sp >? 0 &&? ok0) [
      sp ≔ sp - 1, int "hole" (S (2 * sp)), int "t" (S (2 * sp + 1)), int "r" t, int "go" 1,
      loop (v "go" =? 1) [
        v "go" ≔ 0,
        when ((H t =? TV &&? t >=? R 36) &&? band (R 14) 4 =? 0) [
          int "id" (H (t + 1)),
          when (id >=? 0 &&? id <? R 22) [int "b" (B id), when (b >? 0) [t ≔ b, v "go" ≔ 1]]]],
      cond [
        (t <? R 36, [r ≔ t]),
        (H t =? 15, [r ≔ H (t + 1)]),
        (H t =? TV, [
          int "id" (H (t + 1)),
          iff ((id >=? 0 &&? id <? R 22) &&? B id <? 0) [r ≔ 0 - B id - 1] [
            int "n" (c "alloc" [4]), run (c "cp" [n, t, 4]), r ≔ n - d,
            when (id >=? 0 &&? id <? R 22) [H (n + 1) ≔ R 39, R 39 ≔ R 39 + 1, B id ≔ 0 - r - 1]]]),
        (H t =? TP, [
          when (2 * sp + 4 >? R 16) [die 1, ret NILT],
          int "n" (c "alloc" [4]), H n ≔ TP, H (n + 1) ≔ H (t + 1), r ≔ n - d,
          S (2 * sp) ≔ n + 3, S (2 * sp + 1) ≔ H (t + 3), S (2 * sp + 2) ≔ n + 2, S (2 * sp + 3) ≔ H (t + 2),
          sp ≔ sp + 2, H t ≔ 15, H (t + 1) ≔ r])]
        [int "n" (c "alloc" [4]), run (c "cp" [n, t, 4]), r ≔ n - d, H t ≔ 15, H (t + 1) ≔ r],
      H (v "hole") ≔ r],
    ret (H ROOT)]
/-- A frame `[n, slot...]` (addressed at its first slot) copied: forwarded by `H[f - 1] = -1 - final`. -/
def gcFrameF :=
  let f := v "f"; let h := v "h"; let nf := v "nf"; let i := v "i"
  fn "gc_frame" [p "f", p "delta"] [
    when (f <? R 36) [ret f],
    int "h" (H (f - 1)), when (h <? 0) [ret (0 - h - 1)],
    int "n0" (c "alloc" [h + 1]), H (v "n0") ≔ h, int "nf" (v "n0" + 1), int "fin" (nf - v "delta"),
    H (f - 1) ≔ 0 - v "fin" - 1, int "i" 0,
    loop (i <? h &&? ok0) [int "ct" (c "gc_term" [H (f + i), v "delta"]), H (nf + i) ≔ v "ct", i ≔ i + 1],
    ret (v "fin")]
/-- The goal stack, the log and the variables, copied in their order; a variable's older sets are dropped. -/
def gcGoalsF :=
  let g := v "g"; let n := v "n"; let prev := v "prev"; let head := v "head"
  fn "gc_goals" [p "g0", p "delta"] [
    int "g" (v "g0"), int "prev" 0, int "head" 0,
    loop (g !=? 0 &&? ok0) [
      int "n" (c "alloc" [3]), H n ≔ H g, H (n + 2) ≔ 0, int "fr" (c "gc_frame" [H (g + 1), v "delta"]), H (n + 1) ≔ v "fr",
      iff (prev !=? 0) [H (prev + 2) ≔ n - v "delta"] [head ≔ n - v "delta"],
      prev ≔ n, g ≔ H (g + 2)],
    ret head]
def gcLogF :=
  let g := v "g"; let n := v "n"; let prev := v "prev"; let head := v "head"; let i := v "i"; let k := v "k"
  fn "gc_log" [p "g0", p "delta"] [
    int "g" (v "g0"), int "prev" 0, int "head" 0,
    loop (g !=? 0 &&? ok0) [
      int "k" (H (g + 1)), int "n" (c "alloc" [4]), H n ≔ H g, H (n + 1) ≔ k, H (n + 3) ≔ 0,
      int "ts" (c "alloc" [k + 1]), H (n + 2) ≔ v "ts" - v "delta", int "i" 0,
      loop (i <? k &&? ok0) [int "ct" (c "gc_term" [H (H (g + 2) + i), v "delta"]), H (v "ts" + i) ≔ v "ct", i ≔ i + 1],
      iff (prev !=? 0) [H (prev + 3) ≔ n - v "delta"] [head ≔ n - v "delta"],
      prev ≔ n, g ≔ H (g + 3)],
    ret head]
def gcVarsF :=
  let g := v "g"; let n := v "n"; let prev := v "prev"; let head := v "head"; let s := v "s"; let seen := v "seen"
  fn "gc_vars" [p "g0", p "delta"] [
    int "g" (v "g0"), int "prev" 0, int "head" 0,
    loop (g !=? 0 &&? ok0) [
      int "seen" 0, int "s" (tern (head =? 0) 0 (head + v "delta")),
      loop (s !=? 0 &&? seen =? 0) [when (H s =? H g) [seen ≔ 1], s ≔ tern (H (s + 2) =? 0) 0 (H (s + 2) + v "delta")],
      when (seen =? 0) [
        int "n" (c "alloc" [3]), H n ≔ H g, H (n + 2) ≔ 0, int "ct" (c "gc_term" [H (g + 1), v "delta"]), H (n + 1) ≔ v "ct",
        iff (prev !=? 0) [H (prev + 2) ≔ n - v "delta"] [head ≔ n - v "delta"],
        prev ≔ n],
      g ≔ H (g + 2)],
    ret head]
/-- Compact the depth-first heap when no choice point is open: copy what the goals (`R 25`), the log (`R 26`) and
    the variables (`R 27`) reach above the top, every binding resolved, then slide it down to `R 36`. Nothing is
    left to undo, so the trail and `B` are cleared and the variables renumbered from 0 (`R 37`). The next
    collection waits for twice the live words, at least 2^16. -/
def gcF :=
  let i := v "i"; let d := v "delta"
  fnv "gc" [] [
    int "top0" (R 0), int "delta" (v "top0" - R 36), R 39 ≔ 0,
    R 25 ≔ c "gc_goals" [R 25, d], R 26 ≔ c "gc_log" [R 26, d], R 27 ≔ c "gc_vars" [R 27, d],
    int "i" 0, loop (i <? R 37 &&? i <? R 22) [B i ≔ 0, i ≔ i + 1],
    R 37 ≔ R 39, R 29 ≔ 0,
    int "size" (R 0 - v "top0"), i ≔ 0,
    loop (i <? v "size") [H (R 36 + i) ≔ H (v "top0" + i), i ≔ i + 1],
    R 0 ≔ R 36 + v "size", R 38 ≔ tern (2 * v "size" >? 65536) (2 * v "size") 65536, R 31 ≔ R 31 + 1]

/-- Depth-first mode: run until an answer (R11 = 1, its state in R12) or the end (R11 = 0). With `resume`, it first
    backtracks from the last answer. A relation call runs in place, its frame `[n, slot...]` new; a disjunction whose
    arm's guards already fail takes the other arm without a choice point. A call while a choice point is open, or of
    a tabled relation, stops with R11 = 2 (B and the heap restored), so the host runs the stream search instead: the
    answers and their order stay the interleaving search's. -/
def dfsF :=
  let gs := v "gs"; let lg := v "lg"; let vars := v "vars"; let frame := v "frame"; let go := v "go"; let pc := v "pc"
  let bt := v "bt"; let k := v "k"; let op := v "op"; let x := v "x"; let y := v "y"; let z := v "z"; let r := v "r"
  let okv := v "ok"; let tm := v "tm"; let g2 := v "g2"; let l := v "l"; let n := v "n"; let i := v "i"
  let terms := v "terms"; let bb := v "bb"; let tt := v "tt"; let st := v "st"; let aop := v "aop"
  let undo (mark : E) : St := loop (R 29 >? mark) [R 29 ≔ R 29 - 1, B (TR (R 29)) ≔ 0]
  fn "dfs" [p "resume"] [
    int "gs" (R 25), int "lg" (R 26), int "vars" (R 27), int "frame" 0, int "go" 1, int "pc" 0,
    int "bt" (v "resume"), R 11 ≔ 0, int "s0" 0,
    loop (go =? 1 &&? ok0) [
      iff (bt =? 1) [
        bt ≔ 0,
        iff (R 28 =? 0) [go ≔ 0] [
          R 28 ≔ R 28 - 7, int "k" (R 28), undo (CP (k + 2)),
          R 0 ≔ CP (k + 3), lg ≔ CP (k + 4), vars ≔ CP (k + 5),
          gs ≔ c "push" [CP k, CP (k + 6), CP (k + 1)]]] [
        iff (gs =? 0) [
          int "st" (c "alloc" [4]), H st ≔ 0, H (st + 1) ≔ 0, H (st + 2) ≔ vars, H (st + 3) ≔ lg,
          R 12 ≔ st, R 11 ≔ 1, go ≔ 0] [
          when (R 2 =? 0) [die 2, ret 0], R 2 ≔ R 2 - 1,
          pc ≔ H gs, frame ≔ H (gs + 1), gs ≔ H (gs + 2), int "op" (W pc), pc ≔ pc + 1,
          cond [
            (op =? 1, []),
            (op =? 2, [bt ≔ 1]),
            (op =? 3 ||? op =? 4, [
              int "x" (c "inst" [pc, frame]), int "y" (c "inst" [pc, frame]), int "tm" (R 29),
              int "ok" (c "unify" [x, y, v "s0"]),
              iff (op =? 4) [undo tm, when (okv =? 1) [bt ≔ 1]] [when (okv =? 0) [bt ≔ 1]]]),
            (op =? 5, [int "g2" (pc + 1 + W pc), pc ≔ pc + 1, gs ≔ c "push" [pc, frame, c "push" [g2, frame, gs]]]),
            (op =? 6, [
              int "g2" (pc + 1 + W pc), pc ≔ pc + 1,
              int "va" (c "viable" [pc, frame]), int "vb" (c "viable" [g2, frame]),
              cond [
                (v "va" =? 0 &&? v "vb" =? 0, [bt ≔ 1]),
                (v "vb" =? 0, [gs ≔ c "push" [pc, frame, gs]]),
                (v "va" =? 0, [gs ≔ c "push" [g2, frame, gs]])]
                [when (R 28 + 7 >? R 32) [die 1, ret 0],
                 CP (R 28) ≔ g2, CP (R 28 + 1) ≔ gs, CP (R 28 + 2) ≔ R 29, CP (R 28 + 3) ≔ R 0,
                 CP (R 28 + 4) ≔ lg, CP (R 28 + 5) ≔ vars, CP (R 28 + 6) ≔ frame, R 28 ≔ R 28 + 7,
                 gs ≔ c "push" [pc, frame, gs]]]),
            (op =? 7, [
              int "rel" (W pc), int "n" (W (pc + 1)), pc ≔ pc + 2,
              int "base" (5 + 3 * v "rel"), int "w0" (W (v "base")), int "ns" (W (v "base" + 1)),
              iff (v "w0" <? 0 ||? R 28 >? 0) [R 11 ≔ 2, go ≔ 0] [
                int "f0" (c "alloc" [v "ns" + 1]), H (v "f0") ≔ v "ns", int "f" (v "f0" + 1), int "i" 0,
                loop (i <? n &&? ok0) [int "tt" (c "inst" [pc, frame]), H (v "f" + i) ≔ tt, i ≔ i + 1],
                loop (i <? v "ns" &&? ok0) [
                  int "tv" (c "mk" [TV]), H (v "tv" + 1) ≔ R 37, R 37 ≔ R 37 + 1, H (v "f" + i) ≔ v "tv", i ≔ i + 1],
                gs ≔ c "push" [W (v "base" + 2), v "f", gs],
                when (((R 0 - R 36 >? R 38 ||? 2 * R 37 >? R 22) ||? 2 * R 29 >? R 33) &&? band (R 14) 8 =? 0) [
                  R 25 ≔ gs, R 26 ≔ lg, R 27 ≔ vars, run (c "gc" []), gs ≔ R 25, lg ≔ R 26, vars ≔ R 27]]]),
            (op =? 8, [
              int "aop" (W pc), pc ≔ pc + 1,
              int "x" (c "walk" [c "inst" [pc, frame], 0]), int "y" (c "walk" [c "inst" [pc, frame], 0]),
              int "z" (c "inst" [pc, frame]), int "r" (c "arith" [aop, x, y]),
              iff (r =? 0) [bt ≔ 1] [int "ok" (c "unify" [z, r, v "s0"]), when (okv =? 0) [bt ≔ 1]]]),
            (op =? 9, [
              int "l" (c "alloc" [4]), H l ≔ W pc, H (l + 1) ≔ W (pc + 1), pc ≔ pc + 2, int "n" (H (l + 1)),
              int "terms" (c "alloc" [n + 1]), H (l + 2) ≔ terms, int "i" 0,
              loop (i <? n &&? ok0) [int "tt" (c "inst" [pc, frame]), H (terms + i) ≔ tt, i ≔ i + 1],
              H (l + 3) ≔ lg, lg ≔ l]),
            (op =? 10, [
              int "bb" (c "alloc" [3]), H bb ≔ W pc, pc ≔ pc + 1, int "tt" (c "inst" [pc, frame]),
              H (bb + 1) ≔ c "walk" [tt, 0], H (bb + 2) ≔ vars, vars ≔ bb]),
            (op =? 11, [
              int "i" (W pc), pc ≔ pc + 1, int "tt" (c "inst" [pc, frame]), int "bb" vars,
              loop (bb !=? 0 &&? H bb !=? i) [bb ≔ H (bb + 2)],
              int "x" NILT, when (bb !=? 0) [x ≔ H (bb + 1)],
              int "ok" (c "unify" [tt, x, v "s0"]), when (okv =? 0) [bt ≔ 1]])]
            [die 3, ret 0]]]],
    when (R 11 =? 2) [undo 0, R 28 ≔ 0, R 24 ≔ 0, R 0 ≔ R 36],
    R 25 ≔ gs, R 26 ≔ lg, R 27 ≔ vars,
    ret 0]

def mainF (_ : Unit) : SlangFunctionDecl :=
  let s := v "s"; let k := v "k"; let go := v "go"; let r := v "r"; let i := v "i"; let st := v "st"
  let q := v "q"; let sub := v "sub"
  { attrs := [.shaderCompute, .numthreads 1 1 1], name := "main"
    params := [{ name := "tid", type := .vec .uint 3, semantic := .svDispatchThreadId }]
    body := [
      int "cmd" (R 7),
      cond [
        (v "cmd" =? 1, [
          R 0 ≔ R 8, R 1 ≔ 0, R 2 ≔ 200000000, R 24 ≔ 0, R 3 ≔ 0, R 4 ≔ 0, R 5 ≔ 0, R 6 ≔ 0, int "i" 0,
          loop (i <? 64) [H i ≔ 0, i ≔ i + 1], H NILT ≔ TN, H SNIL ≔ sNIL, H 40 ≔ 1,
          R 34 ≔ c "alloc" [W 3 + 1], i ≔ 0,
          loop (i <? W 3 &&? ok0) [int "kt" (c "konst_new" [i]), H (R 34 + i) ≔ v "kt", i ≔ i + 1],
          int "st" (c "alloc" [4]), H st ≔ 40, H (st + 1) ≔ 0, H (st + 2) ≔ 0, H (st + 3) ≔ 0, R 12 ≔ st]),
        (v "cmd" =? 5, [run (c "reroot" [R 8])]),
        (v "cmd" =? 6, [
          -- depth-first mode: relation 0's frame, its body as the only goal
          R 24 ≔ 1, R 28 ≔ 0, R 29 ≔ 0, R 26 ≔ 0, R 27 ≔ 0, R 36 ≔ R 0, R 38 ≔ 65536, R 31 ≔ 0,
          int "ns" (W (5 + 1)), int "f0" (c "alloc" [v "ns" + 1]), H (v "f0") ≔ v "ns", int "f" (v "f0" + 1), int "i" 0,
          loop (i <? v "ns" &&? ok0) [int "tv" (c "mk" [TV]), H (v "tv" + 1) ≔ i, H (v "f" + i) ≔ v "tv", i ≔ i + 1],
          R 37 ≔ v "ns", R 25 ≔ c "push" [W (5 + 2), v "f", 0], run (c "dfs" [0])]),
        (v "cmd" =? 7, [run (c "dfs" [1])]),
        (v "cmd" =? 2, [
          int "q" (c "sn" [sCALL]), H (q + 4) ≔ R 8, H (q + 5) ≔ R 9, H (q + 1) ≔ R 10, R 13 ≔ c "imm" [q]]),
        (v "cmd" =? 3, [
          int "s" (R 13), R 11 ≔ 0, int "go" 1,
          loop (go =? 1 &&? ok0) [
            s ≔ c "whnf" [s], int "k" (H s),
            cond [
              (k =? sNIL, [go ≔ 0]),
              (k =? sIMM, [s ≔ H (s + 2)]),
              (k =? sWAIT, [int "r" (c "wait_resume" [s]), iff (r =? 0) [go ≔ 0] [s ≔ r]])]
              [R 12 ≔ H (s + 1), R 13 ≔ H (s + 2), R 11 ≔ 1, go ≔ 0]]])]
        [int "sub" (R 10), R 11 ≔ c "unify" [R 8, R 9, sub], R 10 ≔ sub]] }

def bnd (k : Nat) (name : String) : SlangBinding :=
  { name, type := .rwBuf I, binding := some k, space := some 0 }

def searchModule : SlangShaderModule :=
  { globals := ["W", "H", "R", "S", "C", "EV", "K", "KV", "MP", "OC", "B", "RS", "CP", "TR"].zipIdx.map fun (n, k) => bnd k n
    functions := [dieF, allocF, mkF, ld64F, st64F, ldfF, stfF, rerootF, walkF, extF, occursF, unifyF, konstF, konstSharedF, instF, skipTermF,
      skipGoalF, sszF, snF, cloneF, groundF, cpF, unitF, mplusF, bindF, immF, dupStateF, withSubF, kputF, keyTermF, keyArgsF, keyEqF,
      keyCopyF, answerEqF, copyTermF, qwordF, ewordF, trieGetF, trieSlotF, trieNodeNewF, keyNodeF, keyPutF, tableFindF, wait1F, waitResumeF, waitMergeF, waitMapF, arithF, evalF, whnfF, pushF, viableF, gcTermF, gcFrameF, gcGoalsF, gcLogF, gcVarsF, gcF, dfsF, mainF ()] }

end KanrenSlang.Search

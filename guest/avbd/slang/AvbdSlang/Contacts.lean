-- SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee
-- SPDX-License-Identifier: MIT
import AvbdSlang.Solve

/-!
# Contact records of one cube tick, as one Slang kernel

For each contact the narrowphase found: the anchors in each body's frame, the match against last step's
contacts (warm start, Eq. 19, and static-friction anchors), the basis, the step-start error C0 and the angular
Jacobian rows. The host passes only small differences (each world point minus its body's position, and the
two positions' difference), so float holds them.

Buffers: `request` 16 floats per contact (a, b, normal from b to a, xA − pa, xB − pb, pa − pb, 0), `oldRange`
(first, count) of last step's contacts per request, `rotation` 6 floats per body (the 6D basis's columns c0 and c1), `old` and `out`
46-float contact records, `params` (margin, penalty min, penalty max, alpha, gamma, friction, squared match radius,
cube bound, half extent, the floor's top less its centre). `sizes` holds the pair requests and the cube count; the
floor pass appends its requests and leaves the total in sizes[0].
-/

namespace AvbdSlang
open LeanSlang

def cross (a b : E) : E := call "cross" [a, b]

/-- R p (or Rᵀ p) for body `body`'s rotation, the 6D basis's columns c0 and c1 in `rotation`; c2 = c0 × c1. -/
def rotateFn (name : String) (inverse : Bool) : SlangFunctionDecl :=
  let column (k : Nat) : E :=
    call "float3" [.index (v "rotation") (v "body" * u 6 + u (3 * k)), .index (v "rotation") (v "body" * u 6 + u (3 * k + 1)),
      .index (v "rotation") (v "body" * u 6 + u (3 * k + 2))]
  { retType := F3, name, params := [{ name := "body", type := U }, { name := "p", type := F3 }]
    body :=
      [ let1 F3 "c0" (column 0), let1 F3 "c1" (column 1), let1 F3 "c2" (cross (v "c0") (v "c1"))
      , .retExpr (if inverse then call "float3" [dot (v "c0") (v "p"), dot (v "c1") (v "p"), dot (v "c2") (v "p")]
          else v "c0" * mem (v "p") "x" + v "c1" * mem (v "p") "y" + v "c2" * mem (v "p") "z") ] }

/-- A float3 picked by a runtime index 0..2. -/
def pick3 (k : E) (a0 a1 a2 : E) : E := sel (eq k (u 0)) a0 (sel (eq k (u 1)) a1 a2)
def polyAt (i : E) : E := .index (v "poly") i
def unitAxis (k : Nat) : E :=
  call "float3" [f (if k == 0 then 1.0 else 0.0), f (if k == 1 then 1.0 else 0.0), f (if k == 2 then 1.0 else 0.0)]
def absDots (n : E) (pre : String) : E :=
  call "abs" [dot n (v s!"{pre}0")] + call "abs" [dot n (v s!"{pre}1")] + call "abs" [dot n (v s!"{pre}2")]

/-- Sutherland-Hodgman: clip the polygon in slot `src` (count nIn) to u * sign <= half on component k into slot
    `dst`, then make it the input. -/
def clipStmts (k : Nat) (sign : Float) (src dst : Nat) : List SlangStmt :=
  let base (slot : Nat) (i : E) : E := u (slot * 48) + i * u 3
  [ set (v "nOut") (u 0)
  , forI "ci" (u 0) (v "nIn")
      [ let1 U "cj" (sel (eq (v "ci" + u 1) (v "nIn")) (u 0) (v "ci" + u 1))
      , let1 F3 "pa" (ld3 polyAt (base src (v "ci")))
      , let1 F3 "pb" (ld3 polyAt (base src (v "cj")))
      , let1 F "da" (comp (v "pa") k * f sign - v "half")
      , let1 F "db" (comp (v "pb") k * f sign - v "half")
      , .ifThen (le (v "da") (f 0.0))
          (st3 polyAt (base dst (v "nOut")) (v "pa") ++ [set (v "nOut") (v "nOut" + u 1)]) []
      , .ifThen (orE (andE (lt (v "da") (f 0.0)) (gt (v "db") (f 0.0))) (andE (gt (v "da") (f 0.0)) (lt (v "db") (f 0.0))))
          ([let1 F "t" (v "da" / (v "da" - v "db"))]
            ++ st3 polyAt (base dst (v "nOut")) (v "pa" + (v "pb" - v "pa") * v "t") ++ [set (v "nOut") (v "nOut" + u 1)]) [] ]
  , set (v "nIn") (v "nOut") ]

/-- One request of the current pair: normal nab from a to b, points on a and on b relative to a's position. -/
def emitPair (nab xA xB : E) : List SlangStmt :=
  let req (i : E) : E := .index (v "request") i
  [ let1 U "wq" (v "nreq" * u 16)
  , set (req (v "wq")) (call "float" [v "a"]), set (req (v "wq" + u 1)) (call "float" [v "b"]) ]
  ++ st3 req (v "wq" + u 2) (-nab) ++ st3 req (v "wq" + u 5) xA ++ st3 req (v "wq" + u 8) (xB - v "d")
  ++ st3 req (v "wq" + u 11) (-(v "d"))
  ++ [ set (req (v "wq" + u 14)) (f 0.0), set (req (v "wq" + u 15)) (f 0.0)
     , set (.index (v "oldRange") (v "nreq" * u 2)) (v "oldFirst")
     , set (.index (v "oldRange") (v "nreq" * u 2 + u 1)) (v "oldCount")
     , set (v "nreq") (v "nreq" + u 1), set (v "added") (v "added" + u 1) ]

/-- This step's manifolds by counting sort on body a (the same count, prefix and scatter as Solve's `csr`), in pair
    order within a bucket: `manOut` holds the offsets per body, then (b, first, count) per manifold. -/
def manifoldBuckets : List SlangStmt :=
  let off (i : E) : E := .index (v "manOut") i
  let cur (i : E) : E := .index (v "manCur") i
  [ forI "i" (u 0) (v "ncount" + u 2) [set (off (v "i")) (u 0)]
  , forI "m" (u 0) (v "nman")
      [ let1 U "ma" (call "int" [.index (v "newMan") (v "m" * u 4)])
      , set (off (v "ma" + u 1)) (off (v "ma" + u 1) + u 1) ]
  , forI "i" (u 0) (v "ncount" + u 1) [set (off (v "i" + u 1)) (off (v "i" + u 1) + off (v "i"))]
  , forI "i" (u 0) (v "ncount" + u 2) [set (cur (v "i")) (off (v "i"))]
  , forI "m" (u 0) (v "nman")
      [ let1 U "ma" (call "int" [.index (v "newMan") (v "m" * u 4)])
      , let1 U "slot" (v "manBase" + cur (v "ma") * u 3)
      , set (cur (v "ma")) (cur (v "ma") + u 1)
      , set (off (v "slot")) (.index (v "newMan") (v "m" * u 4 + u 1))
      , set (off (v "slot" + u 1)) (.index (v "newMan") (v "m" * u 4 + u 2))
      , set (off (v "slot" + u 2)) (.index (v "newMan") (v "m" * u 4 + u 3)) ] ]

/-- The cube-cube narrowphase over the candidate pairs Lean's sweep queued (a < b, `pairIds`, and b's position less
    a's in `pairIn`): separating axes, then one edge-edge point or the incident face clipped to the reference face,
    reduced to at most four points; each point becomes a request, matched against last step's manifold of the pair
    (`oldMan`, bucketed by body a). The new manifolds go to `newMan` in pair order, then into buckets in `manOut`. Works in a's
    frame, so only differences enter float. -/
def pairPass (slotted : Bool := false) : List SlangStmt :=
  let half := v "half"
  -- The detection margin: the slop plus the pair's speculative reach (pairIn.w, the host's predictive sweep), so a
  -- closing pair has its contacts, at zero force, before it meets.
  let margin := v "dm"
  let faceAxis (pre : String) (i : Nat) (other : String) (bias : E) (base : Nat) : SlangStmt :=
    .ifThen (gt (call "abs" [dot (v "d") (v s!"{pre}{i}")] - half - half * absDots (v s!"{pre}{i}") other) (v "faceSep" + bias))
      [ set (v "faceSep") (call "abs" [dot (v "d") (v s!"{pre}{i}")] - half - half * absDots (v s!"{pre}{i}") other)
      , set (v "faceAxis") (u (base + i)) ] []
  let edge (i j : Nat) : List SlangStmt :=
    [ let1 F3 s!"l{i}{j}" (cross (v s!"ax{i}") (v s!"bx{j}"))
    , .ifThen (gt (dot (v s!"l{i}{j}") (v s!"l{i}{j}")) (f 1.0e-6))
        [ let1 F3 s!"en{i}{j}" (v s!"l{i}{j}" * (f 1.0 / call "sqrt" [dot (v s!"l{i}{j}") (v s!"l{i}{j}")]))
        , let1 F s!"es{i}{j}" (call "abs" [dot (v "d") (v s!"en{i}{j}")] - half * absDots (v s!"en{i}{j}") "ax"
            - half * absDots (v s!"en{i}{j}") "bx")
        , .ifThen (gt (v s!"es{i}{j}") (v "edgeSep"))
            [ set (v "edgeSep") (v s!"es{i}{j}"), set (v "edgeI") (u i), set (v "edgeJ") (u j)
            , set (v "edgeN") (v s!"en{i}{j}") ] [] ] [] ]
  let edgeCase : List SlangStmt :=
    [ let1 F3 "en" (sel (lt (dot (v "d") (v "edgeN")) (f 0.0)) (-(v "edgeN")) (v "edgeN"))
    , let1 F3 "ea" (f 0.0), let1 F3 "eb" (v "d") ]
    ++ (List.range 3).map (fun k =>
        .ifThen (.bin "!=" (v "edgeI") (u k))
          [set (v "ea") (v "ea" + v s!"ax{k}" * sel (gt (dot (v s!"ax{k}") (v "en")) (f 0.0)) half (-half))] [])
    ++ (List.range 3).map (fun k =>
        .ifThen (.bin "!=" (v "edgeJ") (u k))
          [set (v "eb") (v "eb" + v s!"bx{k}" * sel (gt (dot (v s!"bx{k}") (v "en")) (f 0.0)) (-half) half)] [])
    ++ [ let1 F3 "ua" (pick3 (v "edgeI") (v "ax0") (v "ax1") (v "ax2"))
       , let1 F3 "ub" (pick3 (v "edgeJ") (v "bx0") (v "bx1") (v "bx2"))
       , let1 F3 "er" (v "ea" - v "eb")
       , let1 F "ee" (dot (v "ua") (v "ub")), let1 F "ef" (dot (v "ub") (v "er")), let1 F "ec" (dot (v "ua") (v "er"))
       , let1 F "den" (f 1.0 - v "ee" * v "ee")
       , let1 F "sa" (sel (gt (v "den") (f 1.0e-9)) ((v "ee" * v "ef" - v "ec") / v "den") (f 0.0))
       , set (v "sa") (call "max" [-half, call "min" [half, v "sa"]])
       , let1 F "sb" (call "max" [-half, call "min" [half, v "ee" * v "sa" + v "ef"]]) ]
    ++ emitPair (v "en") (v "ea" + v "ua" * v "sa") (v "eb" + v "ub" * v "sb")
  let rx (k : E) : E := sel (v "refIsA") (pick3 k (v "ax0") (v "ax1") (v "ax2")) (pick3 k (v "bx0") (v "bx1") (v "bx2"))
  let ix (k : E) : E := sel (v "refIsA") (pick3 k (v "bx0") (v "bx1") (v "bx2")) (pick3 k (v "ax0") (v "ax1") (v "ax2"))
  let next (k : E) (by_ : Nat) : E := .bin "%" (k + u by_) (u 3)
  let keptAt (i : E) : E := u 96 + i * u 3
  let faceCase : List SlangStmt :=
    [ let1 (.scalar .bool) "refIsA" (lt (v "faceAxis") (u 3))
    , let1 U "fk" (.bin "%" (v "faceAxis") (u 3))
    , let1 F3 "cRef" (sel (v "refIsA") (f 0.0) (v "d"))
    , let1 F3 "cInc" (sel (v "refIsA") (v "d") (f 0.0))
    , let1 F3 "rk" (rx (v "fk"))
    , let1 F3 "fn0" (sel (lt (dot (v "cInc" - v "cRef") (v "rk")) (f 0.0)) (-(v "rk")) (v "rk"))
    , let1 U "best" (u 0), let1 F "bestDot" (f 0.0) ]
    ++ (List.range 3).map (fun i =>
        .ifThen (gt (call "abs" [dot (ix (u i)) (v "fn0")]) (v "bestDot"))
          [set (v "bestDot") (call "abs" [dot (ix (u i)) (v "fn0")]), set (v "best") (u i)] [])
    ++ [ let1 F3 "ib" (ix (v "best"))
       , let1 F3 "fnI" (sel (gt (dot (v "ib") (v "fn0")) (f 0.0)) (-(v "ib")) (v "ib"))
       , let1 F3 "fc" (v "cInc" + v "fnI" * half)
       , let1 F3 "fu" (ix (next (v "best") 1)), let1 F3 "fv" (ix (next (v "best") 2))
       , let1 F3 "r1" (rx (next (v "fk") 1)), let1 F3 "r2" (rx (next (v "fk") 2))
       , let1 F3 "rc" (v "cRef" + v "fn0" * half) ]
    ++ ([(1.0, 1.0), (-1.0, 1.0), (-1.0, -1.0), (1.0, -1.0)].zip (List.range 4)).foldr (fun ((su, sv), i) acc =>
        [ let1 F3 s!"q{i}" (v "fc" + v "fu" * (f su * half) + v "fv" * (f sv * half) - v "rc") ]
        ++ st3 polyAt (u (i * 3)) (call "float3" [dot (v s!"q{i}") (v "r1"), dot (v s!"q{i}") (v "r2"), dot (v s!"q{i}") (v "fn0")])
        ++ acc) []
    ++ [ let1 U "nIn" (u 4), let1 U "nOut" (u 0) ]
    ++ clipStmts 0 1.0 0 1 ++ clipStmts 0 (-1.0) 1 0 ++ clipStmts 1 1.0 0 1 ++ clipStmts 1 (-1.0) 1 0
    -- Keep the points within the margin, then at most four: the extremes along u + v, -(u + v), u - v, v - u.
    ++ [ let1 U "nk" (u 0)
       , forI "ci" (u 0) (v "nIn")
           [ let1 F3 "pk" (ld3 polyAt (v "ci" * u 3))
           , .ifThen (lt (mem (v "pk") "z") margin)
               (st3 polyAt (keptAt (v "nk")) (v "pk") ++ [set (v "nk") (v "nk" + u 1)]) [] ]
       , let1 U "npick" (u 0)
       , .ifThen (gt (v "nk") (u 4))
           ((List.range 4).foldr (fun dir acc =>
              let value (p : E) : E := match dir with
                | 0 => mem p "x" + mem p "y"
                | 1 => -(mem p "x" + mem p "y")
                | 2 => mem p "x" - mem p "y"
                | _ => mem p "y" - mem p "x"
              [ let1 U s!"bi{dir}" (u 0), let1 F s!"bv{dir}" (f (-1.0e30))
              , forI "ci" (u 0) (v "nk")
                  [ let1 F3 "pk" (ld3 polyAt (keptAt (v "ci")))
                  , .ifThen (gt (value (v "pk")) (v s!"bv{dir}")) [set (v s!"bv{dir}") (value (v "pk")), set (v s!"bi{dir}") (v "ci")] [] ]
              , let1 U s!"dup{dir}" (u 0)
              , forI "cj" (u 0) (v "npick")
                  [.ifThen (eq (call "int" [polyAt (u 150 + v "cj")]) (v s!"bi{dir}")) [set (v s!"dup{dir}") (u 1)] []]
              , .ifThen (eq (v s!"dup{dir}") (u 0))
                  [set (polyAt (u 150 + v "npick")) (call "float" [v s!"bi{dir}"]), set (v "npick") (v "npick" + u 1)] [] ]
              ++ acc) [])
           [ forI "ci" (u 0) (v "nk") [set (polyAt (u 150 + v "ci")) (call "float" [v "ci"])], set (v "npick") (v "nk") ]
       , let1 F3 "nab" (sel (v "refIsA") (v "fn0") (-(v "fn0")))
       , forI "ci" (u 0) (v "npick")
           ([ let1 F3 "pk" (ld3 polyAt (keptAt (call "int" [polyAt (u 150 + v "ci")])))
            , let1 F3 "onRef" (v "rc" + v "r1" * mem (v "pk") "x" + v "r2" * mem (v "pk") "y")
            , let1 F3 "onInc" (v "onRef" + v "fn0" * mem (v "pk") "z")
            , let1 F3 "xa" (sel (v "refIsA") (v "onRef") (v "onInc"))
            , let1 F3 "xb" (sel (v "refIsA") (v "onInc") (v "onRef")) ]
            ++ emitPair (v "nab") (v "xa") (v "xb")) ]
  [ set (v "nreq") (u 0), let1 U "nman" (u 0)
  , let1 F "half" (pv 8)
  , let1 U "npairs" (call "int" [.index (v "sizes") (u 0)])
  , let1 U "ncount" (call "int" [.index (v "sizes") (u 1)])
  -- sizes[2] is 1 when oldMan holds last step's manifolds of this many cubes: offsets per body, then entries.
  , let1 U "nold" (call "int" [.index (v "sizes") (u 2)])
  , let1 U "manBase" (v "ncount" + u 2)
  , forI "pi" (if slotted then v "plo" else u 0) (if slotted then v "phi" else v "npairs") (
      -- Slotted (phase 3, several cores): pair pi's requests go to slots pi*4.., its manifold to newMan[pi]; the
      -- host compacts them in pair order afterwards, so the result is the same on any core count.
      (if slotted then [ set (v "nreq") (v "pi" * u 4), set (.index (v "newMan") (v "pi" * u 4 + u 3)) (u 0) ] else []) ++
      [ let1 U "a" (call "int" [.index (v "pairIds") (v "pi" * u 2)])
      , let1 U "b" (call "int" [.index (v "pairIds") (v "pi" * u 2 + u 1)])
      , let1 F3 "d" (mem (.index (v "pairIn") (v "pi")) "xyz")
      , let1 F "dm" (pv 0 + mem (.index (v "pairIn") (v "pi")) "w")
      ]
      ++ (List.range 3).map (fun k => let1 F3 s!"ax{k}" (call "rotate" [v "a", unitAxis k]))
      ++ (List.range 3).map (fun k => let1 F3 s!"bx{k}" (call "rotate" [v "b", unitAxis k]))
      ++ [ let1 F "faceSep" (f (-1.0e30)), let1 U "faceAxis" (u 0) ]
      ++ (List.range 3).map (fun i => faceAxis "ax" i "bx" (f 0.0) 0)
      ++ (List.range 3).map (fun i => faceAxis "bx" i "ax" (f 0.0005) 3)
      ++ [ .ifThen (le (v "faceSep") margin) (
          [ let1 F "edgeSep" (f (-1.0e30)), let1 U "edgeI" (u 0), let1 U "edgeJ" (u 0), let1 F3 "edgeN" (f 0.0) ]
          ++ ((List.range 3).foldr (fun i acc => (List.range 3).foldr (fun j acc2 => edge i j ++ acc2) acc) [])
          ++ [ .ifThen (le (v "edgeSep") margin) (
              [ let1 U "oldFirst" (u 0), let1 U "oldCount" (u 0)
              -- Last step's manifolds of body a, a bucket of its counting sort: at most its neighbours.
              , .ifThen (eq (v "nold") (u 1))
                  [ forI "mi" (call "int" [.index (v "oldMan") (v "a")]) (call "int" [.index (v "oldMan") (v "a" + u 1)])
                      [ .ifThen (eq (call "int" [.index (v "oldMan") (v "manBase" + v "mi" * u 3)]) (v "b"))
                          [ set (v "oldFirst") (call "int" [.index (v "oldMan") (v "manBase" + v "mi" * u 3 + u 1)])
                          , set (v "oldCount") (call "int" [.index (v "oldMan") (v "manBase" + v "mi" * u 3 + u 2)]) ] [] ] ] []
              , let1 U "first" (v "nreq"), let1 U "added" (u 0)
              , let1 U "slot" (if slotted then v "pi" else v "nman")
              , .ifThen (gt (v "edgeSep") (v "faceSep" + f 0.01)) edgeCase faceCase
              , .ifThen (gt (v "added") (u 0))
                  [ set (.index (v "newMan") (v "slot" * u 4)) (v "a")
                  , set (.index (v "newMan") (v "slot" * u 4 + u 1)) (v "b")
                  , set (.index (v "newMan") (v "slot" * u 4 + u 2)) (v "first")
                  , set (.index (v "newMan") (v "slot" * u 4 + u 3)) (v "added")
                  , set (v "nman") (v "nman" + u 1) ] [] ]) [] ]) [] ]) ] ++
  (if slotted then [] else
    [ set (.index (v "sizes") (u 0)) (v "nreq")
    , set (.index (v "sizes") (u 3)) (v "nman") ] ++ manifoldBuckets)



/-- The floor narrowphase, before the records: each cube's corners below the margin over the floor plane y = 0, at
    most four in corner order, appended as requests after the pair requests Lean queued, each matched against the
    cube's floor contacts of last step (`oldFloor`, first and count per cube). `floorIn` holds per cube its position
    less the floor's (x, y, z) and its height. -/
def floorPass : List SlangStmt :=
  let req (i : E) : E := .index (v "request") i
  let half := pv 8
  let axis (bit : E) : E := sel (eq bit (u 0)) half (-half)
  [ set (v "nreq") (call "int" [.index (v "sizes") (u 0)])
  , let1 U "ncubes" (call "int" [.index (v "sizes") (u 1)])
  , forI "i" (u 0) (v "ncubes")
      [ let1 F4 "fin" (.index (v "floorIn") (v "i"))
      , let1 U "first" (v "nreq")
      , let1 U "added" (u 0)
      , let1 F "dm" (pv 0 + .index (v "speculate") (v "i"))
      , .ifThen (lt (mem (v "fin") "w" - pv 7) (v "dm"))
          ((List.range 4).map (fun k =>
              let corner := call "float3" [axis (u (k % 2)), axis (u (k / 2 % 2)), axis (u (k / 4))]
              let1 F3 s!"o{k}" (call "rotate" [v "i", corner]))
          -- Corner 7 - k is corner k negated, and so is its rotation, exactly (each step is linear, rounding is odd).
          -- The four lowest corners, not the first four: a tumbling cube's sinking corner may come last in order.
          ++ (List.range 8).map (fun k =>
              let off : E := if k < 4 then v s!"o{k}" else -(v s!"o{7 - k}")
              let1 F s!"h{k}" (mem off "y"))
          ++ (List.range 8).map (fun k =>
              let1 U s!"rank{k}" ((List.range 8).filter (· != k) |>.foldl (fun acc j =>
                acc + sel (if j < k then le (v s!"h{j}") (v s!"h{k}") else lt (v s!"h{j}") (v s!"h{k}")) (u 1) (u 0)) (u 0)))
          ++ (List.range 8).map (fun k =>
              let off : E := if k < 4 then v s!"o{k}" else -(v s!"o{7 - k}")
              .ifThen (andE (andE (lt (mem (v "fin") "w" + mem off "y") (v "dm")) (lt (v s!"rank{k}") (u 4)))
                  (lt (v "added") (u 4)))
                  ([ let1 F3 "off" off
                   , let1 U "wq" (v "nreq" * u 16)
                   , set (req (v "wq")) (call "float" [v "ncubes"])
                   , set (req (v "wq" + u 1)) (call "float" [v "i"]) ]
                   ++ st3 req (v "wq" + u 2) (call "float3" [f 0.0, f (-1.0), f 0.0])
                   ++ st3 req (v "wq" + u 5) (call "float3" [mem (v "off") "x" + mem (v "fin") "x", pv 9,
                        mem (v "off") "z" + mem (v "fin") "z"])
                   ++ st3 req (v "wq" + u 8) (v "off")
                   ++ st3 req (v "wq" + u 11) (-(call "float3" [mem (v "fin") "x", mem (v "fin") "y", mem (v "fin") "z"]))
                   ++ [ set (req (v "wq" + u 14)) (f 0.0), set (req (v "wq" + u 15)) (f 0.0)
                      , set (.index (v "oldRange") (v "nreq" * u 2)) (.index (v "oldFloor") (v "i" * u 2))
                      , set (.index (v "oldRange") (v "nreq" * u 2 + u 1)) (.index (v "oldFloor") (v "i" * u 2 + u 1))
                      , set (v "nreq") (v "nreq" + u 1), set (v "added") (v "added" + u 1) ]) [])) []
      , set (.index (v "floorOut") (v "i" * u 2)) (v "first")
      , set (.index (v "floorOut") (v "i" * u 2 + u 1)) (v "added") ]
  , set (.index (v "sizes") (u 0)) (v "nreq") ]

/-- The record of request r. For a floor request (A the floor, last in the list) A's rotation is the identity and the
    normal is (0, -1, 0), so the basis is the constant (0, -1, 0), (0, -0, -1), (1, 0, 0): its products reduce to
    picking components (exact, up to the sign of an exact zero). -/
def record (floor : Bool) : List SlangStmt :=
  let ro := v "ro"
  let wr3 (k : Nat) (x : E) := st3 (fun i => .index (v "out") i) (v "w" + u k) x
  let old (k : Nat) : E := .index (v "old") (v "o" + u k)
  let oldv (k : Nat) : E := call "float3" [old k, old (k + 1), old (k + 2)]
  let clampP (x : E) : E := call "max" [pv 1, call "min" [pv 2, x * pv 4]]
  let x (e : E) := mem e "x"
  let y (e : E) := mem e "y"
  let z (e : E) := mem e "z"
  let zero := f 0.0
  -- cross(a, n), cross(a, t1), cross(a, t2) for the floor's constant basis.
  let crossRow (a : E) (row : Nat) : E :=
    if floor then match row with
      | 0 => call "float3" [z a, zero, -(x a)]
      | 1 => call "float3" [-(y a), x a, zero]
      | _ => call "float3" [zero, z a, -(y a)]
    else cross a (v (match row with | 0 => "n" | 1 => "t1" | _ => "t2"))
  -- C0's normal row carries the rest depth (params[12]): the depth a resting contact settles at.
  let rec3 : E := if floor then call "float3" [-(y (v "d")) + pv 12, -(z (v "d")), x (v "d")]
    else call "float3" [dot (v "n") (v "d") + pv 12, dot (v "t1") (v "d"), dot (v "t2") (v "d")]
  [ let1 U "ro" (v "r" * u 16)
      , let1 U "a" (call "int" [.index (v "request") ro])
      , let1 U "b" (call "int" [.index (v "request") (ro + u 1)])
      , let1 F3 "n" (if floor then call "float3" [zero, f (-1.0), zero] else ld3 (fun i => .index (v "request") i) (ro + u 2))
      , let1 F3 "rA" (f 0.0)
      , let1 F3 "rB" (call "rotateInverse" [v "b", ld3 (fun i => .index (v "request") i) (ro + u 8)])
      , let1 F3 "pen" (f 0.0), let1 F3 "lam" (f 0.0), let1 F "stick" (f 0.0)
      , let1 F3 "bAnchor" (v "rB")
      , let1 U "found" (u 0)
      , let1 U "o" (u 0)
      -- The last old contact whose B anchor is within the match radius; a stuck one moves the anchor compared.
      , forI "k" (u 0) (call "int" [.index (v "oldRange") (v "r" * u 2 + u 1)]) (
          [ set (v "o") ((call "int" [.index (v "oldRange") (v "r" * u 2)] + v "k") * u 46)
          , let1 F3 "dd" (oldv 14 - v "bAnchor")
          , .ifThen (lt (dot (v "dd") (v "dd")) (pv 6))
              [ set (v "found") (v "o" + u 1)
              , .ifThen (gt (old 26) (f 0.5)) [set (v "bAnchor") (oldv 14)] [] ] [] ])
      , .ifThen (gt (v "found") (u 0))
          [ set (v "o") (v "found" - u 1)
          , set (v "stick") (old 26), set (v "pen") (oldv 20), set (v "lam") (oldv 23)
          , .ifThen (gt (v "stick") (f 0.5)) [set (v "rA") (oldv 11), set (v "rB") (oldv 14)] [] ] []
      -- A's anchor in its frame only when no stuck anchor replaces it (the match compares B's alone).
      , .ifThen (gt (v "stick") (f 0.5)) []
          [set (v "rA") (if floor then ld3 (fun i => .index (v "request") i) (ro + u 5)
            else call "rotateInverse" [v "a", ld3 (fun i => .index (v "request") i) (ro + u 5)])]
    ] ++ (if floor then
      [ let1 F3 "t1" (call "float3" [zero, -zero, f (-1.0)]), let1 F3 "t2" (call "float3" [f 1.0, zero, zero]) ]
    else [
      -- Giles' orthonormal basis.
        let1 F3 "t1" (sel (gt (call "abs" [mem (v "n") "x"]) (call "abs" [mem (v "n") "z"]))
          (call "float3" [-(mem (v "n") "y"), mem (v "n") "x", f 0.0])
          (call "float3" [f 0.0, -(mem (v "n") "z"), mem (v "n") "y"]))
      , set (v "t1") (v "t1" * (f 1.0 / call "sqrt" [dot (v "t1") (v "t1")]))
      , let1 F3 "t2" (cross (v "n") (v "t1"))
    ]) ++
    [ let1 F3 "rAw" (if floor then v "rA" else call "rotate" [v "a", v "rA"])
      , let1 F3 "rBw" (call "rotate" [v "b", v "rB"])
      , let1 F3 "d" (ld3 (fun i => .index (v "request") i) (ro + u 11) + v "rAw" - v "rBw")
      , let1 U "w" (v "r" * u 46)
      , set (.index (v "out") (v "w")) (call "float" [v "a"])
      , set (.index (v "out") (v "w" + u 1)) (call "float" [v "b"]) ]
      ++ wr3 2 (v "n") ++ wr3 5 (v "t1") ++ wr3 8 (v "t2") ++ wr3 11 (v "rA") ++ wr3 14 (v "rB")
      ++ wr3 17 rec3
      ++ wr3 20 (call "float3" [clampP (mem (v "pen") "x"), clampP (mem (v "pen") "y"), clampP (mem (v "pen") "z")])
      ++ wr3 23 (v "lam" * (pv 3 * pv 4))
      ++ [ set (.index (v "out") (v "w" + u 26)) (v "stick"), set (.index (v "out") (v "w" + u 27)) (pv 5) ]
      ++ wr3 28 (crossRow (v "rAw") 0) ++ wr3 31 (crossRow (v "rAw") 1) ++ wr3 34 (crossRow (v "rAw") 2)
      ++ wr3 37 (crossRow (v "rBw") 0) ++ wr3 40 (crossRow (v "rBw") 1) ++ wr3 43 (crossRow (v "rBw") 2)

def buildFn : SlangFunctionDecl :=
  { attrs := [.shaderCompute, .numthreads 1 1 1], name := "main"
    params := [{ name := "tid", type := .vec .uint 3, semantic := .svDispatchThreadId }]
    -- Phases (sizes[4]) for a host on several cores: 0 everything; 1 the narrowphase (pairs, then floor), leaving
    -- the pair requests' count in sizes[7]; 2 the records of requests sizes[5]..sizes[6] (independent per request).
    body := (([0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 12]).map (fun k => let1 F s!"p{k}" (param k)))
      ++ [ let1 U "phase" (call "int" [.index (v "sizes") (u 4)]), let1 U "nreq" (u 0), let1 U "npair" (u 0)
         , .ifThen (orE (eq (v "phase") (u 0)) (eq (v "phase") (u 1)))
             (pairPass ++ [set (v "npair") (call "int" [.index (v "sizes") (u 0)])] ++ floorPass
               ++ [set (.index (v "sizes") (u 7)) (v "npair")]) []
         , .ifThen (eq (v "phase") (u 0))
             [ forI "r" (u 0) (v "npair") (record false), forI "r" (v "npair") (v "nreq") (record true) ] []
         -- Phase 3: pairs sizes[5]..sizes[6] into their slots. Phase 4, after the host compacted them (sizes[0] the
         -- pair requests, sizes[3] the manifolds): the manifold buckets and the floor narrowphase.
         , .ifThen (eq (v "phase") (u 3))
             ([ let1 U "plo" (call "int" [.index (v "sizes") (u 5)]), let1 U "phi" (call "int" [.index (v "sizes") (u 6)]) ]
               ++ pairPass true) []
         , .ifThen (eq (v "phase") (u 4))
             [ let1 U "ncount" (call "int" [.index (v "sizes") (u 1)])
             , let1 U "manBase" (v "ncount" + u 2)
             , let1 U "nman" (call "int" [.index (v "sizes") (u 3)])
             , .ifThen (eq (u 1) (u 1)) manifoldBuckets []
             , set (v "npair") (call "int" [.index (v "sizes") (u 0)]) ] []
         , .ifThen (eq (v "phase") (u 4)) (floorPass ++ [set (.index (v "sizes") (u 7)) (v "npair")]) []
         , .ifThen (eq (v "phase") (u 2))
             [ set (v "npair") (call "int" [.index (v "sizes") (u 7)])
             , forI "r" (call "int" [.index (v "sizes") (u 5)]) (call "min" [call "int" [.index (v "sizes") (u 6)], v "npair"]) (record false)
             , forI "r" (call "max" [call "int" [.index (v "sizes") (u 5)], v "npair"]) (call "int" [.index (v "sizes") (u 6)]) (record true) ] [] ] }

def contactsModule : SlangShaderModule :=
  { globals := [ bnd 0 "request" (.rwBuf F), bnd 1 "oldRange" (.rwBuf U), bnd 2 "rotation" (.roBuf F),
                 bnd 3 "old" (.roBuf F), bnd 4 "out" (.rwBuf F), bnd 5 "sizes" (.rwBuf U), bnd 6 "params" (.roBuf F),
                 bnd 7 "floorIn" (.roBuf F4), bnd 8 "oldFloor" (.roBuf U), bnd 9 "floorOut" (.rwBuf U),
                 bnd 10 "pairIds" (.roBuf U), bnd 11 "pairIn" (.roBuf F4), bnd 12 "oldMan" (.roBuf U),
                 bnd 13 "newMan" (.rwBuf U), bnd 14 "poly" (.rwBuf F),
                 bnd 15 "manOut" (.rwBuf U), bnd 16 "manCur" (.rwBuf U), bnd 17 "speculate" (.roBuf F) ]
    functions := [rotateFn "rotate" false, rotateFn "rotateInverse" true, buildFn] }

end AvbdSlang

# GuestRV frontier record

The frontier-learning record of GuestRV's growth (the `frontier-learning` skill): what each iteration tried, whether
frontier success rose, what was kept. The judge is the RISC-V specification through sail-riscv 0.12, with Spike as a
second opinion.

## Iteration 1 — Zve64x, first levels (pre-registered 2026-12-19, before any vector code)

- Machine: Zve64x with VLEN 128 and ELEN 64 (`zve64x_zvl128b`), Zicsr for the vector CSRs only, a user-mode hart.
  Tail and mask elements stay undisturbed, which the agnostic policies allow; sail is configured as above
  (`host/sail-rv64iv.json`).
- Levels: `config` (vsetvli, vsetivli, vsetvl with legal and reserved vtypes; vl, vtype, vlenb, vxrm, vxsat, vcsr
  read and written), `load-store` (unit-stride vle and vse at every EEW, masked and not), `arith` (vadd, vsub, vrsub,
  vand, vor, vxor, vmin, vmax and their unsigned forms; .vv, .vx, .vi), `shift` (vsll, vsrl, vsra), `compare` (vms*,
  vmerge, vmv.v), `reduce` (vred*, vmv.x.s, vmv.s.x).
- Seeds: 8 a level, each one SEW and LMUL situation: e8 m1, e16 m2, e32 m4, e64 m8, e8 mf8, e16 mf4, e32 mf2, e64
  m1, with the seed also drawing the program.
- Success, per seed: GuestRV's state at the hart's trap equals sail's: x and v registers, vl, vtype, vstart, vxrm,
  vxsat, every memory word, pc as mepc and the cause as mcause. GuestRV's prints must also equal its Lean gold; a print
  that does not is a printer defect, not a level result.
- Planted defects, one a level, each to be found 8 of 8 before the level's result counts: `config` vl not clamped to
  VLMAX; `load-store` the mask ignored; `arith` vsub's operands swapped; `shift` the shift amount masked to 6 bits at
  every SEW; `compare` vmslt compared unsigned; `reduce` the scalar operand vs1[0] ignored.
- Rule: a level is done at 8 of 8 on a calibrated level. Work goes to the frontier (regret above 0) first, then to
  the next level.

### Amendments before the run (2026-12-19)

- The `config` defect is built as vl one past VLMAX when AVL reaches VLMAX (`vl_off_by_one`), a clamp that is wrong
  rather than missing.
- No program writes a nonzero vstart: sail traps vector arithmetic on one (`vstart.zero_required`), which the spec
  permits, where Spike resumes, so such programs would test the choice, not GuestRV.
- The judge sets the vector state in machine mode (VS Initial, whole-register loads, vsetvl, vxrm, vxsat) and saves
  it in the trap handler (vl, vtype, vstart, vxrm, vxsat, whole-register stores). Spike may disagree only where it
  traps misaligned data, as before, or executes a vector encoding that GuestRV and sail refuse; those harts are
  judged by sail alone and counted.
- Bring-up ran the judge on seeds 1, 2 and 5 of every level and seeds 3 and 4 of `load-store` (128 harts each) and
  fixed what it found, so those seeds are not fresh draws: a masked instruction reading v0 as a vector source is
  reserved (two EEWs for one register) and sail traps it; sail allows v0 as a masked store's data; shifts were taken
  for compares (funct6 above 0x17), skipping their v0 and alignment checks; vcpop.m and vfirst.m, which Zve64x has,
  were refused, and the `reduce` level now generates them.

### Result (2026-12-19, `guestrv_frontier.sh`, 128 harts a seed)

| level | success | regret | planted defect found | counts |
|---|---|---|---|---|
| config | 8/8 | 0 | `vl_off_by_one` 8/8 | yes |
| load-store | 8/8 | 0 | `mask_ignored` 8/8 | yes |
| arith | 8/8 | 0 | `swapped_subtract` 8/8 | yes |
| shift | 8/8 | 0 | `wide_shift_mask` 6/8 | no: uncalibrated |
| compare | 7/8 | 0.125 | `unsigned_less_than` 7/8 | no: uncalibrated |
| reduce | 8/8 | 0 | `reduction_without_scalar` 8/8 | yes |

- `shift`: the defect cannot be seen at SEW 64, where the right mask is 6 bits too (seeds 4 and 8, e64 m8 and e64
  m1). The check was blind there by construction, so the level's 8/8 says nothing.
- `compare` seed 4 (e64 m8): the gold refused the cases, 1002 instructions over 128 harts. With groups of 8 the
  generator's replacement for a v0 base was often v0 again, so masked instructions read v0 as a source and trapped at
  once. A generator defect, not a GuestRV one; the level does not count either way.
- Kept: everything. The frontier is `shift` and `compare`, both for calibration, not for GuestRV.

## Iteration 2 — calibrate shift and compare (pre-registered 2026-12-19, before the changes)

- Changes: the `shift` defect becomes `shift_right_kinds_swapped` (vsrl arithmetic, vsra logical), visible at every
  SEW; the generator's replacement for a v0 group base is a nonzero aligned base.
- Seeds 9 to 16 for every level: the same eight situations in the same order, new programs, none seen in bring-up.
- Success, defects for the other levels, and the rule: as in iteration 1.

### Result (2026-12-19, `FIRST_SEED=9 guestrv_frontier.sh`, 128 harts a seed)

| level | success | regret | planted defect found | counts |
|---|---|---|---|---|
| config | 8/8 | 0 | `vl_off_by_one` 8/8 | yes |
| load-store | 8/8 | 0 | `mask_ignored` 8/8 | yes |
| arith | 8/8 | 0 | `swapped_subtract` 8/8 | yes |
| shift | 8/8 | 0 | `shift_right_kinds_swapped` 8/8 | yes |
| compare | 8/8 | 0 | `unsigned_less_than` 8/8 | yes |
| reduce | 7/8 | 0.125 | `reduction_without_scalar` 8/8 | yes |

- Every level calibrated. `reduce` seed 14 (e32 mf2), hart 4: a random word the generator plants to test reserved
  encodings was `vsuxseg3ei8.v`, an indexed segment store. Zve64x has it, sail runs it, GuestRV refuses it: GuestRV
  implements only unit-stride memory. Not a reduction defect; it is the next frontier, the Zve64x encodings not yet
  implemented (strided, indexed, segment, whole-register, mask and fault-only-first memory; the rest of the integer
  arithmetic), which any random word can reach.
- `guestrv_proof.sh` passes with the vector machine (the rv64i `spec` seeds now run under the Zve64x judge). The
  speed program on the RTX 4090 went from 940 us to 1260 us median: each hart now carries 32 vector registers.
- Kept: everything.

## Iteration 3 — the rest of Zve64x memory (pre-registered 2026-12-19, before the changes)

- The frontier from iteration 2: Zve64x memory encodings GuestRV refuses and sail runs. GuestRV gains them as sail
  0.12 decodes, checks and orders them (`model/extensions/V/vext_mem_insts.sail`): unit-stride, strided and
  indexed (ordered and unordered) with 1 to 8 fields a segment; whole-register loads and stores; vlm.v and vsm.v;
  fault-only-first loads, which trim vl at a fault past element 0. Where sail's checks are stricter than the
  spec's (an indexed load's index group must not overlap its first data group at all) or looser (segment register
  numbers wrap past v31), GuestRV follows sail; Spike refuses some of those, and such harts are judged by sail alone
  and counted.
- New level `memory-modes`: those instructions, with base, stride and index registers set just before each so most
  accesses land in the window and some run off its end. The memory-modes level keeps v16 to v31 as small,
  8-byte-aligned words, so that they make sound indices at every index EEW.
- Seeds 17 to 24 for `memory-modes`, the same eight situations; and seeds 17 to 24 for the six earlier levels,
  which must stay 8/8 with the larger decoder (a regression check, not a frontier).
- Success, per seed, and the rule: as in iteration 1.
- Planted defect for `memory-modes`: `stride_ignored`, strided accesses addressed as unit-stride. The earlier
  levels keep theirs.

### Amendments before the run (2026-12-19)

- Bring-up ran the judge on `memory-modes` seeds 1, 2 and 5 (128 harts each) and fixed what it found, so those
  seeds are not fresh draws. sail reads the mask once, before the first access; a segment load whose fields wrap
  past v31 can overwrite v0 part way, and GuestRV read the live v0. GuestRV now reads a copy taken at the start, as
  it already did for the index group.
- Spike refuses two reserved segment forms that sail runs: registers past v31, and an indexed segment load whose
  later fields overlap the index group (sail checks only the first field against it). Harts that Spike stops on one
  of those are judged by sail alone and counted with the other reserved encodings.
- The generator's random memory words (reserved nf, mew, mop, lumop and sumop) went from one memory instruction in
  8 to one in 64: at one in 8 most harts stopped on an illegal instruction within ten instructions.

### Result (2026-12-19, `FIRST_SEED=17 guestrv_frontier.sh`, 128 harts a seed)

| level | success | regret | planted defect found | counts |
|---|---|---|---|---|
| config | 8/8 | 0 | `vl_off_by_one` 8/8 | yes |
| load-store | 8/8 | 0 | `mask_ignored` 8/8 | yes |
| arith | 8/8 | 0 | `swapped_subtract` 8/8 | yes |
| shift | 8/8 | 0 | `shift_right_kinds_swapped` 8/8 | yes |
| compare | 8/8 | 0 | `unsigned_less_than` 8/8 | yes |
| reduce | 8/8 | 0 | `reduction_without_scalar` 8/8 | yes |
| memory-modes | 8/8 | 0 | `stride_ignored` 8/8 | yes |

- `memory-modes` ran 2853 to 5099 instructions a seed. Spike is the weaker second opinion on this level: it traps
  misaligned data, which odd harts and unaligned strides and indices produce, so 53 to 85 harts a seed were judged
  by sail alone for that reason, and 0 to 6 for a reserved segment form.
- The earlier levels stayed 8/8 with the full memory decoder.
- Kept: everything. Zve64x memory is complete; the next frontier is the integer arithmetic not yet implemented
  (multiply, divide, widening and narrowing, carry, fixed-point and saturating, permutes and mask logic).

## Iteration 4 — integer multiply and divide (pre-registered 2026-12-19, before the changes)

- The frontier from iteration 3: Zve64x's integer multiply, divide and multiply-add, which GuestRV refuses and sail
  runs. GuestRV gains them as sail 0.12 computes them (`model/extensions/V/vext_arith_insts.sail`, MVVTYPE,
  MVVMATYPE, MVXTYPE, MVXMATYPE): vmul, vmulh, vmulhu, vmulhsu, vdivu, vdiv, vremu, vrem, vmacc, vnmsac, vmadd and
  vnmsub, each as .vv and .vx. Zve64x leaves out vmulh, vmulhu and vmulhsu at SEW 64, and sail traps them there.
  MicroC has no divide, so GuestRV divides by shift and subtract over SEW bits; a zero divisor gives a quotient of
  all ones and a remainder equal to the dividend, and signed overflow gives the dividend and 0, as the spec says.
- New level `multiply-divide`: those instructions over random operands, with divisors of 0, 1, -1 and the most
  negative element drawn often enough to happen in every seed.
- Seeds 25 to 32 for `multiply-divide` and for the seven earlier levels (the earlier ones as a regression check).
- Success, per seed, and the rule: as in iteration 1.
- Planted defect for `multiply-divide`: `remainder_sign_from_divisor`, vrem giving its remainder the divisor's sign
  instead of the dividend's.

### Amendments before the run (2026-12-19)

- Bring-up ran the judge on `multiply-divide` seeds 1, 2 and 3 (128 harts each): no differences, and the planted
  defect refused on all three. Spike runs a masked instruction that reads v0 as a vector source, which the spec
  reserves and sail traps; those harts are judged by sail alone, as on the earlier levels.

### Result (2026-12-19, `FIRST_SEED=25 guestrv_frontier.sh`, 128 harts a seed)

| level | success | regret | planted defect found | counts |
|---|---|---|---|---|
| config | 8/8 | 0 | `vl_off_by_one` 8/8 | yes |
| load-store | 8/8 | 0 | `mask_ignored` 8/8 | yes |
| arith | 8/8 | 0 | `swapped_subtract` 8/8 | yes |
| shift | 8/8 | 0 | `shift_right_kinds_swapped` 8/8 | yes |
| compare | 8/8 | 0 | `unsigned_less_than` 8/8 | yes |
| reduce | 8/8 | 0 | `reduction_without_scalar` 8/8 | yes |
| memory-modes | 7/8 | 0.125 | `stride_ignored` 8/8 | yes |
| multiply-divide | 6/8 | 0.25 | `remainder_sign_from_divisor` 6/8 | no |

- `memory-modes` seed 25 found a real defect, in code earlier iterations passed. A misaligned store that starts in
  the window and runs past its end: sail splits it into naturally aligned pieces, lowest address first, writes the
  pieces below the end and then faults; GuestRV checked the whole access first and wrote nothing. One hart of 128
  (vsse64.v at e8, stride 6, its last element 6 bytes from the end). The same holds for scalar stores, which no
  seed had caught.
- `multiply-divide` seeds 28 and 32 (SEW 64) are generator failures: 761 and 824 instructions over 128 harts,
  below the gold's floor, because a quarter of the generator's multiply draws are vmulh, vmulhu and vmulhsu, which
  Zve64x leaves out at SEW 64 (102 of the 128 harts stopped on one). The other six seeds ran 3614 to 7310
  instructions with no differences, and the planted defect was refused on all six.
- Kept: multiply and divide, and the level. Next (iteration 5): the store fix and a generator that draws the high
  multiplies rarely at SEW 64.

## Iteration 5 — stores past the window's end, and SEW 64 multiplies (pre-registered 2026-12-19, before the changes)

- A store that starts in the window and runs past its end writes its bytes below the end, then faults, for scalar
  and vector stores alike (sail's split of a misaligned access, lowest address first). One that starts below the
  window writes nothing.
- The `multiply-divide` generator draws vmulh, vmulhu and vmulhsu at SEW 64 one time in 16 of what it otherwise
  would, so they are still tried and refused.
- Seeds 33 to 40 for all eight levels. Success, per seed, and the rule: as in iteration 1; the planted defects as in
  iteration 4.

### Result (2026-12-19, `FIRST_SEED=33 guestrv_frontier.sh`, 128 harts a seed)

| level | success | regret | planted defect found | counts |
|---|---|---|---|---|
| config | 8/8 | 0 | `vl_off_by_one` 8/8 | yes |
| load-store | 8/8 | 0 | `mask_ignored` 8/8 | yes |
| arith | 8/8 | 0 | `swapped_subtract` 8/8 | yes |
| shift | 8/8 | 0 | `shift_right_kinds_swapped` 8/8 | yes |
| compare | 7/8 | 0.125 | `unsigned_less_than` 8/8 | yes |
| reduce | 8/8 | 0 | `reduction_without_scalar` 8/8 | yes |
| memory-modes | 8/8 | 0 | `stride_ignored` 8/8 | yes |
| multiply-divide | 8/8 | 0 | `remainder_sign_from_divisor` 8/8 | yes |

- `multiply-divide` is 8/8 with SEW 64 in two of its seeds, and memory-modes is 8/8 with the store fix.
- `compare` seed 34 failed on a judge gap, not on GuestRV: sail and GuestRV agree, Spike differs. The hart ran
  vmsleu.vx v1, v0, x1 at e16m2, a mask destination that overlaps the upper register of its source group, which
  the spec reserves. Spike traps it; sail's compare checks (`vext_vm_insts.sail`, VXCMPTYPE) do not look at that
  overlap and run it, and GuestRV follows sail. The generator meant never to draw it, but in the .vx and .vi forms
  it compared vd with the scalar register or immediate field as if it were vs1.
- A second reviewer, the local Qwen4-35B-A3B (QEngine, 1M context, the 3090 and the 4090), read GuestRV.lean
  against the sail source twice. On multiply and divide it made three claims; all three were wrong (one was the
  planted defect, one miscounted which register a .vv operand reads, one assumed an element write could reach a
  later element). On loads and stores at the window's edges it found no discrepancy and listed 14 cases it checked,
  which agree with the store fix.

## Iteration 6 — reserved mask overlaps in the judge (pre-registered 2026-12-19, before the changes)

- The judge: a hart whose Spike run stops with an illegal instruction on a compare (OPIVV, OPIVX or OPIVI funct6
  0x18 to 0x1f) whose mask destination overlaps a source group past that group's first register, a form the spec
  reserves and sail runs, is judged by sail alone and counted with the other reserved encodings.
- The generator: the .vx and .vi compare forms no longer treat their scalar field as a vector source, so they
  draw the reserved overlap only as often as the .vv form does.
- Seeds 41 to 48 for all eight levels; success, the rule and the planted defects as in iteration 5.

### Result (2026-12-19, `FIRST_SEED=41 guestrv_frontier.sh`, 128 harts a seed)

| level | success | regret | planted defect found | counts |
|---|---|---|---|---|
| config | 8/8 | 0 | `vl_off_by_one` 8/8 | yes |
| load-store | 8/8 | 0 | `mask_ignored` 8/8 | yes |
| arith | 7/8 | 0.125 | `swapped_subtract` 8/8 | yes |
| shift | 8/8 | 0 | `shift_right_kinds_swapped` 8/8 | yes |
| compare | 8/8 | 0 | `unsigned_less_than` 8/8 | yes |
| reduce | 8/8 | 0 | `reduction_without_scalar` 8/8 | yes |
| memory-modes | 8/8 | 0 | `stride_ignored` 8/8 | yes |
| multiply-divide | 8/8 | 0 | `remainder_sign_from_divisor` 8/8 | yes |

- `arith` seed 46 failed on the next frontier, as reduce seed 14 did in iteration 2: a random 32-bit word drawn as
  a reserved instruction was vwmaccsu.vx (OPMVX funct6 0x3f), a widening multiply-add Zve64x has. GuestRV refuses
  it, sail runs it.
- Kept: the judge's mask-overlap rule and the generator fix. The next frontier is widening and narrowing.

## Iteration 7 — widening and narrowing (pre-registered 2026-12-19, before the changes)

- The frontier from iteration 6: Zve64x's widening and narrowing integer instructions, which GuestRV refuses and
  sail runs. GuestRV gains them as sail 0.12 checks and computes them (`vext_arith_insts.sail` WVVTYPE, WVTYPE,
  WMVVTYPE, WVXTYPE, WXTYPE, WMVXTYPE, NVSTYPE, NXSTYPE, NISTYPE, VEXTTYPE; `vext_red_insts.sail` RIVVTYPE):
  vwaddu, vwadd, vwsubu, vwsub (.vv, .vx, .wv, .wx), vwmulu, vwmulsu, vwmul, vwmaccu, vwmacc, vwmaccsu
  (.vv, .vx) and vwmaccus.vx; vnsrl and vnsra (.wv, .wx, .wi); vzext and vsext (.vf2, .vf4, .vf8); vwredsumu and
  vwredsum. Every widening or narrowing form is reserved at SEW 64 and at LMUL 8, and the register-overlap rules
  follow sail's `valid_reg_overlap` and `valid_src_overlap`.
- New level `widen-narrow`: those instructions over random and edge operands (0, 1, -1, the most negative
  element), with destinations that overlap their sources in the allowed and the reserved ways.
- Seeds 49 to 56 for `widen-narrow` and for the eight earlier levels (the earlier ones as a regression check).
- Success, per seed, and the rule: as in iteration 1.
- Planted defect for `widen-narrow`: `signed_widening_zero_extends`, vwadd and vwsub (all four forms)
  zero-extending their narrow operands instead of sign-extending them.

### Amendments before the run (2026-12-19)

- Bring-up ran `widen-narrow` seeds 1 to 8 (128 harts each): no differences, but the planted defect was found on
  6 of 8. It missed seeds 4 and 8, whose situations are SEW 64, where every widening add and subtract is reserved
  and never runs. The defect now also makes vsext zero-extend (vsext is a signed widening too, and runs at SEW 64),
  so it can be seen in every situation; rerun on seeds 1 to 8, it was found 8 of 8, still with no differences.

### Result (2026-12-19, `FIRST_SEED=49 guestrv_frontier.sh`, 128 harts a seed)

| level | success | regret | planted defect found | counts |
|---|---|---|---|---|
| config | 7/8 | 0.125 | `vl_off_by_one` 8/8 | yes |
| load-store | 8/8 | 0 | `mask_ignored` 8/8 | yes |
| arith | 7/8 | 0.125 | `swapped_subtract` 8/8 | yes |
| shift | 8/8 | 0 | `shift_right_kinds_swapped` 8/8 | yes |
| compare | 7/8 | 0.125 | `unsigned_less_than` 7/8 | no |
| reduce | 8/8 | 0 | `reduction_without_scalar` 8/8 | yes |
| memory-modes | 8/8 | 0 | `stride_ignored` 8/8 | yes |
| multiply-divide | 8/8 | 0 | `remainder_sign_from_divisor` 8/8 | yes |
| widen-narrow | 8/8 | 0 | `signed_widening_zero_extends` 8/8 | yes |

- `widen-narrow` passed on all eight seeds with no differences from sail or Spike, and the planted defect was
  refused on all eight.
- `config` seed 53 and `arith` seed 55 failed on the next frontier, as in iterations 2 and 6: a random 32-bit word
  drawn as a reserved instruction was a fixed-point instruction Zve64x has, vasubu.vv (OPMVV funct6 0x0a) on
  config, vnclip.wx (OPIVX funct6 0x2f) on arith. GuestRV refuses them, sail runs them. One hart of 128 each.
- `compare` seed 52 (SEW 64, LMUL 8) is a generator failure: 1012 instructions over 128 harts, below the gold's
  floor of 1024. The generator draws vmerge's and vmv.v's vs1 independently of the operand form, so the .vv forms
  mostly take a scalar register number as vs1, which at LMUL 8 is a misaligned group: 96 of the 128 harts stopped on
  one. The same fault was fixed for the other integer instructions in iteration 6. With the gold refusing the
  cases, the planted defect had nothing to be compared against.
- Kept: widening and narrowing, and the level. Next (iteration 8): the generator fix, and fixed-point arithmetic.

## Iteration 8 — fixed-point arithmetic, and vmerge's operand (pre-registered 2026-12-19, before the changes)

- The frontier from iteration 7: Zve64x's fixed-point instructions, which GuestRV refuses and sail runs. GuestRV
  gains them as sail 0.12 computes them (`vext_arith_insts.sail` VVTYPE, VXTYPE, VITYPE, MVVTYPE, MVXTYPE,
  NVTYPE, NXTYPE, NITYPE; `get_fixed_rounding_incr`, `unsigned_saturation`, `signed_saturation`): vsaddu,
  vsadd (.vv, .vx, .vi), vssubu, vssub (.vv, .vx), vsmul (.vv, .vx; reserved at SEW 64 in Zve64x), vssrl, vssra
  (.vv, .vx, .vi), vnclipu, vnclip (.wv, .wx, .wi), and vaaddu, vaadd, vasubu, vasub (.vv, .vx), rounding by vxrm
  and setting vxsat when they saturate.
- One place where sail 0.12 and Spike disagree: sail's vssubu returns 0 on underflow without setting vxsat; Spike
  sets it (and upstream sail has since changed to set it). GuestRV follows the reference machine it is judged by,
  sail 0.12, bug for bug, not the spec's prose. The judge takes sail alone on a hart whose program holds a vssubu,
  when vxsat is the only word Spike and sail disagree on; it counts those harts.
- The generator: vmerge's and vmv.v's vs1 follows the operand form, a vector group for .vv, as iteration 6 did for
  the other integer instructions (the cause of iteration 7's compare seed 52).
- New level `fixed-point`: those instructions over random and edge operands, with vxrm and vxsat written by csrwi
  between them.
- Seeds 57 to 64 for `fixed-point` and the nine earlier levels (the earlier ones as a regression check).
- Success, per seed, and the rule: as in iteration 1.
- Planted defect for `fixed-point`: `rounding_mode_ignored`, every fixed-point rounding done to nearest-up (vxrm 0)
  whatever vxrm holds.

### Amendments before the run (2026-12-19)

- Ruling (operator): prefer the reference machines, bug for bug, over the spec's prose. GuestRV follows sail 0.12's
  vssubu; the judge's rule is as written above.
- Bring-up ran `fixed-point` seeds 1 to 8 (128 harts each). Spike's vxsat from a vssubu underflow reached x
  registers and memory through csrrwi reading vcsr or vxsat. The level's csrwi now reads nothing back (rd x0), so
  the difference stays in vxsat, the only word the judge's rule allows it in.
- Seed 4 (SEW 64, LMUL 8) ran short: the narrowing clips are reserved there and the generator drew them as often as
  anywhere. They are now drawn one time in 16 as often there, as vsmul is at SEW 64.
- Seed 6 found an instruction on the frontier: vmv1r.v to vmv8r.v (OPIVI funct6 0x27, which vsmul's .vv and .vx
  share), drawn as the form vsmul lacks. GuestRV gains it as sail runs it: vm 1, a size of 1, 2, 4 or 8 registers,
  both groups aligned, the whole registers copied.
- Rerun on seeds 1 to 8 with those changes: no differences on 8 of 8, the planted defect found 8 of 8.

### Result (2026-12-19, `FIRST_SEED=57 guestrv_frontier.sh`, 128 harts a seed)

| level | success | regret | planted defect found | counts |
|---|---|---|---|---|
| config | 8/8 | 0 | `vl_off_by_one` 8/8 | yes |
| load-store | 8/8 | 0 | `mask_ignored` 8/8 | yes |
| arith | 8/8 | 0 | `swapped_subtract` 8/8 | yes |
| shift | 8/8 | 0 | `shift_right_kinds_swapped` 8/8 | yes |
| compare | 8/8 | 0 | `unsigned_less_than` 8/8 | yes |
| reduce | 8/8 | 0 | `reduction_without_scalar` 8/8 | yes |
| memory-modes | 8/8 | 0 | `stride_ignored` 8/8 | yes |
| multiply-divide | 8/8 | 0 | `remainder_sign_from_divisor` 8/8 | yes |
| widen-narrow | 8/8 | 0 | `signed_widening_zero_extends` 8/8 | yes |
| fixed-point | 8/8 | 0 | `rounding_mode_ignored` 8/8 | yes |

- Every level, all 80 seeds, with no differences, and every planted defect refused on all eight of its seeds. No
  random word found a further instruction on the frontier this time. The judge took sail alone on 27 harts for the
  vssubu vxsat rule.
- Kept: fixed-point arithmetic, whole-register moves, the level, the vmerge fix and the judge's vssubu rule.

## Iteration 9 — carry and mask instructions (pre-registered 2026-12-19, before the run on seeds 65 to 72)

- The frontier: Zve64x's add-with-carry and mask instructions, which GuestRV refused and sail runs. GuestRV gains them
  as sail 0.12 computes and checks them (`vext_vm_insts.sail` VVMTYPE, VVMCTYPE, VVMSTYPE and the VX and VI
  forms; `vext_mask_insts.sail`): vadc and vsbc (masked only, carry or borrow from v0, destination not v0), vmadc and
  vmsbc (with or without a carry in, the carry out written as a mask), the mask logical instructions (vmand, vmnand,
  vmandn, vmxor, vmor, vmnor, vmorn, vmxnor; vm 1 only), vmsbf, vmsif and vmsof (destination not the source), viota
  (destination group aligned, not the source) and vid (vs2 field 0). viota and vmsbf read their source mask from a
  copy taken first, as sail reads it whole.
- Two new levels: `carry` (the four carry instructions, all operand forms, over edge elements) and `mask` (the mask
  instructions with vcpop and vfirst, one in 256 breaking a rule: a masked logical, a destination equal to the
  source, or a VMUNARY0 selector Zve64x lacks).
- Planted defects: `carry_in_ignored` (vadc and vmadc add no carry from v0) for `carry`, `iota_inclusive` (viota
  counts the element's own bit) for `mask`.
- Seeds 65 to 72 for the two new levels and the ten earlier ones. Success, per seed, and the rule: as in iteration 1.

### Amendments before the run (2026-12-19)

- This section is written after the bring-up on seeds 1 to 8, which shaped the generator and the judge as follows.
- Rule-breaking draws at one in 32 stopped most mask harts within 30 instructions; they are one in 256 now, and vadc
  or vsbc unmasked one in 128.
- Spike refuses a viota whose source lies inside its destination group past the first register; sail refuses only a
  source equal to the destination. The spec reserves it, so the judge's reserved-overlap rule now takes sail alone
  there, and for vmadc and vmsbc whose mask destination overlaps a source group past its first register, as for
  compares; it counts those harts.
- Spike runs vadc and vmadc with v0 as a source of a masked form; sail refuses it (the spec reserves reading v0 at two
  widths). The judge's existing rule already takes sail alone at a vector instruction GuestRV refuses. At LMUL 8 the
  generator drew v0 as a source one time in 13 and most carry harts stopped there; the masked carry instructions now
  keep v0 out of their sources except one time in 64.
- Bring-up result with those changes: `carry` and `mask` 8/8 with no differences from sail, the planted defects found
  8/8 each.

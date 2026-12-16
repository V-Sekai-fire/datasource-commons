# hidama spike logbook

A lab notebook for the de-risking spikes. One entry per experiment: hypothesis, apparatus,
procedure, raw observation, result, and any correction to the design-of-record. Each spike has a
globally-unique serial from `docs/rfd/SERIALS.md` (site 5, arc `1.3.6.1.4.1.66606.1.5`); its
apparatus lives under `spike/<serial>-<slug>/` and is re-runnable.

Append-only. Newest last. Durations ISO 8601.

---

## 2026-11-29 — RFD66606-5002 — R1: libriscv suspend/resume under the JIT

**Hypothesis.** A RISC-V guest can suspend at an `ECALL`, hand control to the host for one
storage op, and resume at the saved PC with registers + PC + instruction counter preserved —
under the binary translator (JIT), not only the interpreter. (The load-bearing assumption of
`docs/design/stored-procs-under-flow-engine.md`.)

**Apparatus.** `spike/5002-r1-libriscv/` — freestanding integer-only RV64 guest over vendored
libriscv (`~/fire/6-datasource/libriscv`, rev `0d897923`); host harness runs it under interpreter
and JIT and checks suspend/resume, interpreter≡JIT parity, reproducibility, and sliced metering.
clang 22 cross-compiles the guest; `ld.lld` links it. `build.sh` is the apparatus.

**Procedure + observations.**
- First JIT run FAILED one check: `tcc: error: mprotect failed` — libriscv's in-process libtcc JIT
  is blocked by SELinux W^X on Fedora, and it silently fell back to the interpreter
  (`is_binary_translation_enabled()` = false).
- **Correction / fix:** disabled libtcc (`RISCV_LIBTCC=OFF`) and used the emit-C → `clang` → `.so`
  → `dlopen` backend — which is the backend the design prefers anyway (auditable, reproducible),
  and loads executable code from a file so SELinux does not block it.
- Re-run: JIT active confirmed; translator invoked `clang -O2 -shared ...`; guest did **1496**
  ECALL suspend/resume cycles through translated code; instruction counter monotonic 15 → 21798;
  final result `32423530`; interpreter ≡ JIT byte-identical host-call stream + final state;
  reproducible; 256-instruction slicing reproduced the unsliced result.

**Result: PASS.** R1 mechanism holds under the JIT. The emitted C (`evidence/translated.c`,
`do_syscall`) shows the counter being written back to the heap `Machine` before the host-call and
control returning on `stop()` — so the mechanism is visible, not just behavioural.

**Still owed (not this spike):** drive suspend/resume from a real Flow `ACTOR` `wait()`; in-sim
BUGGIFY guest determinism under `fdbserver -r simulation` (the remaining half of U3).

---

## 2026-11-29 — RFD66606-5003 — U2: emitter output through the actor compiler

**Hypothesis.** The stock Flow actor compiler accepts the four emitter-output "sugars"
(await→`wait`, retry→status loop, choose→`select`, handle-FFI) with no new syntax, and rejects
malformed output.

**Apparatus.** `spike/5003-emitter-actorcompiler/` — three hand-written representative probes
(`emit_ok`, `emit_return_in_loop`, `emit_bad`) and `run.sh`, which takes BOTH the fork's compilers
from the same ref and diffs their output. Needs mono+mcs and python3; no FDB build.

**Procedure + observations.**
- Built the C# actorcompiler (`flow/actorcompiler/*.cs`) with `mcs`. All four actors in `emit_ok`
  compiled; `emit_bad` → `error FAC1000: Actor missingReturn fails to return a value`.
- **Correction to the handoff:** (a) "FAC1000" is real — it is the actor compiler's *universal*
  error code, not a specific rule; (b) the handoff's "no `return` inside a compound stmt → FAC1000"
  is wrong: `emit_return_in_loop` (a `return` from inside a `loop`) compiles cleanly (the compiler
  has explicit `loopDepth` machinery for exactly this). The real invariant the emitter lint should
  mirror is "every emitted ACTOR returns a value" (and the choose/when and break/continue rules).
- **Correction to my own first pass (user was right):** the fork `main` was force-updated to
  `865819b29` and carries a **Python** port, `flow/actorcompiler_py` (invoked
  `python3 -m flow.actorcompiler_py in out`); my worktree was on an older branch
  (`hidama-sim-spike`, `f61eaebf6`) that predates it. The port is a hand-written tokenizer/parser
  (`BracketParser`/`AngleBracketParser`/`ActorParser`) — **no libclang**.
- Ran both compilers from `v-sekai-fire/main` over the probes. After normalizing the output path
  that `#line N "path"` legitimately embeds, C# and Python output is **byte-identical** on both
  good probes; both reject `emit_bad` with `FAC1000` (Python appends `(line 12)` to the message — a
  diagnostic-format delta the port's `parity.sh` would flag on stderr).

**Result: PASS.** The emitter sugars survive the actor compiler, and the Python port is at
content-parity with the C# compiler. `flow/actorcompiler_py/parity.sh` is the CI oracle.

**Open:** the design-of-record (`docs/hidama-design.md` l.367 "the actorcompiler is C#")
predates the Python port and needs updating; `clang -fsyntax-only` of the generated
`.g.cpp` against the fork's flow headers not yet run here (needs the fdbclient/flow include tree).

---

## 2026-11-29 — Decisions

- **libclang is a non-goal** (owner), for code generation and for binding extraction. The emitter
  emits text from the typed Lean AST; the actor compiler and the host-call catalog are hand-written.
  libclang cannot parse `ACTOR`/`wait`/`choose` syntax regardless. Recorded in
  `docs/hidama-design.md` Non-goals. The proposed RFD66606-5005 libclang host-call
  binding extractor is dropped before allocation.
- **Actor compiler = the fork's Python port** `flow/actorcompiler_py` (U2 / 5003): build needs no C#
  toolchain; the C# compiler stays only as the `parity.sh` oracle.

---

## 2026-11-29 — RFD66606-5004 — U3: float vs fixed-point determinism

**Hypothesis.** Float guest logic is non-deterministic across toolchain/flag changes; fixed-point
is immune; and float use is detectable for a lint.

**Apparatus.** `spike/5004-float-determinism/` — `dot.c` compiled twice differing only in FP flags;
plus RV64 float/integer/soft-float guests inspected with `llvm-objdump`/`llvm-nm`.

**Observations.**
- Float dot diverged: `-ffp-contract=off` → `bits=40c388000000287a`; `-ffast-math` →
  `bits=40c3880000000287`. Fixed-point dot identical (`9758354334600`) across both.
- Hardware-float guest: 3 F/D opcodes; integer guest: 0 → opcode lint has a clean signal.
- **Soft-float question (owner):** "if the JIT uses standard-library soft-floats, will it work?"
  Yes — a soft-float guest is integer-only (0 F/D opcodes, imports `__adddf3 __muldf3 __fixdfsi`),
  so it inherits 5002's interpreter≡JIT bit-reproducibility; it is deterministic. BUT the opcode
  lint misses it (0 F/D opcodes) — the design's **float/libm symbol-import lint** is the control
  that catches it. Both controls are needed.

**Result: PASS.** The determinism controls are justified (float diverges, fixed-point doesn't) and
enforceable (opcodes for hardware float, symbol imports for soft-float).

**Still owed:** running a guest under `fdbserver -r simulation` with BUGGIFY (U3's in-sim half).

---

## 2026-11-29 — RFD66606-5005 / 5006 — U4 & R3: transport decisions

Not runnable spikes; recorded as findings in `docs/rfd/5005-quic-in-flow.md` and
`docs/rfd/5006-transport-in-sim.md`.

- **U4 (5005):** keep QUIC/HTTP-3 external (C `ngtcp2`+`nghttp3` at a stateless gateway). Flow's
  simulator has deterministic UDP but no QUIC lib and stubbed in-sim TLS; bringing QUIC under Sim2
  buys no coverage of hidama's own logic. In-sim RPC stays on Flow TCP `IConnection`.
- **R3 (5006):** the failover workload is driven by in-sim Flow request streams, so lease hand-off,
  fencing and durable-event idempotency are inside Sim2 and seed-reproducible; the external QUIC
  path is tested out-of-sim via the Fly.io crash-fault deploy.

Both reopen only if a failure mode lives in the transport↔failover interaction (e.g. a request
retried over a migrated QUIC connection double-applying across a lease hand-off).

---

## 2026-11-29 — RFD66606-5007 — in-sim BUGGIFY determinism

HidamaWorkload runs seed-reproducibly under a locally built fdbserver: seed 12345 → Unseed 82409,
99999 → 44959, each reproduced across two runs, diverging across seeds. Re-establishes the
simulator-determinism foundation on a local build. See `spike/5007-insim-determinism/` (also carries
the FDB 7.3 / Fedora-44 build recipe). PASS.

## 2026-11-29 — RFD66606-5008 — R2 zone-authority lease / fencing / failover

`ZoneFailoverWorkload` (pure Flow): competing instances contend a version-fenced ETNF lease and emit
idempotency-keyed durable events under BUGGIFY. seed 12345 → Unseed 5311, 99999 → 36564, each
reproduced; **0 assertion failures** — `check()` confirmed no two owners ever share a lease version
(fencing / single-writer held). In the resolved model the lease is an *authority* REBAC relation
(RFD 2200). PASS. Follow-on: register the zone host as a true simulated process for MachineAttrition.

## 2026-11-29 — RFD66606-5009 — hardware-float guest determinism under the JIT

Owner asked: if we're careful, is a hardware-float guest deterministic? A double-math zone tick
(FMA-prone `a*b - c*d`) built rv64gc/lp64d, run under libriscv's interpreter and clang-.so JIT:
bit-identical (`c1c050524203b421`), interp≡JIT, reproducible. So within one pinned libriscv +
clang-flags build, hardware float is deterministic — soft-float is the fallback (no runtime shipped
on the drive). The drive's riscv64 sysroot libgcc is lp64d (hardware), so soft-float linking isn't
available here. PASS (with the pin-the-toolchain caveat).

## 2026-11-29 — RFD66606-5010 — RISC-V (RV64I) interpreter as a Flow ACTOR

The pivot: write the VM in Flow. `FlowRV.actor.cpp` interprets a register-only RV64I guest; its ECALL
is a `wait()` in the actor loop (so **R1 dissolves** — guest state is actor state, no native unwind),
and the whole VM is **Sim2-deterministic by construction** (no pinned-toolchain dance). Result ==
independent C++ reference (`11139`); seed 12345 → Unseed 32023, 99999 → 85856, reproduced; 0 asserts.
So hidama's authoritative zone VM can be a Flow interpreter; the libriscv JIT is reserved for the
client/dirty tier. PASS. Follow-on: full RV64 + ELF loader + memory arena; perf.

## 2026-11-29 — Architecture resolved (this session)

One guest substrate (RISC-V), two hosts: **hidama** runs *authoritative* zones as a Flow RISC-V
interpreter (5010, deterministic); **clients/personas** run guests on the libriscv JIT in
godot-sandbox (speed, dirty). Personas (players/NPCs/agents) are clients, not stored procs. The zone
**relay only routes** (RFD 2493, trustless plain-C). **Ownership vs authority are distinct REBAC
relations** (RFD 2200), checked in the strict-serializable commit — the referee is the store, not a
server sim. Erlang-NIF split: well-behaved guests (on-reactor, metered, pinned) vs dirty guests
(off-reactor, predicted, result-as-durable-event; no determinism needed). Reduce non-sandbox Flow to
the interpreter + host-call shim + relay. For any engine-level rewrite: Lean4 + shader-slang.

---

## 2026-11-29 — RFD66606-5011 — Flow RISC-V interpreter does real FDB storage

Closes R-INT-STORAGE (the top open risk of the resolved architecture). `FlowRVStore.actor.cpp`
extends the 5010 interpreter so the guest's ECALLs drive the Storage contract against the ambient
FDB transaction: op 20 set (sync), op 21 commit (`wait(tr.commit())`), op 22 get (`wait(tr.get)` →
write-back). A register-only guest sets 16 keys (i → 3i+1), commits, reads them back and sums.
seed 12345 → Unseed 41220, 99999 → 50950, each reproduced; Report=Expect=376, Present=16 (keys
actually committed to the simulated FDB), 0 asserts. So the authoritative-zone storage host-call
path works end to end under the simulator: ECALL = wait() on a real FDB future, deterministic.
Follow-on: range/atomic ops, the 5008 lease as the authority guard on commit, full RV64 + ELF.

## 2026-11-30 — RFD66606-5012 — commit-path scaling: what bounds single-row commits/s

**Hypothesis.** Commit throughput scales with commit-path role counts (commit proxies / resolvers /
logs) — the quantity the Lean/MiniZinc sizing model provisions — not with CPU, client count, or raw
node count. Batching rows per commit is a non-goal, so this is purely the single-row commit rate.

**Apparatus.** `spike/5012-commit-scaling/` — local rootful podman, fly-spike FDB 7.4.10 image as N
single-process memory-engine TLS nodes; `commit_gen.py` (multi-process, write-only, one single-row
commit per tx); `run.sh`/`client_scale.sh`. $0 (no Fly).

**Observations.** 3 nodes: one client peaked ~3,071 commits/s with nodes ≤26% CPU, `limited_by=workload`;
the client container was the first limit (157% CPU). 4 clients at once (384 in-flight): aggregate **2,214
commits/s — no gain**, nodes ~10% CPU, latency p50 11→65ms / p99 17→320ms. FDB recruited **1 commit
proxy + 1 resolver** on 3 processes; `configure commit_proxies=3 resolvers=3 logs=3` could not add proxies
(stayed 1) — not enough process slots.

**Result: PASS (hypothesis confirmed, structurally).** Flat throughput + idle nodes + inflating latency =
a serialized commit pipeline. The binding constraint is commit-proxy/resolver/log count, matching the
model's `n_cp`/`n_res`/`n_tlog`. Node/process count matters only as slots to recruit more commit-path
roles. Calibrating the `µ_cp` slope (commits/s per commit proxy) needs ≥3 commit proxies hosted on
enough processes AND distributed clients to saturate them; deferred to stay at $0. Model structure in
`spec/Hidama/Scaling.lean` + `spec/scaling.mzn` stands; the knob is `configure commit_proxies=`.

## 2026-11-30 — RFD66606-5012 (cont.) — real-Fly 6PN whack-a-mole + doc consolidation

On a low-latency Fly 6PN cluster (6× perf-4x, 24 procs via the multi-process entrypoint; 2 async MMO
VR-player clients = 600 committers) the commit path IS whackable, unlike the local bridge: escalating
cp=1→4 took commits/s 796→2,680 (3.4×) and p99 9,109ms→273ms (33×). Plateau ~2,700 at cp=4 (cp=6
regresses, storage starved on 24 procs); the next limit is offer-bound (2 clients). `performance_
limited_by` read `workload` throughout — ratekeeper-not-throttling, not "unlimited"; the mole showed as
p99. Slope validates the model's structure (`min(n_cp·µ_cp,…)`); absolute µ_cp stays a planning
constant until more committers saturate the proxies. Rationale consolidated into
`docs/design/commit-scaling.md` (sizing model, whack-a-mole→sequencer/hot-key wall, oversubscription,
why 400K is per-logical-DB); spike README trimmed to the experiment log. Fly app auto-destroyed.

## 2026-11-30 — RFD66606-5012 (cont.) — GRV-path whack-a-mole

Round 2 whacks the GRV path left un-scaled in round 1. Fixed cp=4 res=2 log=3, doubled to 4 clients /
1,600 VR-player committers, scaled grv_proxies 1→4→8: commits/s 2,084 → 5,370 → 5,204, p99 6,307ms →
393ms → 451ms. GRV 1→4 = 2.6× throughput, 16× lower p99, breaking round 1's ~2,700 plateau — the
plateau was GRV-starved, as RFD §"400K" ("a scaled GRV path") predicts. Knee at grv=4 (grv=8 co-starves
on 24 procs). Two rounds together: 796 → 5,370 commits/s, p99 9s → ~400ms, from commit proxies + GRV.
Still offer/committer-bound beyond that; sequencer/hot-key wall unreached. Fly app auto-destroyed.

## 2026-11-30 — RFD66606-5012 (cont.) — committer-tier round + terminology fix

Round 3 (committer ladder, cp=4 grv=4 res=4 log=4): 2 clients→867, 4→4,012, 6→5,953 commits/s, busiest
node only 36% CPU at 2,400 flat-out players. Throughput tracks committers; the store is not the limit —
the mole has walked up to the committer/zone-sim tier, i.e. the M2 logic-database milestone (store
scales per RFD; sim tier is the next thing to build). Terminus of the whack-a-mole reached.
Terminology corrected in docs/design/commit-scaling.md: zone = world instance; shard = collection of
zones = one logical DB (one FDB key-prefix); FDB storage shards are separate auto-managed infra — an
earlier note conflated the two. Cost model (store side): ~33K players per $/hr, ~$0.0025/zone/hr,
~40-100K players on the single logical DB; multi-shard is a non-goal, so that sequencer ceiling is the hard cap (keyspace design is the only lever).

## 2026-11-30 — RFD66606-5012 (cont.) — committer-saturation round + real Fly prices

Round 4 (16 client machines, fixed 6-node/24-proc cluster, cp=4 grv=4 res=4 log=4): 8→4,028, 12→10,439,
16→12,929 commits/s, busiest process only 40% of its core. Store never the wall — throughput flattens on
the client tier; the cluster is over-provisioned (performance-4x at ≤40%). Corrected the cost model to
real Fly prices (performance-4x $0.1833/hr, shared-cpu-4x $0.0122/hr, +$6/GB-mo RAM): ~21-42K players per
store-$/hr, spike cluster $1.10/hr (wasteful). Routine rounds belong on shared-cpu; dedicated cores only
for a deliberate saturation run (a lowest-cost shared-cpu-1x machine-count sweep is the next evidence).

## 2026-11-30 — RFD66606-5012 (cont.) — lowest-cost machine-count sweep

All-shared-cpu-1x stack (6 tiny nodes @ 1 proc + 18 tiny clients): 12→6,003, 18→9,629 commits/s,
busiest process ≤34% CPU. ~74% of round 4's throughput (12,929 on 6× performance-4x) at ~¼ the cost:
~37K commits/s per $/hr vs ~9K — about 4× more cost-efficient on the cheapest preset. Machine-count
bottleneck is still the committer (client) tier even here; the burstable cluster idles. Answer to the
scale-down question: run on shared-cpu, scale committer machines, dedicated cores buy ~nothing.

## 2026-11-30 — RFD66606-5012 (cont.) — terminology realigned to FoundationDB

Superseding the earlier entries' wording, and dropping the word "shard" entirely: the deployment unit is
a **datacenter** (= region; FDB datacenter / Fly region), and a **zone = a world instance**. The game
runs in one datacenter = one logical database; multiple datacenters (multi-region) is a NON-GOAL, so the
single logical DB's sequencer version-rate is the hard product ceiling (no "add a datacenter" lever —
keyspace design is the only way to raise it). FDB's internal key-ranges are a separate, auto-managed
concept. See docs/design/commit-scaling.md.

## 2026-11-30 — RFD66606-5013 — M2 entity-server in ETNF: step 1 (schema + Morton key + golden replay)

**Result.** The entity-server's authoritative state models in ETNF and round-trips the 100-byte
packet contract. All under `spec/Hidama/` (CI-gated), Lean v4.34.1.
- `EntityPacket.lean` — the 100-byte all-integral decoder/encoder, reimplemented from the upstream
  contract (`contract-entity-packet`) at v4.34.1 (offsets, V_MAX/A_MAX scales, class_owner =
  (class<<24)|owner, the command 78-byte-run sub-index split). `rot` kept verbatim as 3×Int16.
- `EntityEtnf.lean` — the 7 relations keyed (zone,gid): Entity/Transform/Motion/Owner/Clock +
  SubIndex/Payload satellites present-iff-non-zero (no NULLs). Keys on TupleCodec (order-preserving
  big-endian zone,gid); values via the verified packet LE codec. assert/read round-trip by #guard.
- `PositionalKey.lean` — Morton (Z-order) key, porting the proven encoder + per-axis cell
  containment from `V-Sekai-fire/contract-spatial-oracle` (MIT). A Morton box is not one range
  (their CurveDuality proves it), so AOI = octree prefix-cell ranges + in-box filter; proved
  `code_in_prefix` (a cell is a contiguous code interval) and `lexLt_append_left` (a shared zone
  drops out of key order → within a zone, key order = code order).
- `GoldenReplay.lean` + the `etnf-golden` exe/CI step — 64-row golden: decode → re-encode → ETNF
  round-trip; all 800 single-bit flips of row 0 caught. PR #25 (merged).

## 2026-11-30 — RFD66606-5013 (cont.) — step 2: AOI query + owner-checked tick-commit; relational HLC

`EntityOps.lean` — the two M2 operations over the Store model: a positional index maintained in the
same write as the entity; `aoiBox` (range read over a code interval + exact in-box filter + join to
Entity); `commitTick` (REBAC Owner check + HLC advance + Transform/Motion rewrite + index move;
single-row). The HLC is decomposed **relationally** — `Clock → hlcMs(48), hlcCounter(16)` as two
attributes (not one packed UInt64), matching Hlc.lean's (l, c); the wire keeps the packed form and
pack∘unpack = id, so the golden still round-trips. #guard: in-box vs out-of-box AOI, owner vs
non-owner commit, clock advance, index move. PR #26 (merged).

## 2026-11-30 — RFD66606-5013 (cont.) — step 3 (model): tick-commit as a strict-serializable transaction

`CommitTxn.lean` — models the commit the way the Flow actor (5011) will run it: tracked-read Owner +
Clock on a base snapshot, write, commit against live; a concurrent change to Owner/Clock conflicts
(OCC), the authority check is inside the serializable commit (the store is the referee), single-row.
Outcome = denied (not owner) | overflow (HLC counter) | conflict | committed. #guard-verified.
PR #27 (merged). The executable Flow/C++ RISC-V actor (steps 3–4) remains — it needs the fork
`fdbserver` build toolchain, a separate environment.

## 2026-11-30 — RFD66606-5013 (cont.) — rotation: depend on sinew-mocap/solve RotationStar

Rather than reimplement swing-twist, hidama depends on RotationStar (`sinew-mocap/solve`,
`core/rotation-star/lean`, MIT) — the verified 3×3 ↔ swing-twist / 6D / R* Kabsch. New `rot/` lake
package (off the core-spec CI lane, like the FDB adapter) bridges the packet's swing-twist Int16
codes ↔ RotationStar's matrices: `codesToBasis` (dequantize + compose swing·twist = cep's decodeRot)
and `basisToCodes` (decompose via `RotationStar.swingTwist` oracle). Round-trip #guard (codes→basis→
codes within 2 LSB) + SO(3) validity. The earlier bespoke `Rot.lean` was dropped. PR #29 (merged).

## 2026-11-30 — RFD66606-5013 (cont.) — is `accel` essential? (keep; Lean impact + Makima measurement)

Asked whether `accel` could be dropped to trim the codec (a zstd last-packet dictionary makes
redundancy free). Checked in Lean: the Makima dead-reckoning kernel (`cep/EntityPacket/Predict.lean`)
is velocity-only; the predictive-BVH ghost bound (`contract-spatial-oracle/.../Formula.lean`) expands
each AABB by `v·k + ½·a·k²`, where packet `accel` is the guaranteed ceiling (`accelCodeUp` rounds up,
pinned by `accelCoversTrue`). Obliterating accel → the velocity-only bound under-covers an
accelerating entity by ½·a·k² → unsound culling (false negatives). An A/B measurement
(`PredictAccelCheck`, discarded after) showed explicit accel does not beat the velocity-history
tangent for prediction, and the real ceiling-rounded wire value is worse — so Makima correctly stays
velocity-only. **Decision: keep pos+vel+accel.** Separately, the three rot wire slots were renamed
`rotx/roty/rotz → swing_x/swing_z/twist` (they are swing X / swing Z / twist about +Y, not Tait–Bryan
Euler): `contract-entity-packet#20` + hidama #30.

## 2026-11-30 — RFD66606-5014 — networked-physics authority in REBAC (M2 benchmarks game, slice A core)

**Hypothesis.** Meta's Oculus networked-physics sample (cube sandbox; authority ricochets through
collisions) arbitrates authority with two per-cube sequence numbers, host-mediated, eventually
consistent — authority can transiently *fork*. Expressing ownership/authority as **REBAC relations
checked inside hidama's strict-serializable commit** (RFD 2200) gives **zero forks by construction**.

**Apparatus.** `spec/Hidama/Authority.lean` (Lean v4.34.1, CI-gated). Two relations: **controls** (the
existing `Owner` tuple; takeable) and **holds** (exclusive-grab satellite, subspace tag 9). Three
serializable transactions — `grabTxn` / `takeAuthorityTxn` / `releaseTxn` — over `Storage.Txn`:
tracked-read the authority read-set (`Holds`/`Owner`/`Clock`), advance `Hlc.send`, commit against the
live store. One policy predicate `blockedBy`: a take is denied iff *another* player holds the cube
("ownership stronger than authority"). REBAC vocabulary from `entities-lean-rebac` modelled inline so
`spec/` stays Mathlib-free.

**Result.** Builds green; the `#guard` controls are the proof. Two concurrent `grabTxn` on one cube →
first `committed`, second `conflict` (its tracked `Holds`/`Owner` reads moved): exactly one holder, no
fork. A grab is `denied` while another holds; a held cube's authority cannot be stolen; a neutral or
merely-controlled cube stays takeable; only the holder releases. The collision ricochet is a chain of
serializable `takeAuthorityTxn` commits. **Zero authority forks by construction** — the property the
sample only converges to, hidama proves. Slice-A measurement driver (mmo_gen over live FDB) and slices
B (Godot + HTTP/3 `WebTransportPeer` → C `ngtcp2`/`nghttp3` gateway, RFD 5005), C
(`build-containers` → Nix flake), D (real Godot scene + fork-rate A/B vs a two-sequence baseline) are
the roadmap. See `spike/5014-netphys-rebac/README.md`.

**A2 addendum (2026-12-01) — live measurement.** `netphys_gen.py` drives grab/take/state as manual
serializable transactions (no auto-retry) against a single local `weftspun-fdb` (fork 7.3.82, api
730). Ramp 16→64→144 players: committed/s 1000→1342→1166, **conflict ≤0.2%**, denied 18→39→59%, p99
26→132 ms. Avalanche (1 contested cube, all-grab, 144 players): 447 committed/s, conflict 0.4%,
**denied 85%**, p99 124 ms. **fork-count 0 throughout.** Contention is absorbed as REBAC-policy denials
(cube already held) with true write-races a rare serializable conflict — never a fork. Single-node, so
absolute throughput is client/GIL-bound (not the 5012 multi-node ceiling); `Scaling.lean` `mu*`
calibration needs a CPU-saturated multi-role cluster and rides with slice D. Evidence:
`spike/5014-netphys-rebac/evidence/results.txt`.

**Slice B gateway half (2026-12-01) — WebTransport/HTTP-3 → REBAC commit.** `gateway.cpp` links fz's
native WebTransport/QUIC stack (`fz_quic`: picoquic + picotls on mbedTLS, mutual TLS) and `libfdb_c`. A
client opens a QUIC+mTLS connection, brings up a WebTransport session on `/zone`, and sends authority
requests as WT datagrams; the gateway runs each as the REBAC commit against hidama and replies. Live:
grab→committed, grab-while-held→denied, owner-state→committed, non-owner-state→denied,
non-holder-release→denied, holder-release→committed, take-authority-neutral→committed — the A1/A2
policy now enforced across a real HTTP/3 session into serializable commits. The inter-peer UDP relay is
in-process (deterministic); mbedTLS x509 verify uses the wall clock, so the cert window must bracket
it (error 298 = bad_certificate when it does not). The Godot `WebTransportPeer` client and a real UDP
socket ride on slice C. Evidence: `spike/5014-netphys-rebac/evidence/gateway-run.txt`.

**Zone / transfer / asset specs (2026-12-01) — fz's zone+asset layer re-homed on ETNF-on-FDB.**
`spec/Hidama/Zone.lean` (5 `#guard`s): fz's three-phase cross-zone hand-over collapses to one
strict-serializable commit that moves the `(zone,gid)` key — double-hand-over impossible by
construction. `spec/Hidama/Transfer.lean` (9) + `Macaroon.lean` (7): the *cross-cluster* border
crossing as a fenced macaroon baton-pass (RFD66606-2288 guest capabilities, minted from a REBAC check
RFD66606-2200; caveats `[vm,verb,object,expires,epoch]`, HMAC-chain attenuation-only, superfly/macaroon
scheme) — exit→durable-passport→entry fenced by a monotonic transfer-epoch, so exactly-one-jurisdiction
holds and a crash in transit never forks. `spec/Hidama/Asset.lean` (25): fz's casync content-addressed
store on ETNF — `Chunk(id)→bytes` keyed by content digest (dedup+integrity), `Asset(root)→index`
immutable; real buzhash CDC + SHA-512/256 + caibx + CH_ASSET fetch, compression abstracted (RLE
stand-in). Native implementation (real `libzstd` + OpenSSL `EVP_sha512_256`) landed in the FDB fork,
`V-Sekai-fire/datasource-foundationdb#25` (17/17 standalone checks; `fz_casync` links under the fork
CMake). Chunk ids are standard SHA-512/256-of-plaintext and keys are the proven Morton `PositionalKey`,
so spec and native impl agree byte-for-byte. All green under Lean v4.34.1.

**5015 — RISC-V guest featureset, the fastest bit-perfect ISA (2026-12-01).** Authoritative tier =
**rv64imac** integer (Sim2-deterministic; ~21× mul/div over the softint path; deterministic atomics);
bit-perfect client tier = **rv64gc** hardware-f64 with `-ffp-contract=off` (mandatory); vectors deferred
to 5016. Permissive runtime only (compiler-rt / Berkeley SoftFloat + FreeBSD msun, pinned libm), no
GPL/LGPL. Evidence: `spike/5015-riscv-featureset/evidence/{matrix,opcodes}.txt`.

**5016 — RISC-V deterministic vectors, deferred (2026-12-01).** libriscv's RVV is a non-functional
stub, so vectors are deferred — for emulator reasons, **not** a determinism wall: bit-perfect vectors
are reachable at ~2.5× via pinned-partition reductions + a fleet-pinned VLEN, with integer-widening RVV
the first target when picked up. Evidence: `spike/5016-riscv-vectors-determinism/evidence/`.

**5014 (cont.) — netphys REBAC authority as a FlowRV RISC-V guest (2026-12-01).** The `Authority.lean`
policy runs as a freestanding **rv64i guest** on the Flow RISC-V interpreter (`FlowRVStore`), the
authoritative host under Sim2 — `V-Sekai-fire/datasource-foundationdb#27` (draft). The **referee is at
the host ECALL boundary**: the guest never writes an authority key; it calls `commitGuarded(authKey,
writer, mode∈{claim,keep,release})` (op 32; non-authority stage op 30, byte read op 31) and the host
tracked-reads the pre-existing authority relation and performs the write only if the writer holds it —
closing a read-your-writes steal. grab = claim / keep = keep / release = release on the `holds` key;
authority ricochet = release→claim. Proven against a native in-memory referee running the same core:
**fork-count 0, conflict > 0** under N×M contention; valid rv64i ELF; same-seed runs bit-identical
(deterministic). Stage C (full in-sim over FDB) **passes** on the fixed host (`6881edcac`, which retries
transient reads via `tr.onError` and buffers op-30 writes across retries): two same-seed runs across 7
concurrent sim machines on a shared keyspace both `Report=0`, `Faulted=0`, identical `Unseed 45513` —
fork-free and bit-identical, so the authority thesis holds in-sim. `conflict>0` is proven in the native
mock (injected concurrency); in-sim the Sim2 scheduler serializes guarded commits to the shared key, so
a no-contention instance legitimately shows `conflict=0` (not a failure). PR #27 ready for review. The two-key
owner/controls case (grab setting `holds` AND `owner` atomically; take guarding `holds` while writing
`owner`) is deferred with cube `Transform`/`Motion` state. A2 re-run (fork 7.3.81): 64p 1489 / 144p 1074
committed/s, conflict ≤0.1%, fork-count 0 — appended to `evidence/results.txt`.

---

## 2026-12-02 — RFD66606-5023 — AOT-compile the RelEngine evaluator together with the rules

**Hypothesis.** The generic rules-as-data evaluator, specialized against a *fixed* rule set at build
time and fused under LTO, gives results identical to interpreting the rules at runtime — but without
the rule-table scan, the byte deserialization or the generic dispatch. The Futamura first projection:
`mix(interpreter, program) = compiled program`, the "program" being the stored rules.

**Apparatus.** `spike/5023-aot-relengine/` — a standalone native host harness (no `fdbserver`, no
FDB, no nix: a lightweight `clang -O2 -flto` build, chosen so it never contends with the concurrent
`fdbserver` build on the box). `engine.h` ports the fork's recursive, multi-valued `RelEngine.cpp`
(`V-Sekai-fire/datasource-foundationdb` `spike/5021-query-surface`) faithfully — top-down, depth+fuel
bounded, rules∪facts, `ext_of`, the exact byte rule serialization and FDB key encoding — over an
ordered `std::map` store shim (key-ordered, no hashing → deterministic). `specialize.py` is the
partial evaluator: it unrolls `evaluateGoal`/`continueBody` against each rule set and emits
`generated_aot.h`; it also emits `corpus.h` (the same rules serialized for the interpreter + the
golden oracle transcribed from `domain/spec/Hidama/RelEngine.lean` `#guard`s). `build.sh`/`run.sh`.

**Procedure + observations.**
- Corpus: `content_type` (`ext_of`+`mime`), the Lean `can_view` ALLOW/DENY, the fork
  `rebac_check_guest.c` recursive `member`/`can_read` over a CYCLIC subgroup graph
  (`admins→staff→everyone→admins`), and `reach` over an `a→b→c→a` cycle — 11 queries.
- Specialization removed (asserted via a deterministic engine-step meter, `== 0` on the AOT path):
  the rule-table scan, the per-query `Rule` deserialization, the term-`kind` branch + generic
  `Bindings` vector, and the predicate-string dispatch. Kept: binary-EDB fact resolution (facts are
  data) and the inherent recursion. The `member(alice)` closure costs the interpreter 559 rule-scans
  + 32 deserializations/query; the AOT path does 0 + 0, with identical fact reads.
- Differential: AOT == interpreted == the Lean oracle on all 11 queries.
- Determinism: double-run bit-identical for both engines; the checker built at `-O0/-O1/-O2/-O2-flto`
  gives byte-identical output (opt level + LTO do not change results).
- Speed (60000 iters/query): TOTAL 2.41x (interp 126.6 s → aot+lto 52.5 s); per query 1.40x (pure
  fact lookup, little rule work to remove) to 5.57x (a DENY where the interpreter scans+decodes rules
  only to derive nothing); deep cyclic closures 1.67–2.79x (both engines walk the same graph).

**Result: PASS.** Specializing the generic evaluator against a fixed rule set and LTO-building it is
differential-correct, deterministic, and ~2.4x faster than interpreting rules-as-data, with the
rule-interpretation machinery provably removed. Most of the win is the source-level partial
evaluation; LTO adds a smaller cross-TU-inlining margin (the two-TU no-LTO and single-TU builds are
provided for that comparison). `perf` instruction counts were unavailable (broken under this WSL2
kernel); the engine-step meter stands in.

**Still owed (not this spike):** emit the coroutine form that reads through a real `Transaction`
(`co_await` key-ordered `getRange`/`get`, no `std::map` shim) so the specialized engine runs inside
`fdbserver` under Sim2/BUGGIFY; because the transform preserves the reads and their order, bit-identity
is preserved. Fold with the `spike/5019-schema-as-logic` codec so the specializer also sees the
physical schema as data.
**5024 — JIT-compile the specialized RelEngine with asmjit (2026-12-02).** The sibling to 5023: the
same Futamura first projection (`mix(interpreter, rules)`), but emitting **native x86-64 at runtime with
asmjit** instead of C++ source + `clang -O2 -flto`. Each IDB predicate's unrolled
`evaluateGoal`/`continueBody` is emitted as one function — rule variables are int64 stack slots
(`-1` = unbound), unification is concrete integer `cmp`s, IDB sub-goals are direct relative calls
(recursion = self-call), and the one kept primitive, binary-fact resolution (`rt_edb`), is a resident C
function reached through a fixed pointer table at the head of the context (`call [ctx+8*idx]`). Reused
5023's `engine.h` + `corpus.h` unchanged; own worktree off `origin/main`, clang + asmjit only, no fork
worktree touched, no `fdbserver` build.

**Differential correctness — PASS.** All 11 corpus queries: **JIT == interpreted == Lean oracle**; the
JIT's fact reads equal the interpreter's on every query (cyclic `member(alice)` closure 561 == 561;
`reach(a)` 97 == 97) and its `ruleScans`/`ruleDeserializations` are 0.

**Determinism — the JIT question — PASS.** (a) Codegen is fork-free: the emitted code (4390 bytes,
FNV-1a `0x626299f199027b51`) is **byte-identical across two builds in-process and across two separate
processes**, with **0 relocations** and position-independent (externals via the table pointer, recursion
via relative calls — no ASLR/absolute address baked in), so the hashed bytes are the executed bytes.
(b) Results are double-run bit-identical; integer/key-ordered throughout (no FP, no hash-order).
**Verdict: a runtime JIT can sit on the authoritative path as emit-once-then-run with codegen off the
simulated timeline** — non-deterministic codegen is ruled out (identical bytes per replica), and the hot
path does no code allocation or non-deterministic work; same determinism guarantees as 5023's AOT plus a
proof that the emission reproduces.

**Benchmark (60000 iters/query; `evidence/bench.txt`).** JIT total **3.96× over the interpreter**,
**1.58× over 5023's clang-LTO AOT** (per-query up to 10.11× / 2.27×). JIT **codegen cost 0.282 ms once**
for all four rule sets, reported apart from run-time. Honest reading: the win over the interpreter is the
Futamura specialization (same lever as 5023); the win over the AOT is **not** asmjit beating clang but
the **int-id value model** (integer ids vs `std::string` values) — the algorithm is identical to the
fact-read count. **Three-way bpftrace `profile:hz` profile** (perf broken on this WSL2 kernel): all three
are allocation/string-key bound (libc malloc 43–50%); the interpreter's hot frames are the rule/fact
`_Rb_tree` scans, the JIT has none of those and spends only **3.4% of cycles in the emitted code** — the
rest is the kept `rt_edb` key encode/decode both paths share. asmjit generalizes to the FlowRV
guest→native (RISC-V → x86-64) deterministic binary translation (noted in the README; not built here).
Apparatus: `spike/5024-asmjit-jit-relengine/`, evidence under `evidence/`.

---

## 2026-12-03 — RFD66606-5030 — the Morton PositionalKey keyspace for the netphys authority store

**Hypothesis.** The netphys authority store can key its positional rows (transform/body) by the
proven Morton (Z-order) `PositionalKey` so single-row commits spread across FDB storage teams and an
area-of-interest query is one range read, while each authority *decision* row (holds/owner/clock)
stays a single key so contention serializes (spike 5014's zero-forks invariant). The bar is
determinism: position → fixed integer grid → interleaved code → key must be bit-identical across
runs and nodes, or the distributed sim diverges.

**Apparatus.** `spike/5030-positional-key-netphys/` — `positional_key.h` ports
`domain/spec/Hidama/PositionalKey.lean` (itself from `V-Sekai-fire/contract-spatial-oracle`, MIT) to
one C encode; `determinism.cpp` (no FDB), `shard_spread.cpp` and `aoi.cpp` (libfdb_c) run against an
isolated scratch 3-process fork cluster on `127.0.0.1:4710-4712` with small shard knobs (never the
weftspun cluster on 4700). fork `libfdb_c` 7.3.82, api 730.

**Procedure + observation.**
- **(a) determinism.** Reproduces all 9 `#guard`s of `PositionalKey.lean` (round-trips,
  depth-7 prefix-cell containment, within-zone code order, zone dominance); asserts the canonical
  `posKeyOfCode(3,1)` tuple-codec bytes; a 200 000-body cloud folds to key-digest `4c29da9a51b71446`
  on two passes (identical) and the same digest at `-O0` and `-O2` (integer-only, opt-invariant).
- **(b) shard-spread.** A 1000-write burst bucketed over 2^30 codes: positional 251/256 buckets,
  max-bucket fraction 0.010; a monotonic append log 1/256, fraction 1.000. Live: the burst touches 3
  storage processes (positional) vs 2 (monotonic); populated range ~100 shards
  (`get_range_split_points`). The max-bucket fraction is the cluster-size-independent proof.
- **(c) AOI.** A 40³ lattice; a depth-3 prefix cell (125 neighbours) is served by ONE positional
  range read at recall 1.000 / precision 1.000; an equal-width hashed-key window returns 125
  unrelated rows, recall 0.008.

**Result: PASS on all three axes.** The Morton `PositionalKey` keying is sound and deterministic.
The single-key authority invariant is preserved (positional component added to TF_TAG=10 + body rows
only, not to holds/owner/clock). `positional_key.h` is the single source of truth the
`V-Sekai-fire/datasource-foundationdb` wire-up and the Stage-F island→node placement router reuse.
Evidence under `evidence/`.

---

## 2026-12-05 — RFD66606-5035 — the first sizing of the game server on the current engine

**Question.** How many bodies and players does one netphysd zone hold on the current engine (FlowRV
stepping the MuJoCo guest, `datasource-foundationdb` `9bae96a`), how many FDB commits does a zone tick
cost, and what node count and FDB capacity would a 156,716-player space (20 entities each at 15 Hz)
need?

**Apparatus.** `spike/5035-current-engine-sizing/`: `tick_cost` drives the guest through netphysd's own
`stepWorldTick` (no FDB); `netphys_loadclient` (datasource-foundationdb PR #63) ramps sessions and held
entities against one netphysd on the lab FDB at three sizes (one core, two cores, Fly shared-cpu-1x as
`CPUQuota=6.25%` per 80 ms); `commit_ceiling` runs netphysd's three transaction shapes from K threads.
Every run held the desk lock.

**Observation** (FlowRV, desk core (Ryzen 7 3800X, WSL2), current engine).
- FlowRV: 0.175 ms per held body-tick, 0.121 ms per resting body-tick; 64 held bodies stay inside the
  15.625 ms budget at p95, 4 under the Fly quota.
- netphysd: an idle zone ticks at 61.3 Hz on 0.19 core. One held entity takes it to 45.5 Hz, one
  20-entity player to 10.8 Hz: 3.7 ms more loop time per held entity-tick, 96 ms per player-tick. Two
  cores do not help: in eight runs that took turns under one hold of the desk lock, 20 entities ticked
  at 11.0–11.5 Hz on one core and at 10.4–11.4 Hz on two. Under the Fly quota the idle zone ticks at 22 Hz and one session takes it to 0.4 Hz.
- FDB: 1.0 commits per zone-tick idle, 2.0 at one player, 4.0 at three. The lab cluster (3 processes,
  double, ssd-2) saturates at about 16,200 blind commits/s and 5,900 STATE-shaped transactions/s
  (four to eight client processes of 120 threads each); one client process ran 9,939 snapshot-shaped
  transactions/s.

**Result.** No player fits a zone at the 64 Hz tick. The tick is bound by its serial FDB waits: the
loop waits, one after another, on one FDB snapshot per awake cube per tick, one FDB transaction per
accepted STATE and one fenced tick commit, and the wait spins on the level-triggered UDP socket. These
waits are 90–97 % of a loaded tick and FlowRV is 3–10 %; of the 3.69 ms per held entity-tick, 0.175 ms
is FlowRV and 3.52 ms is FDB. By Amdahl's law no core count speeds a zone up by more than 1.03–1.11
times, as the two-core runs show; the process-per-island speedup measured at rest does not carry over
to loaded islands. For 3,134,320 held entities, serial-FDB-bound (current engine): no node count at
64 Hz and 313,432 one-core nodes at a 15 Hz tick. With the serial fraction removed (the Flow-pipelined
target, FlowRV alone): 48,974. As the engine uses FDB today, the space needs 47.0M STATE commits/s:
8,028 times the lab's STATE-shaped ceiling and 117.5 times one logical database's 400K. Gaps named: no
avatar pose relay, no interest management (all-to-all feed), one datagram slot each way, 256 bodies per
zone. Step 10 measures again on the one engine.

---

## 2026-12-07 — RFD66606-5036 — MuJoCo `mj_step` on the FlowRV interpreter

**Question.** Does MuJoCo `mj_step` run deterministically on the FlowRV interpreter through a minimal runtime
shim, before the libnetphys carve-out? (Plan I Stage 3. It ran on 2026-12-03 in `datasource-foundationdb` as
"spike 5023", a number this register gives to the AOT RelEngine spike; it is registered here as 5036.)

**Apparatus.** `spike/5036-flowrv-mujoco/`: the `FlowRVStore.cpp` decode/execute core lifted standalone
(`harness.cpp`, `harness_linux.cpp` with a Linux-syscall bridge), a freestanding rv64g N-body guest, and an
embedded cube model (3 boxes and a floor) linked against the vendored MuJoCo 3.14.0 bitcode.

**Observation.** The N-body guest's state hash is bit-identical to the same source run natively on x86-64, and
again with `-march=rv64gc`. 1000 `mj_step`s run 144,541,464 instructions with `faulted=0`; the cubes come to
rest as in a host MuJoCo run; the digest `3d1cb7abfcbe0740` repeats on a second run and with another arena
size. About 4.94 ms and 155,782 instructions per step on a loaded box, 0.32 of the 15.625 ms budget.

**Result: PASS.** The interpreter alone fits 64 Hz for a small cube world; the asmjit JIT (5024) is needed to
grow the cube count, not to reach real time. FENCE and FENCE.I, the one rv64gc gap, landed in the fork as #42.

---

## 2026-12-07 — RFD66606-5037 — the casync chunker seeded as desync seeds it

**Question.** Does the fork's chunker (`contrib/fz/src/casync`) cut where desync cuts?

**Apparatus.** `spike/5037-casync-desync-seed/`: `extract.py` writes two content-defined blobs from the programs
corpus (`domain/spec/corpus/store-programs-v1.txt`), and `cuts.cpp` cuts them with min / avg / max =
4096 / 16384 / 49152.

**Observation.** Seeded over the window before the minimum, the chunker's cuts match the corpus (desync) on both
blobs; with the zeroed window, the fork's behaviour then, they do not.

**Result: PASS.** The fork took the seeding as `datasource-foundationdb` #114, with the zeroed window as the
planted control. Not covered: no corpus chunk is cut at exactly the minimum.

---

## 2026-12-07 — RFD66606-5038 — the ReBAC authority on space-wide store rows

**Question.** Can `holds`, `controls` and `clock` move from per-zone keys `(tag, zone, gid)` to space-wide
relational rows `(space, relation, cube)` with the same authority, and does that keep a hold when a cube changes
island? (Step 2b of proximity ownership; owner, 2026-12-07: "rebac is global".)

**Apparatus.** `spike/5038-global-rebac/`: `rebacApplyKeyed.patch` splits the fork's `rebacApply` into
`rebacApplyKeyed(txn, keyOf, ...)`; `global_rebac_spike.cpp` runs both key layouts on MemTxn, with the stable
cube id `birthZone << 32 | gid`.

**Observation.** 20,000 random GRAB/TAKE/STATE/RELEASE ops from 4 players over 6 cubes give identical outcomes.
After a cube moves from zone 7 to zone 8, per-zone keys deny the holder's STATE and let another player's GRAB
take the cube; space-wide rows commit the STATE and deny the GRAB. Keys grow from 9 to 15 bytes.

**Result: PASS.** Space-wide rows are the right home for the authority. In the fork, the keyed split trips
the netphys key inventory, which reads only literal `authKey(tag, ...)` calls (`datasource-foundationdb` #123).

---

## 2026-12-07 — RFD66606-5039 — where a 4-island netphysd tick goes

**Question.** Why does the 256-cube ground scene (4 islands of 64 at rest) run at about 14–27 ticks/s on one node
against 64 Hz?

**Apparatus.** `spike/5039-pipelined-commits/`: netphysd logging each island's step, commit and publish time
over 64 ticks under `NETPHYSD_DEBUG=1`, off-live on the desk with a local FDB.

**Observation.** Per island and tick: about 2 ms guest step and 9 ms FDB commit wait, publish 0. Run serially,
a turn of four islands takes about 45 ms (about 22 ticks/s); commits in flight together within a turn would take
about 18 ms, and overlapping tick N's commit with tick N+1's steps about 10 ms, inside the 15.6 ms budget. The
guest never set the asleep flag, so resting cubes were committed every tick.

**Result.** The tick is bound by serial commit waits. With the guest's asleep flag, a sleeping island ticks once
a second and sends only its heartbeat (landed in the fork as #113). The fork keeps the per-island publish time in
its debug line.

---

## 2026-12-16 — RFD66606-5040 — a deterministic decode of the phase manifold (FSQ; solve as reference)

**Question.** GEOMETRY.md's `loop` is a cyclic phase after WalkTheDog, whose pose decoder is a learned
`deconvs` (a `Conv1d` and ELU stack) over a vector-quantized amplitude codebook. The gate needs a bit-identical
replay, so the decode, and the split of `f`, `p`, and `A` across `loop` and `keyframes`, were open.

**Apparatus.** `spike/5040-phase-manifold-fsq-decode/`: `phase_decode.cpp` decodes one `0x40` node twice — an
all-integer Q30 form and the same decode in `double` (the planted control) — as FSQ of `A`, the sine and
cosine basis signal `Ψ(φ)`, the `deconvs`-shape decoder (conv, ELU, linear), then a small FK and LBS body.
`run.sh` builds both under g++ and clang++ at -O0, -O2, -O3 -ffast-math and digests 96 steps.

**Observation.** The integer decode is byte-identical across all six builds (`FP=1baa69742adb193f`); the float
control agrees at -O0 and -O2 and diverges under -ffast-math (three distinct digests). FSQ, rounding each
scalar to one of L fixed levels, needs no learned codebook.

**Result: PASS.** The decoder frozen to fixed-point integer is deterministic; the float form is not (the
control fails, as it must). Design-of-record: amplitude uses FSQ, not VQ; the decoder is the learned `deconvs`
frozen to integer; `loop` carries `{period, p}` and `keyframes` the FSQ codes of `A`. sinew-mocap/solve is a
reference for the FK and LBS ANNY body stage, not the decoder. Fidelity — trained weights, L, and cross-body
alignment — is open.

---

## 2026-12-16 — RFD66606-5041 — how a `logic`-basis guest reads the phase φ

**Question.** The `logic` basis shares the `loop`'s phase φ, so "what a guest does with φ" was open; and
PROTOCOL.md flags that the HLC is not a step count, so `frac(tick / period + p)` over the HLC is ill-defined.

**Apparatus.** A reading of the logic language's `relations/notes/tick-onstart-resume.md`,
`relations/runtime/vkr_runtime.cpp` (`resident`, `tick_call`), and `fdbserver/netphys/FlowRV.h`. No new
runnable; the determinism is proven by 5040.

**Observation.** The logic language already defines `on tick:`: each tick the host calls the tick relation with
the pair `[dt, t]` (`t` seconds since start, `dt = 1/64`, `NaN` on the first tick). `t` derives from
`native_tick`, the step count, not the HLC. But `native_tick` is a process-local driver counter and the
keep-area is VM heap, not FDB, and the tick hypercall is `NETPHYS_TICK = 1000`, absent from PROTOCOL.md's op
table.

**Result.** Decision: the phase clock is the step-count tick number, not the HLC; the `logic` basis reuses the
`on tick:` `[dt, t]` pair and computes `frac(tick / period + p)` in fixed-point (5040). Open, and recorded in
the spec: the host must source the committed tick (against CORE's FDB re-step) for resume-stability, and the
tick hypercall must find its place in the op table. Resume itself is a follow-up proof on the FlowRV harness
(5010/5011 with resume from 5008/5025), not shown here.

---

## 2026-12-16 — RFD66606-5042 — is a `logic` guest its own ORAS artifact, or inlined?

**Question.** PROTOCOL.md left open whether a `logic` guest is pushed as its own ORAS artifact, the term then
holding its digest, or inlined in the build's chunks.

**Apparatus.** A reading of CORE.md and PROTOCOL.md against the OCI/ORAS and casync model; no runnable, since
the question is settled by constraints already in the spec. The confirmatory casync-bytes check over
`contrib/fz/src/casync/casync_index.h` is noted as a follow-up.

**Observation.** The artifact kinds are a closed enumeration with no `guest` kind; the pin is a content digest
whether or not a separate manifest exists; casync's content-defined chunker deduplicates a shared guest
whether it is inline or its own artifact (5037).

**Result.** Decided by constraint: the guest is an inline content-addressed blob in the `build` or `motion`
artifact, the `logic` term holds its SHA-512/256 digest, and no `guest` kind is added. "Own artifact versus
inlined" collapses, because the blob is content-addressed either way.


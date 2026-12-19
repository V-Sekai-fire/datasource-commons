# Accelerators: Lean MicroC kernels on the CPU and the GPU (v1)

**Status:** Draft · **Contributors:** K. S. Ernest (iFire) Lee; V-Sekai

A kernel is written once in Lean MicroC (Trust-Lean's `MicroC`, the language the morton layer already proves
and emits) and runs on every processor in the machine. MicroC gains three kernel builtins, a lane index, a
barrier and group-shared arrays, and its SIMT meaning is defined in Lean. Two printers turn one kernel into two
programs. The Slang printer gives SPIR-V, which the RTX 4090 and RTX 3090 run as native SIMT at full speed. The
work-item-loop printer gives plain C, in which each barrier phase is a loop over the lanes, and that C compiles
to an ordinary `rv64imac` ELF that GuestRV runs, on the authority and under the simulator. Both are checked
against the Lean definition. A guest run is cut at its ECALLs into Flow jobs, latency-bound work stays on the
CPU and throughput-bound work goes to the GPUs. StableHLO becomes a front-end that lowers to MicroC kernels.
None of it is built yet.

MicroC is integer-only, with `UInt32`, `Int64` and `UInt128` evaluators and proofs that each agrees with C, so
a kernel computes the same bytes on a CPU and a GPU, and the determinism gate covers the GPU as well as the
CPU. MicroC's control flow is structured (`ite`, `while_`, `break`, `continue`, `return`, no `goto`), so every
branch has a known point where its lanes rejoin. SIMT divergence needs exactly that, and SPIR-V requires it.
This is why no RISC-V extension and no RISC-V interpreter on the GPU is needed.

---

## Kernels in MicroC

A kernel is a MicroC function run once per lane. It adds three things to MicroC.

| Builtin        | Meaning                                                                                                              |
| -------------- | -------------------------------------------------------------------------------------------------------------------- |
| `laneIndex`    | An expression: this lane's index in its workgroup. A workgroup index and the grid size come the same way.            |
| `barrier`      | A statement: every lane of the workgroup reaches it before any lane passes it. Allowed only in uniform control flow. |
| `shared` array | A workgroup-scoped array, up to 48 KiB, the Vulkan limit on both cards. Buffers are the device-wide arrays.          |

`evalKernel` in Lean defines what a kernel means. It runs every lane, in lane order, up to the next barrier,
then the next phase, with each lane's variables kept apart and shared arrays and buffers common to all lanes.
Within one phase, a lane that reads a shared or buffer cell another lane wrote is a race, and `evalKernel`
returns an error. A kernel that is race-free under `evalKernel` has one meaning whatever order the hardware
runs its lanes in, which is what lets a GPU run them in parallel and a CPU run them one after another. A kernel
also carries a fuel bound, as MicroC's `while_` does, so it always terminates.

The builtins live in a kernel layer over Trust-Lean's AST, so the language's existing proofs stand unchanged. A
kernel's phases are MicroC statements, and `laneIndex` is a variable each lane's environment binds.

## Two printers

The Slang printer writes a kernel as a Slang compute shader: `[numthreads(N, 1, 1)]`, the lane index from
`SV_GroupThreadID`, buffers as `RWStructuredBuffer<uint>`, shared arrays as `groupshared`, and
`GroupMemoryBarrierWithGroupSync()` at each barrier. MicroC is a structured subset of C, so the printing is
close to syntax, and `slangc` takes it to SPIR-V. Nothing undefined reaches SPIR-V. MicroC's `UInt32` semantics
make a shift of 32 or more an evaluation error, so a kernel that `evalKernel` accepts contains none, and
`UInt128` becomes pairs of 64-bit values. The GPU then runs the kernel as real SIMT, its lanes as warp lanes,
with no interpreter.

The work-item-loop printer writes the same kernel as C for one workgroup. Each barrier phase becomes `for (lane
= 0; lane < N; lane++)` around that phase's statements, and each variable that lives across a barrier becomes
an array indexed by the lane. This is the transformation CPU OpenCL runtimes use. The C goes through
Trust-Lean's printing rules and compiles with `clang --target=riscv64 -march=rv64imac` to a GuestRV ELF, so the
authority, the simulator and the CPU run the kernel through the one computational IR. Both the kernel and the
loop are MicroC programs with a Lean meaning, so the claim that the transformation preserves meaning for
race-free kernels is a theorem to prove in Lean, not only a test.

The RISC-V ELF is the reference and the content-addressed artifact. The SPIR-V is a derived build of the same
MicroC source, keyed by the kernel's digest and the printer's commit. That is a change to CORE.md, which today
names RISC-V as the only thing that runs: it gains an append-only entry saying that a pure kernel authored in
MicroC may run as its SPIR-V print on a GPU, with the RISC-V print as its reference.

## Numbers beyond 32 bits

MicroC has no floating point today, and a kernel's numbers are integers. That suits the authoritative tick,
which already works in `int16` velocities and `int64` micrometre positions. Floating point comes in three
steps, each kept exact on every device.

Sums and dot products come first, as integer limbs, three `int16`s per f32. Each element's 24-bit significand,
aligned to the largest exponent in its block, is cut into three 8-bit limbs held in `int16`s. Limb products are
exact and accumulation in 32 or 64 bits is exact and associative, so the reduction can run in any order, any
tree, any split across workgroups and across both cards, with one rounding at the end. Within the block's
window the result is the correctly rounded exact sum. A term far below the block's largest is cut at a fixed
bit position, which is a defined result on every device rather than an exact one. This is MicroC integer code,
so it needs nothing new. An `int8`-limb variant would reach the cards' accelerated 4×`int8` dot product.

f32 on the hardware comes second, once MicroC gains f32 operations. Both cards guarantee round-to-nearest-even
for FP32 and preserve signed zeros, infinities and NaNs, and `VK_KHR_shader_float_controls2` turns contraction
off per operation. So add, subtract, multiply and fused multiply-add are correctly rounded IEEE operations on
the hardware, as they are on the 3800X's AVX2 and FMA3 units. Neither card guarantees denormal behaviour for
FP32, so a printed f32 operation checks the exponent bits and takes an integer soft-float path when an operand
or the result is subnormal. Divide and square root use `ExactDivSqrt`, and transcendentals use Lean
polynomials.

f64 comes third, as three f32s with an integer exponent. GeForce cards run native FP64 at a small fraction of
their FP32 rate, so a double leaves most of the card idle. Three f32 significands hold 72 bits, more than f64's
53, and the integer exponent covers f64's range. Sums and products come from the error-free transformations
(TwoSum, and TwoProd by fused multiply-add), exact given correctly rounded f32, and the rounding to 53 bits is
integer arithmetic on the limbs, so each operation gives the correctly rounded IEEE result at FP32 speed.

The limb reduction's bits are not XLA CPU's, whose sums follow shape-dependent trees, so a StableHLO `reduce`
or `dot_general` carries a mode: `exact`, the limb reduction, the default for our jobs, or `xla`, a pinned tree
that matches the reference cases in `gen_stablehlo_cases.py`.

## Flow jobs

A GPU cannot serve an ECALL, since it has no FoundationDB and no Flow, so a guest run is cut at its ECALLs. A
job is a pure function of the ELF digest, the hart state, the memory pages the job declares, and the reply to
the previous ECALL, and it returns the new state, the dirty pages, and the next ECALL request, `EXIT`, or
out-of-fuel. Flow owns everything between jobs: it serves `BYTE_GET` and range reads from FoundationDB, stages
`BYTE_SET`, commits under the lease, and schedules the next job. This is GuestRV's stateless re-step one level
down. State lives outside the executor between jobs, so a job can be retried, moved to another node, or
memoized by its inputs.

A guest starts a kernel with one new ECALL, `DISPATCH(kernel digest, grid, bindings)`. A kernel is a pure
function with no ECALLs and no world access, the way `BYTE_GET` is pure, so the guest keeps every decision and
every commit, and there is still one behaviour VM. The dispatch runs the kernel's SPIR-V on a GPU or its RISC-V
print on the CPU, and the bytes are the same.

## Routing: latency to the CPU, throughput to the GPU

A GPU job pays one submit and fence round trip before its first instruction, and a CPU job starts at once. The
routing rule follows from that cost.

| Work                                                                                                      | Device | Why                                                                                                            |
| --------------------------------------------------------------------------------------------------------- | ------ | -------------------------------------------------------------------------------------------------------------- |
| The tick's guest step inside the 15.6 ms budget: one hart, an ECALL every few hundred instructions        | CPU    | Every ECALL would cost a GPU round trip.                                                                       |
| Anything whose result is needed this tick                                                                 | CPU    | Unless it is on the t+1 schedule ([LOCKSTEP.md](LOCKSTEP.md)), which hides GPU latency as it hides the commit. |
| MicroC kernels: StableHLO lowered to MicroC, tensor maths, wide physics                                   | GPU    | Wide and long, with almost no ECALLs.                                                                          |
| Batches of independent jobs: many islands, re-step validation, replay and audit of history, resume checks | GPU    | The round trip is paid once per batch.                                                                         |

A job is worth a GPU when its instructions per ECALL, times the number of jobs batched with it, cover one round
trip. That threshold is measured on the desk and kept in a knob, not chosen. Under the simulator the route is
chosen at random by BUGGIFY, and `Unseed` must not change; that proves routing never leaks into state.

## Using the hardware to the full

The reference desk is one Ryzen 7 3800X (Zen 2, 8 cores, 16 threads, AVX2 and FMA3, no AVX-512, 125 GB), one
RTX 4090 (Ada, 128 SMs) and one RTX 3090 (Ampere, 82 SMs), both with 24 GB, 32-wide subgroups, `shaderInt64`,
48 KiB of shared memory and 1024 invocations per workgroup, subgroup size control, round-to-nearest-even FP32
with no denormal guarantee, accelerated 4×`int8` dot products, and FP64 at a small fraction of FP32's rate.
Vulkan lists the 4090 as device 0 while `nvidia-smi` lists the 3090 as 0, so the role binds devices by UUID
(`VkPhysicalDeviceIDProperties`), never by index.

- Both GPUs run at once. Each has its own queue and executor thread, and a batch is split between them in
  proportion to their measured throughput, so neither card idles while the other works.
- Kernels are native. The GPU runs the kernel's own SPIR-V, compiled by the driver, so registers stay on chip
  and there is no interpreter overhead.
- Several batches are in flight per card. Upload, dispatch and download of successive batches overlap, so the
  round trip is paid once per pipeline, not once per batch.
- The CPU runs kernels in two ways. Under GuestRV, the work-item-loop print is the reference and the
  simulator's path. For CPU throughput, the same print compiled natively for x86 is a loop over lanes that the
  compiler vectorizes over AVX2's eight 32-bit lanes, and its threads are pinned to cores that the Flow network
  thread and FoundationDB do not need.
- llvmpipe runs the same SPIR-V on the CPU with 8-wide subgroups. It is a third check on the Slang print, not a
  production path.

Every throughput figure here is still to be measured. The first proof reports the GPU round trip, kernel
throughput on each card, and the CPU loop's throughput.

## StableHLO as a front-end

The contract is one version, StableHLO 1.22.0. It is the version `jaxlib` 0.12.0.1 in the pinned nixpkgs
reports as current (`get_current_version`, API version 9), the version JAX writes when it exports a module, and
the JAX that produced pjrt-rd's reference cases and serves as the XLA CPU oracle. A module arrives as a
portable artifact serialized at target 1.22.0 and is content-addressed by those bytes. An artifact at any other
version is refused when it is enqueued, including versions the same `jaxlib` can read (its floor is 0.9.0, and
its four-week and twelve-week compatibility targets are 1.18.0 and 1.16.3), because two versions would mean two
meanings for one digest. The artifact is turned into StableHLO text for lowering by the same pinned `jaxlib`.
Moving to a later version is an append-only change: a new entry here and in the changelog, the gold cases
generated again, and modules at the old version kept as they are.

StableHLO lowers to MicroC kernels like any other front-end. `contract-ggml-rd-guest`'s pjrt-rd already turns a
StableHLO module into a graph of ggml-rd kernels, so the lowering keeps that graph and replaces each ggml-rd
kernel with a MicroC kernel, written in Lean beside the morton layer's functions and proved where it can be. A
module then becomes a sequence of `DISPATCH` calls. A kernel that uses group memory runs with its barriers on
both targets, so the CPU computes the GPU's summation tree by construction. Each `reduce` and `dot_general`
carries the `exact` or `xla` mode above.

Two faster paths stay outside the deterministic one. ggml-rd's native SPIR-V kernels use the hardware's floats
and are bit-equal to XLA CPU on 66 of 74 StableHLO cases on the RTX 4090, but making them equal across devices
is an audit of every kernel. XLA's own PJRT plugins (`xla-cpu` from `jaxlib`, `xla-cuda` from `jax-cuda12-pjrt`
0.12.0.1 in the pinned nixpkgs) cover all of StableHLO and choose their own orders. Results from either carry
an identity naming the device and never stand in for a deterministic result.

## The role and the keyspace

The GPU side runs as a recruited role, `AcceleratorRole`, a singleton behind the knob `ENABLE_ACCELERATOR`
(default false, not buggified), recruited through `SingletonRoles.h` as `IslandAuthority` is and published in
`ServerDBInfo.accelerator`. A process takes it only when its operator declares the hardware in its locality,
`--locality-accelerator=gpu:<UUID>[,<UUID>]` or `cpu`, since `ProcessClass` is serialized to clients and stays
unchanged. The fitness is `NeverAssign` without that locality. The process should hold no other role: a GPU
driver crash takes the whole process with it. CPU jobs on the tick's critical path run in the process that owns
the guest, not through the role.

Jobs that cross processes go through the keyspace, under one tuple-encoded prefix set by a knob, with modules,
kernels, ELFs, tensors and pages content-addressed and chunked at 64 KiB as `seed` chunks the guest ELF.

| Key                                 | Value                                                                             |
| ----------------------------------- | --------------------------------------------------------------------------------- |
| `blob/<sha256>/<chunk>`             | A MicroC kernel, a guest ELF, a StableHLO module, a tensor or a memory page.      |
| `job/<versionstamp>`                | The job's inputs by digest, and a route preference that never affects its result. |
| `claim/<versionstamp>`              | The claiming role's epoch and the claim version.                                  |
| `result/<inputs-digest>/<identity>` | The job's outputs by digest, or its error, with the device record as metadata.    |
| `done/<versionstamp>`               | The result key, written in the transaction that clears `job/` and `claim/`.       |

A claim is checked against the role's epoch, fenced the way `NetphysLease.h` fences island leases, so a stale
role cannot commit after its successor. A result is memoized by its inputs' digest and the kernel's identity
(its MicroC digest and the printer's commit), which leaves out the device, because every device gives the same
bytes. Re-running a job after a crash or a `commit_unknown_result` is therefore harmless. Outputs, `result/`
and `done/` are written, and `job/` and `claim/` cleared, in one transaction. Every read is key-ordered and
every container iterated is a `std::vector`. No PJRT or Vulkan call runs on the Flow network thread: real
clusters use `createGenericThreadPool()` and the simulator uses `CoroThreadPool::createThreadPool()`, as the
RocksDB engine does.

## Gates

Every gate here is one of four kinds, and each carries a reverse control: a known-broken case that must turn it
red, run on the path the gate claims to check.

- Control. A kernel gives the same buffers from `evalKernel`, the Slang print on each card, and the
  work-item-loop print under GuestRV and natively. The reverse controls are a Slang print with `^` printed as
  `|`, whose bytes must differ, a kernel that shifts by 32, a kernel whose lanes read a neighbour's cell in the
  phase it is written, and a tree whose lane test is off by one, each of which `evalKernel` must refuse. A
  control must change the meaning: `<` printed as `<=` in the tree changes no bytes under lockstep, because
  every extra lane writes a cell its own phase reads before the write, so it is a race for `evalKernel` to
  refuse, not a byte-level control. The race check also refuses to run on all-zero inputs, where it cannot see
  a race.
- Invariant. On every run, fuzzed ones included, the buffers from `evalKernel`, both GPUs, GuestRV and the
  native CPU loop are bit-identical. A guest run as one job, cut at every ECALL, or cut at random fuel points
  ends in the same state. Under the simulator with routing chosen by BUGGIFY, `Unseed` is the same on every
  route, and a planted bit flip on the GPU route must change it. A race-free kernel gives the same result for
  any lane order `evalKernel` is given.
- Gold. Outputs come from sources that are not the printers: `evalKernel` and the proved MicroC evaluators; the
  `Unseed` of every `FlowRVStore*.toml`; for GuestRV's own instructions, the RISC-V architecture tests with
  sail-riscv 0.12, the specification's formal model, as the oracle and Spike as a second opinion, both in the
  pinned nixpkgs; for the limb reduction, the exact sum computed in rational arithmetic in Lean and rounded
  once; and for StableHLO kernels in `xla` mode, XLA CPU's outputs from `gen_stablehlo_cases.py`. A
  deliberately wrong golden value in each must fail.
- Fuzz. Random race-free kernels and random inputs, biased to edge values (0, 1, `UINT32_MAX`, shift amounts 31
  and 32, `INT64_MIN`), random workgroup sizes and lane orders, compared across `evalKernel`, both cards,
  GuestRV and the native loop. It is seeded, so a failure replays, and every defect it finds is minimized into
  gold for good. With the unmasked-shift print planted, it must find the defect within a fixed iteration
  budget.

## The first proof

`layers/microcKernel/run_proof.sh` is Level 1's first part. It ran on 2026-12-19 on the reference desk and
printed `PROOF_PASS`. Its two kernels are a vector add over 4 groups of 64 lanes, and a tree over 256 lanes
with a barrier per level and a combine that is not associative (`p * 31 + q`), so its value depends on the
tree's shape. Each was written once in MicroC and gave identical bytes on every path.

| Path                                                      | Result | Submit-to-fence round trip, median (p99) |
| --------------------------------------------------------- | ------ | ---------------------------------------- |
| `evalKernel` in Lean (the gold)                           | gold   | —                                        |
| Slang print, SPIR-V on the RTX 4090                       | match  | 29.4 µs (38.7)                           |
| Slang print, SPIR-V on the RTX 3090                       | match  | 43.1 µs (48.3)                           |
| Slang print, SPIR-V on llvmpipe (the CPU)                 | match  | 47.2 µs (78.7)                           |
| Work-item-loop C print, native x86                        | match  | —                                        |
| Work-item-loop C print, `rv64imac` under qemu-user 11.1.2 | match  | —                                        |

All four planted defects were refused. Two lessons from the run are now rules. The off-by-one tree passed the
race check at first, because the check ran it on all-zero inputs, so the check now refuses inputs that are all
zero. And the `<=` print changed no bytes, so it became a race control rather than a printer control. The round
trips are for tiny kernels and bound the routing threshold from below; throughput on full-size kernels is still
to measure. The `rv64imac` path ran under qemu, not yet under GuestRV, whose decoder still lands `rv64imac` on
`feat/flowrv-rv64imac`.

## Rollout

The work lands in levels, each done when its gates are green.

- Level 1 is the kernel layer, `evalKernel`, both printers, a small Vulkan host, and two kernels, a vector add
  and a 256-lane workgroup sum with barriers and shared memory, bit-identical across `evalKernel`, both cards,
  GuestRV and the native loop, with the GPU round trip measured.
- Level 2 is the limb reduction and `mul_mat` as MicroC kernels, run across both cards at once, and the Lean
  proof that the work-item loop preserves meaning.
- Level 3 is Flow jobs and routing, `DISPATCH`, the recruited role and its keyspace, and the BUGGIFY routing
  gate. CORE.md and PROTOCOL.md gain the kernel entry and `DISPATCH`.
- Level 4 is StableHLO through pjrt-rd's lowering, f32 and three-f32 f64 once MicroC gains f32, and later a set
  of roles across hosts, which needs recruitment of role sets the fork does not have yet.

The knob defaults to off, `ProcessClass` is unchanged, and `ServerDBInfo` gains one optional interface appended
at its end, as `islandAuthority` did.

## Alternatives

- A SIMT extension to RISC-V, run on the GPU by a RISC-V interpreter or a RISC-V-to-SPIR-V translator. It keeps
  RISC-V on the GPU, but it needs custom opcodes, a compiler pass to place divergence and reconvergence, and a
  translator that recovers structured control flow from branches, all of which MicroC's structure gives for
  free. The interpreter would also keep the register file in local memory.
- The GuestRV interpreter written in Lean and emitted to the GPU, with many scalar harts. Each lane decodes on
  its own and the lanes drift apart at every branch.
- Native GPU kernels as the deterministic path. ggml-rd's Slang kernels run at float speed, but equality across
  devices needs every kernel audited for contraction, denormals, builtins and summation order.
- The RISC-V vector extension. It would need soft-float in vector integer operations and the grid loop
  vectorized by the compiler, and the GPU would still not run it.
- XLA as the default. It covers all of StableHLO, but its CPU and GPU kernels differ and neither runs under the
  simulator.
- IREE compiled ahead of time. Its kernels for each target share no source.
- Work inside storage servers. That puts device faults and stalls into durability and read latency.

## Risks and open questions

The design is not a measured result.

- The GPU round trip is measured for tiny kernels (about 30 µs on the 4090 and 43 µs on the 3090), but
  throughput on full-size kernels is not, and together they decide where the routing threshold sits and whether
  the GPU pays for a given job.
- The CORE.md amendment lets SPIR-V run beside RISC-V for pure kernels. It is the operator's call.
- `evalKernel`'s race rule must be decidable for the kernels people write. A static check that rejects too much
  is a nuisance, and the dynamic check in `evalKernel` is the backstop for testing, not for production.
- Barriers only in uniform control flow is the GPU's rule too, but MicroC needs a check for it, or a kernel can
  hang a warp on the GPU and pass on the CPU.
- The work-item-loop print keeps a per-lane array for every variable live across a barrier, which costs memory
  for wide workgroups. The proof of meaning-preservation is still to write.
- MicroC has no division operator and no floating point. Division by a constant can be multiplication and
  shift; general division, and f32 with the exactness rules above, are additions to the language and its proved
  printer.
- The three-limb window, the f32 subnormal fallback and the three-f32 rounding all need sweeps against
  SoftFloat before they are trusted.

---

## Changelog

- v1 (Draft) — 2026-12-19: initial draft. Kernels written once in Lean MicroC, printed to Slang and SPIR-V for
  both GPUs and to work-item-loop C for GuestRV, guest runs cut into Flow jobs at their ECALLs, latency-bound
  jobs on the CPU and throughput-bound jobs on the GPUs, sums as three `int16` limbs, f32 and f64 as later
  steps, and gates of four kinds: control, invariant, gold and fuzz. StableHLO pinned to 1.22.0. The first
  proof: two kernels bit-identical across Lean, both GPUs, llvmpipe, native x86 and `rv64imac`, with all four
  planted defects refused.


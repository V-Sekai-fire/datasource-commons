# Accelerators: GuestRV with SIMT on the CPU and the GPU (v1)

**Status:** Draft · **Contributors:** K. S. Ernest (iFire) Lee; V-Sekai

GuestRV stays the one computational IR ([CORE.md](CORE.md)), and it learns to run on every processor in the
machine. Its interpreter is written once, in Lean, and emitted through LeanSlang to Slang, then to C++ for the
CPU and to SPIR-V for the GPU. The RISC-V machine gains a SIMT extension, so one guest program can occupy a GPU
warp or a row of AVX2 lanes instead of a single hart. A guest run is cut at its ECALLs into Flow jobs, which
are pure functions of their inputs, and a scheduler sends each job to the device that serves it best.
Latency-bound work goes to the CPU, because a CPU job starts in microseconds, and throughput-bound work goes to
the GPUs, because a GPU dispatch is slow to start and fast once running. StableHLO becomes one more front-end
that lowers to this IR. None of it is built yet.

Integer arithmetic is the same on a CPU and a GPU, so the base machine, `rv64imac`, gives the same bytes on
every device, and the determinism gate covers the GPU as well as the CPU. Floating point is where speed lives
on a GPU, and it is brought in without giving that up: f32 runs on the hardware's FP32 units only for
operations the hardware rounds exactly, f64 runs as three f32s because these cards run native FP64 at a small
fraction of FP32's rate, and sums and dot products run as integer limbs, three int16s per f32, whose
accumulation is exact in any order. Floating point at full speed, below, sets out the rules. This avoids
auditing native GPU kernels one at a time for float contraction, denormal modes, driver builtins and reduction
order.

---

## The interpreter as the single source

The GuestRV step function (fetch, decode, execute, and the SIMT state below) is written in Lean and emitted
through LeanSlang, the way `contract-ggml-rd-guest` emits its kernels: one Lean source, a C++ target and a
SPIR-V target, both generated. Three rules keep the two targets equal.

- No undefined behaviour reaches either target. RISC-V defines the results C++ and SPIR-V leave open: shift
  amounts are masked to the low six bits, signed arithmetic wraps, division by zero gives −1 and the remainder
  gives the dividend, and `INT64_MIN / −1` gives `INT64_MIN`. The Lean model spells each one out, and the
  emitter writes code with no undefined case left.
- The code has a shader's shape: one `switch` over opcodes, no recursion, no function pointers, fixed-size
  state.
- 64-bit integers use `Int64` where the device has it, which both cards and every desktop Vulkan driver here
  do. WebGPU has no 64-bit integers, so a browser target lowers to 32-bit pairs in the emitter; the IR allows
  it, and it is later work.

`FlowRVStore.cpp`'s interpreter remains the reference until the emitted one matches it instruction for
instruction under `flowrv_differential`, and the `feat/flowrv-rv64imac` decoder work moves into the Lean source
rather than landing twice.

## The SIMT extension

The extension adds SIMT to the RISC-V machine in the opcode space RISC-V reserves for custom extensions, so the
base ISA stays standard. Its shape follows Vortex, Georgia Tech's open RISC-V GPGPU.

| Part                                   | Meaning                                                                                                     |
| -------------------------------------- | ----------------------------------------------------------------------------------------------------------- |
| Lane and warp CSRs                     | The lane index, warp index, workgroup index and the grid's size, read-only.                                 |
| `tmc`                                  | Set the active-lane mask.                                                                                   |
| `split` / `join`                       | Diverge on a per-lane predicate and reconverge at a named point; the warp's PC stays uniform.               |
| `bar`                                  | A workgroup barrier.                                                                                        |
| Group-shared memory                    | A workgroup-scoped address window, up to 48 KiB (the Vulkan limit on both cards).                           |
| Warp shuffle and vote                  | Read another lane's register, or reduce a predicate across the warp, in a fixed lane order.                 |

The warp is 32 lanes architecturally, which is the subgroup size of both cards. A host with narrower hardware
runs a warp in pieces: AVX2 as four rows of eight lanes, llvmpipe as four subgroups of eight. Fixing the width
keeps shuffles and votes meaningful and makes no result depend on the hardware's width.

Four rules make every kernel deterministic. Between two barriers a lane may not read group memory another lane
wrote; a static check rejects such a kernel. Atomics (the `A` extension) are limited in kernels to commutative
operations whose return value is unused. Shuffles and votes are defined in lane order. A kernel carries a fuel
limit, so it always terminates. With those rules, the CPU target runs a workgroup by stepping its lanes in a
fixed order up to each barrier and produces the bytes the GPU produces.

The extension changes the machine CORE.md names, so CORE.md and PROTOCOL.md gain an append-only entry for it,
and for the `DISPATCH` ECALL below, when Level 1 lands.

## Floating point at full speed

Soft-float on integers is exact and slow, tens of integer operations per floating-point one. Three
representations put the floating-point work on the units built for it and keep every result the same on every
device.

f32 runs on the hardware for the operations it rounds exactly. Both cards guarantee round-to-nearest-even for
FP32 (`shaderRoundingModeRTEFloat32`) and preserve signed zeros, infinities and NaNs
(`shaderSignedZeroInfNanPreserveFloat32`), and `VK_KHR_shader_float_controls2` turns contraction off per
operation. Add, subtract, multiply and fused multiply-add are therefore correctly rounded IEEE operations on
the hardware, as they are on the 3800X's AVX2 and FMA3 units with the MXCSR left at its defaults. Neither card
guarantees denormal behaviour for FP32: both report `shaderDenormPreserveFloat32` and
`shaderDenormFlushToZeroFloat32` as false. So the emitted interpreter checks the exponent bits, and an
operation with a subnormal operand or result takes the soft-float path. Divide and square root use
`ExactDivSqrt`, and transcendentals use the Lean polynomials, never a builtin. This needs the guest machine to
gain the F extension with the rounding mode fixed to nearest-even, which the physics guest, AVBD (`rv64gc`),
already wants.

f64 runs as three f32s. GeForce cards run native FP64 at a small fraction of their FP32 rate, so a double on
the GPU, as `ExactSinCos` uses today, leaves most of the card idle. Three f32 significands hold 72 bits, more
than f64's 53, and with an integer exponent alongside them they cover f64's exponent range, which f32's own
exponent does not. Sums and products come from the error-free transformations (TwoSum, and TwoProd by fused
multiply-add), which are exact given correctly rounded f32 operations, and the final rounding to 53 bits is
integer arithmetic on the limbs, so each D-extension operation gives the correctly rounded IEEE result at FP32
speed. Keeping the limbs normal is the scaling's job, since the low limb is the one that would reach the
subnormal range.

Sums and dot products run as integer limbs, three int16s per f32. Each element's 24-bit significand, aligned to
the largest exponent in its block, is cut into three 8-bit limbs held in int16s. Limb products are exact, and
accumulation in int32 or int64 is exact and associative, so the reduction can run in any order: any tree, any
warp shuffle, any split between workgroups and between the two cards, with one rounding at the end. Within the
block's window the result is the correctly rounded exact sum, better than any sequential f32 sum. A term far
below the block's largest is cut at a fixed bit position, which is a defined result on every device rather than
an exact one. Integer multiply-add runs on the cards' INT32 units, and an int8-limb variant would reach their
accelerated 4×int8 dot product (`integerDotProduct4x8BitPackedSignedAccelerated`), which int16 does not.

The limb reduction removes the summation-order problem from our own jobs, but its bits are not XLA CPU's, whose
sums follow shape-dependent trees. So a StableHLO `reduce` or `dot_general` carries a mode: `exact`, the limb
reduction, which is the default for our jobs, or `xla`, a pinned tree that matches the reference cases in
`gen_stablehlo_cases.py`.

## Flow jobs

A GPU cannot serve an ECALL, since it has no FoundationDB and no Flow, so a guest run is cut at its ECALLs. A
job is a pure function of the ELF digest, the hart or warp state, the memory pages the job declares, and the
reply to the previous ECALL. It returns the new state, the dirty pages, and the next ECALL request, `EXIT`, or
out-of-fuel. Flow owns everything between jobs: it serves `BYTE_GET` and range reads from FoundationDB, stages
`BYTE_SET`, commits under the lease, and schedules the next job. This is GuestRV's stateless re-step one level
down. Because state lives outside the executor between jobs, a job can run on any device, be retried, move to
another node, or be memoized by its inputs.

A guest starts a SIMT kernel with one new ECALL, `DISPATCH(kernel digest, grid, bindings)`. The kernel is a
pure function with no ECALLs of its own and no world access, the way `BYTE_GET` is pure, so the guest keeps
every decision and every commit, and there is still only one behaviour VM.

## Routing: latency to the CPU, throughput to the GPU

A GPU job pays one submit and fence round trip before its first instruction, and a CPU job starts at once. The
routing rule follows from that cost.

| Work                                                                                                      | Device | Why                                                                                                |
| --------------------------------------------------------------------------------------------------------- | ------ | -------------------------------------------------------------------------------------------------- |
| The tick's guest step inside the 15.6 ms budget: one hart, an ECALL every few hundred instructions        | CPU    | Every ECALL would cost a GPU round trip.                                                           |
| Anything whose result is needed this tick                                                                 | CPU    | Unless it is on the t+1 schedule ([LOCKSTEP.md](LOCKSTEP.md)), which hides GPU latency as it hides the commit. |
| SIMT kernels: StableHLO lowered to RISC-V, tensor maths, wide physics                                     | GPU    | Wide and long, with almost no ECALLs.                                                              |
| Batches of independent jobs: many islands, re-step validation, replay and audit of history, resume checks | GPU    | The round trip is paid once per batch.                                                             |

A job is worth a GPU when its instructions per ECALL, times the number of jobs batched with it, cover one round
trip. That threshold is measured on the desk and kept in a knob, not chosen. Under the simulator the route is
chosen at random by BUGGIFY, and `Unseed` must not change; that proves routing never leaks into state.

## Using the hardware to the full

The reference desk is one Ryzen 7 3800X (Zen 2, 8 cores, 16 threads, AVX2 and FMA3, no AVX-512, 125 GB), one
RTX 4090 (Ada, 128 SMs) and one RTX 3090 (Ampere, 82 SMs), both with 24 GB, 32-wide subgroups, `shaderInt64`,
48 KiB of shared memory and 1024 invocations per workgroup, subgroup size control, the uniform datapath NVIDIA
has had since Turing, round-to-nearest-even FP32 with no denormal guarantee, and accelerated 4×int8 dot
products. Their FP64 rate is a small fraction of FP32's, which is why f64 runs as three f32s. Vulkan lists the
4090 as device 0 while `nvidia-smi` lists the 3090 as 0, so the role binds devices by UUID
(`VkPhysicalDeviceIDProperties`), never by index.

- Both GPUs run at once. Each has its own queue and executor thread, and a batch is split between them in
  proportion to their measured throughput, so neither card idles while the other works.
- A warp decodes once. The PC is warp-uniform, so fetch and decode run on the uniform datapath and only the
  execute step is per-lane.
- Registers stay in registers. An interpreter that indexes its register file by `rs1` forces that file into
  local memory on a GPU, and each lane's 32 registers of 64 bits are 256 bytes of it. The interpreter is
  therefore the fallback, and the throughput path is a translator: each kernel ELF, content-addressed, is
  translated once into SPIR-V whose register indices are fixed, so the GPU's compiler can keep them on chip.
  Both are checked against each other bit for bit.
- Several batches are in flight per card. Upload, dispatch and download of successive batches overlap, so the
  round trip is paid once per pipeline, not once per batch.
- The CPU target runs a warp across AVX2 lanes. Its lane loop is written for the compiler to vectorize over
  eight 32-bit lanes, and its threads are pinned to cores. The Flow network thread and FoundationDB keep the
  cores they need, and the rest belong to jobs.
- llvmpipe can run the same SPIR-V on the CPU with 8-wide subgroups. It is a third check on the emitted SPIR-V,
  not a production path.

Every throughput figure in this section is still to be measured. The spike reports instructions per second per
device, occupancy, the GPU round trip, and how the batch split between the cards balances.

## StableHLO as a front-end

StableHLO lowers to this IR like any other front-end. `contract-ggml-rd-guest`'s pjrt-rd already turns a
StableHLO module into a graph of ggml-rd kernels, which are Lean-emitted Slang with a C++ emit. Compiled with
`clang --target=riscv64 -march=rv64imac` and the SIMT extension's lane intrinsics, each kernel becomes a kernel
ELF, and a module becomes a sequence of `DISPATCH` calls. Kernels that use group memory run as they are, with
their barriers, rather than as the serial siblings ggml-rd's CPU path uses today, so the CPU computes the GPU's
summation tree by construction. Their floating point follows the rules in Floating point at full speed: f32 on
the FP32 units where they round exactly, f64 as three f32s, and each `reduce` and `dot_general` in `exact` or
`xla` mode.

Two faster paths stay available outside the deterministic one. ggml-rd's native SPIR-V kernels use the
hardware's floats and are bit-equal to XLA CPU on 66 of 74 StableHLO cases on the RTX 4090, but making them
equal across devices is an audit of every kernel, and it is not done. XLA's own PJRT plugins (`xla-cpu` from
`jaxlib`, `xla-cuda` from `jax-cuda12-pjrt` 0.12.0.1 in the pinned nixpkgs) cover all of StableHLO and choose
their own orders. Results from either carry an identity naming the device, and never stand in for a
deterministic result.

## The role and the keyspace

The GPU side runs as a recruited role, `AcceleratorRole`, a singleton behind the knob `ENABLE_ACCELERATOR`
(default false, not buggified), recruited through `SingletonRoles.h` as `IslandAuthority` is and published in
`ServerDBInfo.accelerator`. A process takes it only when its operator declares the hardware in its locality,
`--locality-accelerator=gpu:<UUID>[,<UUID>]` or `cpu`, since `ProcessClass` is serialized to clients and stays
unchanged. The fitness is `NeverAssign` without that locality. The process should hold no other role: a GPU
driver crash takes the whole process with it. CPU jobs on the tick's critical path run in the process that owns
the guest, not through the role.

Jobs that cross processes go through the keyspace, under one tuple-encoded prefix set by a knob, with modules,
ELFs, tensors and pages content-addressed and chunked at 64 KiB as `seed` chunks the guest ELF.

| Key                                         | Value                                                                                       |
| ------------------------------------------- | ------------------------------------------------------------------------------------------- |
| `blob/<sha256>/<chunk>`                     | A kernel ELF, a StableHLO module, a tensor or a memory page.                                |
| `job/<versionstamp>`                        | The job's inputs by digest, and a route preference that never affects its result.           |
| `claim/<versionstamp>`                      | The claiming role's epoch and the claim version.                                            |
| `result/<inputs-digest>/<identity>`         | The job's outputs by digest, or its error, with the device record as metadata.              |
| `done/<versionstamp>`                       | The result key, written in the transaction that clears `job/` and `claim/`.                 |

A claim is checked against the role's epoch, fenced the way `NetphysLease.h` fences island leases, so a stale
role cannot commit after its successor. A result is memoized by its inputs' digest and the interpreter's
identity (the Lean source commit and the extension version), which leaves out the device, because every device
gives the same bytes. Re-running a job after a crash or a `commit_unknown_result` is therefore harmless.
Outputs, `result/` and `done/` are written, and `job/` and `claim/` cleared, in one transaction. Every read is
key-ordered and every container iterated is a `std::vector`. No PJRT or Vulkan call runs on the Flow network
thread: real clusters use `createGenericThreadPool()` and the simulator uses
`CoroThreadPool::createThreadPool()`, as the RocksDB engine does.

## Gates

Every gate here is one of four kinds, and each carries a reverse control: a known-broken case that must turn it
red, run on the path the gate claims to check.

- Control. A guest that only exits gives the same final state on the C++ emit, the SPIR-V emit and
  `FlowRVStore`, and an empty batch dispatches and returns nothing. The reverse controls are an emit that does
  not mask shift amounts, `SRA` emitted as `SRL`, division by zero returning 0, a job cut one instruction past
  its ECALL, a kernel with a group-memory race, which the static check must reject, an f32 path with its
  subnormal fallback removed, and a three-f32 multiply that drops TwoProd's error term.
- Invariant. On every run, fuzzed ones included, the C++ emit, the SPIR-V emit (interpreted and translated),
  and `FlowRVStore` give the same trace (pc, registers, memory writes) at every instruction. A guest run as one
  job, cut at every ECALL, or cut at random fuel points ends in the same state. Under the simulator with
  routing chosen by BUGGIFY, `Unseed` is the same on every route, and a planted bit flip on the GPU route must
  change it. `x0` stays zero, the pc stays aligned, fuel only falls, a job writes only pages it declared, and
  the same seed run twice gives the same bytes.
- Gold. Outputs come from sources that are not ours: the RISC-V architecture test signatures for `rv64i`, `m`,
  `a` and `c`, with sail-riscv 0.12, the formal model of the specification, as the oracle and Spike as a second
  opinion (both in the pinned nixpkgs); the `Unseed` of every `FlowRVStore*.toml`, recorded before the
  interpreter changes; the cube guest's state digest after N ticks; for StableHLO kernels in `xla` mode, XLA
  CPU's outputs from `gen_stablehlo_cases.py`; for the hardware f32 operations and the three-f32 f64
  operations, Berkeley SoftFloat's correctly rounded results; and for the limb reduction, the exact sum
  computed in rational arithmetic in Lean, rounded once. A deliberately wrong golden value in each file must
  fail.
- Fuzz. Random valid encodings across I, M, A, C, F, D and the SIMT extension, operands biased to subnormals
  and to the edges of the three-f32 range, blocks whose exponents span the limb window, illegal encodings for
  traps, register and memory state biased to edge values (`INT64_MIN`, −1, 0, shift amounts 63 and 64), random
  cut points and random routes, compared step by step across the emits, `FlowRVStore` and sail-riscv. It is
  seeded, so a failure replays, and every defect it finds is minimized into gold for good. With the
  unmasked-shift emit planted, it must find the defect within a fixed iteration budget.

## Rollout

The work lands in levels, each done when its gates are green.

- Level 1 is the Lean interpreter for `rv64i`, emitted to C++ and SPIR-V and run on both cards and the CPU,
  with the four gates and a measured GPU round trip and throughput. Then `m`, `a` and `c`.
- Level 1b is F and D: hardware f32 with the subnormal fallback, f64 as three f32s, each swept against
  SoftFloat on both cards and the CPU.
- Level 2 is the SIMT extension in the interpreter and in both targets, `DISPATCH`, and the translator. Its
  first kernel is ggml-rd's group-memory `mul_mat`, compiled to RISC-V and bit-identical on every device, first
  with its pinned tree and then with the limb reduction across both cards.
- Level 3 is the Flow jobs and the routing, with the recruited role and its keyspace, both cards working
  together, and the BUGGIFY routing gate. CORE.md and PROTOCOL.md gain the extension and `DISPATCH`.
- Level 4 is StableHLO through pjrt-rd's lowering, then the optional native-kernel and XLA paths, and later a
  set of roles across hosts, which needs recruitment of role sets the fork does not have yet.

The knob defaults to off, `ProcessClass` is unchanged, and `ServerDBInfo` gains one optional interface appended
at its end, as `islandAuthority` did. `contract-ggml-rd-guest` is fetched in `flake.nix` at a pinned commit, as
`.#godot-engine-source` is.

## Alternatives

- Native GPU kernels as the deterministic path. ggml-rd's Slang kernels run at the hardware's float speed, but
  equality across devices needs every kernel audited for contraction, denormals, builtins and summation order,
  and the serial siblings the CPU runs do not yet compute the GPU's trees. They remain the optional fast path.
- Many scalar RISC-V harts, one per GPU thread. Each lane fetches and decodes on its own and the lanes drift
  apart at every branch. SIMT in the ISA keeps the warp on one PC.
- The RISC-V vector extension instead of SIMT. RVV would need soft-float rewritten in vector integer operations
  and the grid loop vectorized by the compiler. Slang kernels are already written per thread, which is SIMT,
  and soft-float runs per lane unchanged.
- XLA as the default. It covers all of StableHLO, but its CPU and GPU kernels differ and neither runs under the
  simulator.
- IREE compiled ahead of time. Its kernels for each target share no source, so the simulator would need a
  second implementation to agree with.
- Work inside storage servers. That puts device faults and stalls into durability and read latency.

## Risks and open questions

The design is not a measured result.

- The GPU round trip and the throughput of an interpreted and a translated warp are unmeasured, and they decide
  where the routing threshold sits and whether the GPU path pays at all.
- The hardware f32 path assumes that add, multiply and fused multiply-add are correctly rounded whenever no
  operand or result is subnormal, on both cards and the CPU. Vulkan's precision rules and the RTE guarantee say
  so, but the gold sweeps against SoftFloat are the evidence. A device that fails them runs that operation in
  soft-float.
- Three f32s are an f64 only while the low limb stays normal and the integer exponent carries the range. The
  rounding to 53 bits must be checked against SoftFloat over f64's special values, and the fuzz gate aims at
  that range's edges.
- The limb reduction is exact only within its window, and three limbs fix that window's width. Whether the
  cut-off below it is acceptable for physics and for inference is a question for the workloads, and more limbs
  cost more passes.
- Adding F and D with a fixed rounding mode to the machine changes CORE.md's `rv64imac`. AVBD already needs it,
  but the amendment is the operator's call.
- 64-bit registers cost two 32-bit ones on the GPU, and the subnormal fallback is soft-float. The translator
  recovers interpretation overhead, not those.
- A RISC-V register file is 256 bytes per lane. Occupancy on the 4090 and the 3090 depends on how much of it
  the translator keeps on chip, and an `rv32` kernel profile would halve it, at the price of amending CORE.md's
  `rv64imac`. Measure first.
- The emitter has to leave no undefined behaviour in C++ or SPIR-V. The fuzz gate's edge values exist for that,
  and sail-riscv is the judge.
- The static race check for group memory has to be sound, or the CPU and the GPU can disagree on a racy kernel.
  A runtime check in the CPU target is its backstop.
- WebGPU's lack of 64-bit integers keeps the browser on the CPU target until the emitter lowers to 32-bit
  pairs.

---

## Changelog

- v1 (Draft) — 2026-12-19: initial draft. GuestRV emitted from Lean to the CPU and the GPU, a SIMT extension to
  the RISC-V machine, f32 on the FP32 units where they round exactly, f64 as three f32s, sums and dot products
  as three int16 limbs, guest runs cut into Flow jobs at their ECALLs, latency-bound jobs on the CPU and
  throughput-bound jobs on both GPUs, StableHLO as a front-end, and gates of four kinds: control, invariant,
  gold and fuzz.


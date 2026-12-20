# Accelerators: GuestRV on the CPU and the GPU, kernels in Lean MicroC (v1)

**Status:** Draft · **Contributors:** K. S. Ernest (iFire) Lee; V-Sekai

Only RISC-V runs. Every program the system stores, ships and executes is an `rv64imac` ELF on the GuestRV ECALL
ABI ([CORE.md](CORE.md)), and what changes is where GuestRV runs: on the CPU, as today, and on the RTX 4090 and
RTX 3090. To use a GPU, the RISC-V machine gains a small SIMT extension, a lane index and a workgroup barrier,
so one ELF describes a whole workgroup of lanes. GuestRV is written once in Lean MicroC and printed twice, to C
for the CPU and to Slang, then SPIR-V, for the GPU. On the GPU a workgroup's harts run as the lanes of a warp;
on the CPU they run one barrier phase at a time. The SPIR-V is GuestRV itself, the executor, in the way x86
code is GuestRV on the CPU; it is never content. Kernels are written in MicroC too and compile to RISC-V ELFs
like any guest. Tensor work enters as ONNX, becomes StableHLO 1.22.0, and lowers to MicroC kernels, so it also
arrives as RISC-V. A guest run is cut at its ECALLs into Flow jobs, latency-bound work stays on the CPU and
throughput-bound work goes to the GPUs. Only the printer the GPU path depends on is built so far.

RISC-V's integer arithmetic is the same on a CPU and a GPU, and a race-free kernel means the same thing in any
lane order, so a job's bytes do not depend on where it ran, and the determinism gate covers the GPU as well as
the CPU.

---

## Kernels in MicroC

A kernel is a MicroC function run once per lane. It adds three things to MicroC.

| Builtin        | Meaning                                                                                                              |
| -------------- | -------------------------------------------------------------------------------------------------------------------- |
| `laneIndex`    | An expression: this lane's index in its workgroup. A workgroup index and the grid size come the same way.            |
| `barrier`      | A statement: every lane of the workgroup reaches it before any lane passes it. Allowed only in uniform control flow. |
| `shared` array | A workgroup-scoped array, up to 48 KiB, the Vulkan limit on both cards. Buffers are the device-wide arrays.          |

`evalKernel` in Lean defines what a kernel means. It runs every lane, in lane order, up to the next barrier,
then the next phase, with each lane's variables kept apart and shared arrays and buffers common to all lanes. A
kernel whose result depends on the lane order has a race, and `evalKernel` refuses it; it checks by running the
lanes forward and in reverse, and it refuses to check on all-zero inputs, where a race is invisible. A kernel
that `evalKernel` accepts has one meaning whatever order the lanes run in, which is what lets a GPU run them in
parallel and a CPU run them one after another. A kernel carries a fuel bound, as MicroC's `while_` does, so it
always terminates. The builtins live in a kernel layer over Trust-Lean's AST, so the language's existing proofs
stand unchanged.

## One artifact: a RISC-V ELF with SIMT

A kernel is printed as C for one lane, with `laneIndex` and `barrier` as the SIMT extension's two instructions,
and compiled with `clang --target=riscv64 -march=rv64imac` (the instructions are emitted with the assembler's
`.insn` directive, so no compiler change is needed). The ELF is content-addressed like any guest. The extension
sits in the opcode space RISC-V reserves for custom extensions, so the base ISA stays standard:

| Part              | Meaning                                                                                      |
| ----------------- | -------------------------------------------------------------------------------------------- |
| Lane CSRs         | Read-only: the lane index, the workgroup index, the workgroup size and the number of groups. |
| `bar`             | A workgroup barrier.                                                                         |
| The shared window | A workgroup-scoped address range, up to 48 KiB, for `shared` arrays.                         |

The extension and `DISPATCH` (below) are additions to the machine CORE.md names, so CORE.md and PROTOCOL.md
gain an append-only entry for them when the first kernel ELF runs on GuestRV.

## GuestRV, written once, on the CPU and the GPU

GuestRV's step function (fetch, decode, execute, and the lane state) is written in MicroC and printed by the
same two printers the first proof built. The C print runs on the CPU: it runs a workgroup's harts one at a time
up to each `bar`, the order `evalKernel` uses, and it is what the simulator runs. The Slang print runs on the
GPU: each hart is a GPU lane, a workgroup's harts are a GPU workgroup, and `bar` is the GPU's group barrier.
Every hart in a workgroup runs the same ELF, so a warp fetches mostly one instruction at a time. When lanes
branch apart, the warp runs the lanes whose program counter is lowest, which brings them back together at the
end of every `if` and loop of structured code without any extra instruction.

GuestRV is integer-only (rv64i and, growing by frontier learning, the integer vector extension Zve64x at VLEN
128), so its two prints agree bit for bit, and it is MicroC, so its semantics are Lean's and
its prints are checked against that. The RISC-V specification judges what those semantics must be, through
sail-riscv 0.12, the specification's formal model, with Spike as a second opinion. A hart is a user-mode hart:
every reserved encoding raises illegal-instruction, a trap leaves the state as it was and records its mcause,
and an ECALL stops the hart for the host. GuestRV replaces the interpreter in `FlowRV.h` and `FlowRVStore.cpp`.
FlowRV is checked on legal programs only, since it tolerates encodings the specification reserves (an unused
funct3 in OP-32 and OP-IMM-32, any funct7 for add and the right shifts, a load with funct3 7); where the two
differ, FlowRV is wrong. FlowRV is deleted once GuestRV runs everything it runs (`m`, `a`, `c`, F and D, the
F/D status registers, the Linux system-call bridge and the tick hypercall) and netphysd steps its islands on
GuestRV; the `feat/flowrv-rv64imac` decoder work moves into the MicroC source rather than landing twice.

An interpreter on a GPU costs speed. A RISC-V register file indexed by `rs1` lives in the GPU's local memory,
256 bytes per hart, and each instruction pays for its decode. The first proof measured the ceiling, the same
kernels printed straight to SPIR-V; GuestRV on the GPU is measured against it, and the gap decides which work
goes to the GPU at all.

## Numbers beyond 32 bits

MicroC has no floating point today, and a kernel's numbers are integers. That suits the authoritative tick,
which already works in `int16` velocities and `int64` micrometre positions. Floating point comes in three
steps, each kept exact on every device.

Sums and dot products come first, as integer limbs, three `int16`s per f32. Each element's 24-bit significand,
aligned to the largest exponent in its block, is cut into three 8-bit limbs held in `int16`s. Limb products are
exact and accumulation in 32 or 64 bits is exact and associative, so the reduction can run in any order, any
tree, any split across workgroups and across both cards, with one rounding at the end. Within the block's
window the result is the correctly rounded exact sum. A term far below the block's largest is cut at a fixed
bit position, which is a defined result on every device rather than an exact one. This is integer code, so it
needs nothing beyond `rv64imac`'s M extension. An `int8`-limb variant would reach the cards' accelerated
4×`int8` dot product.

f32 on the hardware comes second, once MicroC and GuestRV gain f32 operations (the F extension with the
rounding mode fixed), which GuestRV carries out on the FP32 units. Both cards guarantee round-to-nearest-even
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
that matches XLA CPU's reference cases in `gen_stablehlo_cases.py`.

## Flow jobs

A GPU cannot serve an ECALL, since it has no FoundationDB and no Flow, so a guest run is cut at its ECALLs. A
job is a pure function of the ELF digest, the hart state, the memory pages the job declares, and the reply to
the previous ECALL, and it returns the new state, the dirty pages, and the next ECALL request, `EXIT`, or
out-of-fuel. Flow owns everything between jobs: it serves `BYTE_GET` and range reads from FoundationDB, stages
`BYTE_SET`, commits under the lease, and schedules the next job. This is GuestRV's stateless re-step one level
down. State lives outside the executor between jobs, so a job can be retried, moved to another node, or
memoized by its inputs.

A guest starts a kernel with one new ECALL, `DISPATCH(kernel ELF digest, grid, bindings)`. A kernel is a pure
function with no ECALLs and no world access, the way `BYTE_GET` is pure, so the guest keeps every decision and
every commit. GuestRV runs the kernel ELF on the CPU or on a GPU, and the bytes are the same.

## Routing: latency to the CPU, throughput to the GPU

A GPU job pays one submit and fence round trip before its first instruction, and a CPU job starts at once. The
routing rule follows from that cost.

| Work                                                                                                      | Device | Why                                                                                                            |
| --------------------------------------------------------------------------------------------------------- | ------ | -------------------------------------------------------------------------------------------------------------- |
| The tick's guest step inside the 15.6 ms budget: one hart, an ECALL every few hundred instructions        | CPU    | Every ECALL would cost a GPU round trip.                                                                       |
| Anything whose result is needed this tick                                                                 | CPU    | Unless it is on the t+1 schedule ([LOCKSTEP.md](LOCKSTEP.md)), which hides GPU latency as it hides the commit. |
| Kernel ELFs: ONNX and StableHLO lowered to MicroC, tensor maths, wide physics                             | GPU    | Wide and long, with almost no ECALLs.                                                                          |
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
- A warp runs one ELF. Its harts mostly share a program counter, so fetch and decode are mostly one per warp,
  and the lowest-program-counter rule keeps divergent lanes few and short.
- Several batches are in flight per card. Upload, dispatch and download of successive batches overlap, so the
  round trip is paid once per pipeline, not once per batch.
- The CPU runs GuestRV's C print, pinned to cores the Flow network thread and FoundationDB do not need. Its
  lane loop is written for the compiler to vectorize over AVX2 where harts share a program counter.
- llvmpipe runs GuestRV's Slang print on the CPU with 8-wide subgroups. It is a third check on the print, not a
  production path.

## ONNX and StableHLO as front-ends

Tensor work arrives as an ONNX model and leaves as RISC-V. The path is ONNX, then StableHLO, then MicroC
kernels, then kernel ELFs. Each step is a translation checked against the one before it, and nothing but the
last runs.

The StableHLO contract is one version, 1.22.0. It is the version `jaxlib` 0.12.0.1 in the pinned nixpkgs
reports as current (`get_current_version`, API version 9), and the JAX that produced pjrt-rd's reference cases
and serves as the XLA CPU reference. A module is a portable artifact serialized at target 1.22.0 and
content-addressed by those bytes. An artifact at any other version is refused when it is enqueued, including
versions the same `jaxlib` can read (its floor is 0.9.0, and its four-week and twelve-week targets are 1.18.0
and 1.16.3), because two versions would mean two meanings for one digest. Moving to a later version is an
append-only change: a new entry here and in the changelog, the gold cases generated again, and modules at the
old version kept as they are.

The pinned nixpkgs packages no ONNX-to-StableHLO converter: it has `onnx` 1.23.2 and `onnxruntime` 1.27.1, but
not onnx-mlir, torch-mlir or jaxonnxruntime. Two candidates fit. jaxonnxruntime turns an ONNX graph into JAX,
and the pinned `jaxlib` then exports StableHLO at 1.22.0 by itself. onnx-mlir has its own ONNX-to-StableHLO
conversion. Either has to be packaged in the flake. onnxruntime 1.27.1 on the CPU gives each ONNX model's
reference outputs.

StableHLO lowers to MicroC kernels through the graph pjrt-rd already builds from a module
(`contract-ggml-rd-guest`): each node becomes a MicroC kernel, written in Lean beside the morton layer's
functions and proved where it can be, and a module becomes a sequence of `DISPATCH` calls. A kernel that uses
group memory runs with its barriers, so every device computes the same summation tree by construction, and each
`reduce` and `dot_general` carries the `exact` or `xla` mode above.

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

| Key                                 | Value                                                                                    |
| ----------------------------------- | ---------------------------------------------------------------------------------------- |
| `blob/<sha256>/<chunk>`             | A kernel ELF, a guest ELF, an ONNX model, a StableHLO module, a tensor or a memory page. |
| `job/<versionstamp>`                | The job's inputs by digest, and a route preference that never affects its result.        |
| `claim/<versionstamp>`              | The claiming role's epoch and the claim version.                                         |
| `result/<inputs-digest>/<identity>` | The job's outputs by digest, or its error, with the device record as metadata.           |
| `done/<versionstamp>`               | The result key, written in the transaction that clears `job/` and `claim/`.              |

A claim is checked against the role's epoch, fenced the way `NetphysLease.h` fences island leases, so a stale
role cannot commit after its successor. A result is memoized by its inputs' digest and the executor's identity
(the GuestRV source commit and the SIMT extension's version), which leaves out the device, because every device
gives the same bytes. Re-running a job after a crash or a `commit_unknown_result` is therefore harmless.
Outputs, `result/` and `done/` are written, and `job/` and `claim/` cleared, in one transaction. Every read is
key-ordered and every container iterated is a `std::vector`. No Vulkan call runs on the Flow network thread:
real clusters use `createGenericThreadPool()` and the simulator uses `CoroThreadPool::createThreadPool()`, as
the RocksDB engine does.

## Gates

Every gate here is one of four kinds, and each carries a reverse control: a known-broken case that must turn it
red, run on the path the gate claims to check.

- Control. A kernel ELF gives the same buffers from `evalKernel`, from GuestRV's C print on the CPU, from
  GuestRV's Slang print on each card, and from sail-riscv. The reverse controls are a print with an operator
  changed (`^` printed as `|`), whose bytes must differ, a kernel that shifts by 32, a kernel whose lanes read
  a neighbour's cell in the phase it is written, and a tree whose lane test is off by one, each of which
  `evalKernel` must refuse. A control must change the meaning: `<` printed as `<=` in the tree changes no bytes
  under lockstep, because every extra lane writes a cell its own phase reads before the write, so it is a race
  for `evalKernel` to refuse, not a byte-level control.
- Invariant. On every run, fuzzed ones included, GuestRV's two prints give the same state (pc, registers,
  memory, cause) for every hart, and x0 stays zero. A guest run as one job, cut at every ECALL, or cut at
  random fuel points ends in the same state. Under the simulator with routing chosen by BUGGIFY, `Unseed` is
  the same on every route, and a planted bit flip on the GPU route must change it. A race-free kernel gives the
  same result for any lane order.
- Gold. Outputs come from sources that are not ours: the RISC-V architecture tests for `rv64i`, `m`, `a` and
  `c`, with sail-riscv 0.12, the specification's formal model, as the oracle and Spike as a second opinion,
  both in the pinned nixpkgs, run against GuestRV on the CPU and on each card; the `Unseed` of every
  `FlowRVStore*.toml`; `evalKernel` and the proved MicroC evaluators; for ONNX models, onnxruntime 1.27.1's
  outputs; for StableHLO kernels in `xla` mode, XLA CPU's outputs from `gen_stablehlo_cases.py`; and for the
  limb reduction, the exact sum in rational arithmetic in Lean, rounded once. A deliberately wrong golden value
  in each must fail.
- Fuzz. Random valid encodings across I, M, A, C and the SIMT extension, illegal encodings for traps, register
  and memory state biased to edge values (0, −1, `INT64_MIN`, shift amounts 63 and 64), random race-free
  kernels, random workgroup sizes, lane orders, cut points and routes, compared across GuestRV's prints,
  sail-riscv and Spike. It is seeded, so a failure replays, and every defect it finds is minimized into
  gold for good. With a defect planted in the printer, it must find it within a fixed iteration budget.

## The first proof

`layers/microcKernel/run_proof.sh` ran on 2026-12-19 on the reference desk and printed `PROOF_PASS`. It proves
the piece the GPU path depends on: a MicroC program, printed to Slang and to C, means the same thing as
`evalKernel` on every device here. Its two kernels are a vector add over 4 groups of 64 lanes, and a tree over
256 lanes with a barrier per level and a combine that is not associative (`p * 31 + q`), so its value depends
on the tree's shape.

| Path                                                      | Result | Submit-to-fence round trip, median (p99) |
| --------------------------------------------------------- | ------ | ---------------------------------------- |
| `evalKernel` in Lean (the gold)                           | gold   | —                                        |
| Slang print, SPIR-V on the RTX 4090                       | match  | 29.4 µs (38.7)                           |
| Slang print, SPIR-V on the RTX 3090                       | match  | 43.1 µs (48.3)                           |
| Slang print, SPIR-V on llvmpipe (the CPU)                 | match  | 47.2 µs (78.7)                           |
| Work-item-loop C print, native x86                        | match  | —                                        |
| Work-item-loop C print, `rv64imac` under qemu-user 11.1.2 | match  | —                                        |

All four planted defects were refused. Two lessons from the run are now rules: the off-by-one tree passed the
race check at first, because the check ran on all-zero inputs, so the check now refuses inputs that are all
zero; and the `<=` print changed no bytes, so it became a race control rather than a printer control. In this
run the kernels' own SPIR-V ran on the cards directly. That is not the design, since only RISC-V runs; it is
the speed ceiling GuestRV on the GPU is measured against, and the round trips bound the routing threshold from
below.

## The GuestRV proof

`layers/microcKernel/guestrv_proof.sh` ran on 2026-12-19 on the reference desk and printed
`GUESTRV_PROOF_PASS`. GuestRV's step for `rv64i` (`lean/GuestRV.lean`) has its meaning from Trust-Lean's
`evalMicroC_uint64`, which gives the gold for every hart of a case file; the harness that runs it a step at a
time is first checked against one evaluation of the whole loop. Seeded random programs ran in two mixes:
`spec`, whose control flow only goes forward so that every hart ends in a trap, with reserved encodings,
misaligned jump targets, accesses outside the hart's memory, EBREAK and random words; and `loops`, legal code
with backward branches that runs to its budget.

| Cases                  | Harts | Instructions | Gold, C native, C as `rv64imac`, RTX 4090, RTX 3090, llvmpipe | Judge                               |
| ---------------------- | ----- | ------------ | ------------------------------------------------------------- | ----------------------------------- |
| `spec`, seeds 1 to 4   | 512   | 21,778       | all match                                                     | sail-riscv and Spike: 0 differences |
| `loops`, seeds 1 and 2 | 256   | 685,320      | all match                                                     | FlowRV matches                      |
| Speed program          | 4,096 | 13,647,872   | C native, both cards and llvmpipe match FlowRV                | —                                   |

The `spec` harts ended in every trap a user-mode `rv64i` hart can raise: misaligned target, fetch access fault,
illegal instruction, breakpoint, load and store access fault, and ECALL. sail-riscv judged every hart,
configured to `rv64i` with Zicsr and Zifencei and to perform misaligned loads and stores, as GuestRV does; the
specification leaves that choice to the execution environment. Spike, which traps misaligned accesses and has
no option to do otherwise, judged the harts that made none, about half. All three controls failed as they must:
the print with arithmetic right shifts printed as logical ones differed from the gold and the judge refused it
(18 differences), and cases in which nothing runs were refused.

The speed program computes `c[i] = (a[i] + 3 b[i]) ^ (a[i] >> 5)`, the vector add of the first proof, in 13
instructions per element over 256 elements per hart. The ceiling is that kernel's own SPIR-V over the same
1,048,576 elements. Times are the dispatch between GPU timestamps, buffers in device memory.

| Device   | GuestRV, median | Guest instructions per second | Direct kernel, median | GuestRV against the ceiling |
| -------- | --------------- | ----------------------------- | --------------------- | --------------------------- |
| RTX 4090 | 939.6 µs        | 14.5 billion                  | 9.2 µs                | 102 times slower            |
| RTX 3090 | 1,184.3 µs      | 11.5 billion                  | 16.4 µs               | 72 times slower             |
| llvmpipe | 29,127.5 µs     | 0.47 billion                  | 879.1 µs              | 33 times slower             |

The C print runs the same 13.6 million instructions natively in about 0.14 s on one core, about 100 million a
second, so a card is 115 to 145 times one core of the desk for this work. Before buffers moved to device
memory, the RTX 3090, which has no resizable BAR here, read them from system memory and ran the direct kernel
70 times slower; times taken across the bus measure the bus.

## Rollout

The work lands in levels, each done when its gates are green.

- Level 1 is GuestRV in MicroC for `rv64i`, then `m`, `a` and `c`, printed to C and Slang, judged by sail-riscv
  and Spike on the CPU and on both cards, with the SIMT extension's lane CSRs and `bar`. Its
  first kernels are the first proof's two, compiled to ELFs and run by GuestRV on every device against
  `evalKernel`, with GuestRV's speed on the GPU measured against the ceiling.
- Level 2 is the limb reduction and `mul_mat` as kernel ELFs across both cards at once, and the Lean proof that
  the CPU's phase-by-phase schedule preserves meaning for race-free kernels.
- Level 3 is Flow jobs and routing, `DISPATCH`, the recruited role and its keyspace, and the BUGGIFY routing
  gate. CORE.md and PROTOCOL.md gain the SIMT extension and `DISPATCH`.
- Level 4 is the front-ends: an ONNX-to-StableHLO converter in the flake, StableHLO 1.22.0 lowered to MicroC
  kernels, onnxruntime as the reference; then f32 and three-f32 f64, and later a set of roles across hosts,
  which needs recruitment of role sets the fork does not have yet.

The knob defaults to off, `ProcessClass` is unchanged, and `ServerDBInfo` gains one optional interface appended
at its end, as `islandAuthority` did.

## Alternatives

- Kernels printed straight to SPIR-V and run as themselves. It is the fastest path, and the first proof
  measured it, but it runs something other than RISC-V, and the operator has ruled that only RISC-V runs.
- Native GPU kernels (ggml-rd's Slang kernels) or XLA's PJRT plugins as executors. They are fast and cover more
  of StableHLO, but they run something other than RISC-V, and their float results differ across devices.
- Many scalar harts per GPU with no SIMT extension. Each hart would run a whole workgroup's work by itself, and
  lanes within a workgroup could not run in parallel.
- The RISC-V vector extension instead of a SIMT extension. It would need soft-float rewritten in vector integer
  operations and the grid loop vectorized by the compiler, while MicroC kernels are already written per lane.
- A RISC-V-to-SPIR-V translator in place of the interpreter. It would be faster, and it stays a possible later
  step behind the same gates, but it has to recover structured control flow from branches, and the interpreter
  comes first.
- IREE compiled ahead of time. Its output is not RISC-V for the GPU, and its kernels for each target share no
  source.
- Work inside storage servers. That puts device faults and stalls into durability and read latency.

## Risks and open questions

The design is not a measured result.

- GuestRV on a GPU is an interpreter, measured at 72 to 102 times slower on the cards than the same function as
  a direct kernel (the GuestRV proof). Only very parallel work pays for the GPU until that gap closes:
  registers in shared memory or GPU registers, decode cached per workgroup, and superinstructions are the
  levers.
- The lowest-program-counter rule reconverges structured code; code that `clang` lays out with backward
  branches into the middle of a loop could keep a warp split longer. MicroC's structure makes this rare, and
  the measurement will show it.
- The barrier inside the GPU interpreter must be reached by every lane of the workgroup in uniform control
  flow, or a warp can hang on the GPU while the CPU passes.
- The ONNX-to-StableHLO converter is jaxonnxruntime, pinned in the flake (`nix run .#onnx-to-stablehlo`), with
  its self-test as a flake check. Its operator coverage is jaxonnxruntime's, so a model with an operator it
  lacks stops at conversion; each such operator is a handler to add.
- The CORE.md amendment adds the SIMT extension and `DISPATCH` to the machine. It is the operator's call.
- The three-limb window, the f32 subnormal fallback and the three-f32 rounding all need sweeps against
  SoftFloat before they are trusted.
- MicroC has no division operator and no floating point. General division and f32 are additions to the language
  and its proved printer.

---

## Changelog

- v1 (Draft) — 2026-12-19: initial draft. Only RISC-V runs: kernels written once in Lean MicroC compile to
  `rv64imac` ELFs with a SIMT extension; GuestRV, written once in MicroC, runs them on the CPU and, printed to
  Slang, on both GPUs; guest runs are cut into Flow jobs at their ECALLs, latency-bound jobs on the CPU and
  throughput-bound jobs on the GPUs; tensor work enters as ONNX, then StableHLO 1.22.0, then MicroC kernels;
  sums as three `int16` limbs; gates of four kinds; and the first proof, the MicroC printers bit-identical
  across Lean, both GPUs, llvmpipe, native x86 and `rv64imac`.
- v1 (Draft) — 2026-12-19: the RISC-V specification, through sail-riscv and Spike, judges GuestRV; FlowRV is
  checked on legal programs only and is to be deleted. Added the GuestRV proof: GuestRV's `rv64i` step in
  MicroC matches its gold on both cards, llvmpipe, native x86 and `rv64imac`, with zero differences from
  sail-riscv and Spike, at 72 to 102 times below the direct kernel on the cards.
- v1 (Draft) — 2026-12-19: ONNX enters through jaxonnxruntime in the flake: `onnx-to-stablehlo` refuses any
  version but jax 0.12.0.1 with StableHLO 1.22.0 (API 9), checks its outputs against onnxruntime 1.27.1, and
  writes StableHLO text and a 1.22.0 portable artifact.
- v1 (Draft) — 2026-12-19: GuestRV gains part of Zve64x (VLEN 128): vsetvl*, the vector CSRs, unit-stride loads
  and stores, integer arithmetic, shifts, compares, merges, reductions and the scalar moves. It grows by frontier
  learning, recorded in `layers/microcKernel/CHANGELOG.md`: six levels of 8 seeds each, judged by sail-riscv, each
  calibrated by a planted defect found 8 of 8. The vector register file slows the GPU speed program by a third.
- v1 (Draft) — 2026-12-19: GuestRV gains the rest of Zve64x memory as sail-riscv orders it: strided, indexed
  and segment accesses, whole-register and mask loads and stores, and fault-only-first loads. The seventh level,
  `memory-modes`, is 8 of 8 with its planted defect found 8 of 8, and the six earlier levels stay 8 of 8.
- v1 (Draft) — 2026-12-19: GuestRV gains Zve64x integer multiply, divide and multiply-add (divide by shift and
  subtract, since MicroC has none). A store that runs past the window's end now writes its bytes below the end
  before it faults, as sail does; the frontier found that in code earlier seeds had passed. The eighth level,
  `multiply-divide`, is 8 of 8 with its planted defect found 8 of 8 (iterations 5 and 6).
- v1 (Draft) — 2026-12-19: GuestRV gains Zve64x widening and narrowing integer instructions: widening add,
  subtract, multiply and multiply-add, widening reductions, narrowing shifts, and vzext/vsext, with sail-riscv's
  register-overlap rules. The ninth level, `widen-narrow`, is 8 of 8 with its planted defect found 8 of 8
  (iteration 7). Random words found the next frontier, fixed-point arithmetic.
- v1 (Draft) — 2026-12-19: GuestRV gains Zve64x fixed-point arithmetic (saturating add and subtract, vsmul,
  scaling shifts, averaging add and subtract, narrowing clips, rounding by vxrm and vxsat) and vmv<n>r.v. It
  follows sail 0.12 bug for bug where Spike differs (vssubu leaves vxsat clear). All ten levels are 8 of 8 with
  their planted defects found 8 of 8 (iteration 8).

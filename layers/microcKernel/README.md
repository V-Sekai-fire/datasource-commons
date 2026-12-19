# microcKernel

SIMT kernels written once in Trust-Lean MicroC, given meaning by `evalKernel` in Lean, and printed to Slang (SPIR-V
for a GPU) and to work-item-loop C (an `rv64imac` ELF for GuestRV, or native code). The design is
[`ACCELERATOR.md`](../vsekaiCommons/design/ACCELERATOR.md); `run_proof.sh <out-dir> <device>...` is its first proof
and prints `PROOF_PASS` or `PROOF_FAIL`.

GuestRV, the RISC-V interpreter written once in MicroC (`lean/GuestRV.lean`, `rv64i` and part of Zve64x so far), is judged by the
RISC-V specification through sail-riscv and Spike. `guestrv_proof.sh <out-dir> <device>...` checks its gold against
the C print (native and as an `rv64imac` ELF), the Slang print on each device, the judge and FlowRV, runs its
planted controls and times it against the direct kernel; it prints `GUESTRV_PROOF_PASS` or `GUESTRV_PROOF_FAIL`. The
tools it needs are named at its top. GuestRV grows by frontier learning: `guestrv_frontier.sh <out-dir>` runs each
Zve64x level over 8 seeds against the judge, with a planted defect a level that must be found 8 of 8, and
[`CHANGELOG.md`](CHANGELOG.md) records each iteration.

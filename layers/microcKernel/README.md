# microcKernel

SIMT kernels written once in Trust-Lean MicroC, given meaning by `evalKernel` in Lean, and printed to Slang (SPIR-V
for a GPU) and to work-item-loop C (an `rv64imac` ELF for GuestRV, or native code). The design is
[`ACCELERATOR.md`](../vsekaiCommons/design/ACCELERATOR.md); `run_proof.sh <out-dir> <device>...` is its first proof
and prints `PROOF_PASS` or `PROOF_FAIL`.

# hidama-flowrv

FlowRV, the deterministic RISC-V (RV64GC) interpreter hidama runs its guests on:

- `include/flowrv/FlowRV.h`: the interpreter, its ELF loader and the Linux-syscall bridge a glibc guest
  needs.
- `include/flowrv/IIoDriver.h`: the seam the bridge reads its clock, entropy and UDP through.
- `guests/`: smoke guests. `tests/conformance.cpp` runs `mjc_canary_guest.elf` on the syscall bridge
  alone and checks its N-body digest against the cross-host golden value, twice.

Header-only, C++20, no FoundationDB and no Flow. Consumers link `hidama::flowrv`.

The code comes from V-Sekai-fire/datasource-foundationdb, which keeps its history. Apache-2.0, see LICENSE.

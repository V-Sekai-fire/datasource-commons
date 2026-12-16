# interactor-avbd-guest

Rigid-cube physics with Augmented Vertex Block Descent (AVBD, Giles et al. 2025, after
[avbd-demo3d](https://github.com/savant117/avbd-demo3d)), written in Lean 4. The hot loops, the contact
records and the primal-dual solve, are Lean-authored Slang kernels (`slang/AvbdSlang`) that `slangc` turns into
C++, compiled for RV64 and run as a guest on the FlowRV interpreter.

- `lean/Cube/Engine.lean`: the world, the broadphase sweep and islands, and the step.
- `slang/AvbdSlang/Contacts.lean`: cube-cube and floor narrowphase, and contact records (anchors, warm start, basis, Jacobians).
- `slang/AvbdSlang/Solve.lean`: the AVBD primal and dual sweeps.
- `guest/`: the C++ hosts that bind the kernels to Lean, plus native build and profiling scripts.
- `frontier.sh`: the success harness. It runs 6 levels × 8 seeds against a fixed rule, and checks that each
  planted defect is caught.
- `translation.sh`: the range gate. Positions are integer-metre cells plus local parts (`guest/cube_layout.h`), so
  a scene moved by whole metres anywhere in the wire's Int64-micrometre range (about ±61 AU) steps bit for bit the
  same as at the origin. A planted 1e-11 m nudge must be caught.

FlowRV instructions per tick, all cubes awake, the same scenes and probe for both engines (desk, 2026-12-06):

| Cubes (layout) | AVBD | JoltPhysics ([interactor-jolt-guest](https://github.com/V-Sekai-fire/interactor-jolt-guest)) | AVBD ÷ Jolt |
|---|---|---|---|
| 16 (0, on the floor) | 138,595 | 215,203 | 0.64 |
| 8 (5, a tower) | 136,700 | 194,284 | 0.70 |
| 27 (6, a block) | 1,380,809 | 2,138,359 | 0.65 |
| 55 (7, a person on a chair) | 1,071,566 | 3,572,498 | 0.30 |
| 64 (6) | 4,099,231 | 6,312,781 | 0.65 |
| 125 (6) | 8,762,028 | 14,541,536 | 0.60 |
| 216 (6) | 16,065,089 | 27,534,956 | 0.58 |

## Build

In the nix devshell (`nix develop .`), with the pinned siblings:

```sh
git clone https://github.com/V-Sekai-fire/repository-riscv64-sysroot deps/repository-riscv64-sysroot
git clone https://github.com/V-Sekai-fire/interactor-lean-guest deps/interactor-lean-guest
sh tools/fetch-netphys-headers.sh deps/netphys
sh tools/build-guest.sh deps/repository-riscv64-sysroot deps/interactor-lean-guest deps/netphys   # build/rv64/cube.elf
```

`tools/build-guest.sh` emits the kernels (`slang/gen.sh`) and builds `guest/CMakeLists.txt`, which takes the Lean
runtime from interactor-lean-guest. `tools/gate.sh` runs the frontier and translation gates against a native
`bench` (`guest/build-native.sh`). CI (`.github/workflows/guest.yml`) does all of this on every pull request and
publishes a draft release from main. `guest/build-scratch.sh` is the older desk build, with the author's paths.

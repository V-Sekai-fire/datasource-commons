# guests/

The freestanding RISC-V (rv64imac) guests, and the engine they are built against.

## avbd, lean

Vendored here: small trees, built by the workloads in `fdbserver/workloads/`.

## The engine: fetched, not vendored

`guests/godot` used to carry the whole assembled Godot engine — 14,438 files, 7.9 M lines — in this
repository. It is a git-subrepo *assembly*, not a snapshot: `V-Sekai-fire/godot-4-8-stable` at base
`main 0bac82758eadc9fc00b2c80753f0dce3304d50bc` with `dev/double-release`, `dev/glslang`,
`dev/sandbox`, `dev/platform-web`, `dev/webgpu-rebase` and `dev/http3` merged onto it in that order
(each pinned to a commit in the old `guests/godot/assembly.txt`), plus the flake files of the branch
that assembled it.

The assembled tree is now a single commit in the engine repository, `pins/assembled-25471dd2`
(`780382cd0c1f1ab873a8af5a150882c0aba754ee`, parented on that base commit), and the flake fetches it:

    nix build .#godot-engine-source

No step of the `libfdb_c` or `fdbserver` build reads the engine, so nothing else changes.

### The recipe no longer reproduces the tree

Replaying the old `assembly.txt` with `assemble.sh` today yields
`113691b0bd8eea8f6a226a46cb7c1cd709d60580`, not the `25471dd2d30f9ab3fef2db6abc0d645d448ebcda` that
was vendored: 18,931 files against 14,438, the 4,497 extra being the `drivers/webgpu` set and more.
The vendored copy predates part of its own recipe, so the pin — the tree the guests were actually
built against — is what is recorded here, and the recipe stays in the engine repository's history.

## The cube-sandbox client: fetched, not vendored

`client/` was a git-subrepo copy of `V-Sekai-fire/hidama-cube-sandbox` at
`78147a4e188e19b3a85d68afccbdb51893c5d91f`. Nothing in this tree reads it; clone it where it is
needed, at that commit.

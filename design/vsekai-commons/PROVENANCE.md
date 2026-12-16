# V-Sekai Commons — sources and verification

Unlike its sibling `tidepool-fire`, whose files are competition rules vendored **byte-for-byte** from a
third-party upstream, these files are **first-party design docs**: our own, written here. There is no
committed oracle to drift from and no SHA table to keep — the authority is the running gate, not a pinned
text. The one external dependency is the **wire**: the entity packet these docs describe is specified in
`V-Sekai-fire/contract-entity-packet` (Lean, MIT) and its emitted C header is vendored into the fork, so the
docs summarise that contract and cite it for byte-exactness rather than restating it. This file records where
the design comes from and how to re-verify the claims the docs make.

## Source

- **The hidama design, specs and spikes** live in **`V-Sekai-fire/hidama-netphysd`** under `hidama-fdb/`
  (the archived `V-Sekai-fire/hidama-fdb` predates it); RFD serials are in `hidama-fdb/docs/rfd/SERIALS.md`.
- **The engine code** is this fork: the FlowRV/GuestRV interpreter and the hidama engine
  (`fdbserver/workloads/FlowRVStore.cpp`, `RelEngine.{h,cpp}`), and **netphysd** (`fdbserver/netphys/`), the
  cube authority these docs build on.
- **The cube sandbox page** is **`V-Sekai-fire/hidama-cube-sandbox`**.
- **The wire contract** is **`V-Sekai-fire/contract-entity-packet`** — the Lean 4 source of truth for the
  100-byte entity packet (`EntityPacket/Codec.lean`), golden-tested there, whose emitted
  `xr_grid_entity_packet.h` is vendored into the fork.

Keep these docs in step with the engine when the ABI or the relational model changes, and with
`contract-entity-packet` when the wire changes, the way `AGENTS.md` asks.

## Files

These files mirror `tidepool-fire`'s file set section-for-section, plus `GEOMETRY.md`, which has no
tidepool-fire counterpart (tidepool has no geometric IR). Each holds (a description, not a byte oracle):

| File | Mirrors (tidepool-fire) | Holds |
|---|---|---|
| `CORE.md`     | `CORE.md`     | The core contract — the one shared world, the vis-check, the ECALL ABI, SCULPT, the migration path, the rules. |
| `PRD.md`      | `PRD.md`      | The product — the build-and-share world, the machine and platform, the gate, how it wins, positioning. |
| `PROTOCOL.md` | `PROTOCOL.md` | The three closed wire contracts — the GuestRV ECALL ABI, the entity packet, and the content face. |
| `GEOMETRY.md` | _(none)_      | The geometric IR — CSG/SDF/Slug + `loop × keyframes × basis`, as the glTF extension `VSEKAI_geometry_csg_sdf`. |
| `core.json`   | `core.json`   | The numbers `CORE.md` fixes, that the gate / CUA / netphys tools check. |
| `PROVENANCE.md` | `PROVENANCE.md` | This file. |

## Licence

These are **first-party** V-Sekai docs under `design/`, covered by the FoundationDB fork's **Apache-2.0**
convention — edited freely as the design moves. The **wire contract they cite** is the exception: the
`contract-entity-packet` source and its emitted header are **MIT** (a vendored third-party licence) — the same
Apache-ours / MIT-vendored split `tidepool-fire`'s PROVENANCE draws, inverted: there the whole competition
file set is vendored MIT and frozen; here only the packet contract is.

## Regenerate / re-verify

There is nothing to re-copy; "re-verify" means **re-run the gate**, which is what makes the docs' claims
true. The gate passes at commit **`7605721`**: across seeds the two same-seed runs give a bit-identical
`Unseed`, node A reports **64** and node B **128** with no `SevError`, and the `NO_RESUME` control fails as
planted.

```bash
# in the nix devShell
cmake -G Ninja -S . -B build && ninja -C build fdbserver          # long gcc-16 compile; run as a systemd oneshot
clang --target=riscv64 -march=rv64imac -mabi=lp64 -nostdlib -nostartfiles -static \
  -fuse-ld=lld -O2 guests/godot_mainloop_guest.c -o godot_mainloop_guest.elf

# pass = fork-free + bit-identical Unseed across the two same-seed runs, no SevError; run twice per seed, across seeds
build/bin/fdbserver -r simulation -f fdbserver/workloads/FlowRVStoreGodotMainLoop.toml -s <seed> -b on
build/bin/fdbserver -r simulation -f fdbserver/workloads/FlowRVStoreGodotMainLoop.toml -s <seed> -b on

# the planted control MUST fail in the same run
build/bin/fdbserver -r simulation -f fdbserver/workloads/FlowRVStoreGodotMainLoop-control.toml -s <seed> -b on
```

The **wire** is re-verified separately, by its own contract: `V-Sekai-fire/contract-entity-packet` runs
`lake exe golden_check` against `packet_golden*.csv` and the `VERIFY.md` differentials keep the C, Python and
engine codecs in agreement. A wire change lands there first, then the emitted header is re-vendored here.

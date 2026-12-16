# V-Sekai Commons

Design and evidence for the V-Sekai Commons game authority, built on this FoundationDB 8.0 fork. Two registers
live here and are kept apart on purpose.

## The product vision (`design/`)

The closed-world core and the product built on it, a coherent draft set (`v1`, 2026-12-15). These describe the
target, not the running system.

- [design/CORE.md](design/CORE.md) — the core contract: one shared world, the vis-check, the GuestRV ECALL ABI, SCULPT, the party, the migration path.
- [design/PRD.md](design/PRD.md) — the product: the build-and-share world, the platform, the gate, the content lifecycle.
- [design/PROTOCOL.md](design/PROTOCOL.md) — the three closed wire contracts: the ECALL ABI, the entity packet, the content face.
- [design/GEOMETRY.md](design/GEOMETRY.md) — the geometric IR (CSG / SDF / Slug plus `loop × keyframes × basis`), as the glTF extension `VSEKAI_geometry_csg_sdf`.
- [design/core.json](design/core.json) — the numbers `CORE.md` fixes; holds the design targets.
- [design/CITATION.cff](design/CITATION.cff) — provenance and how to re-verify.

## Current status (`design/` status docs and `evidence/`)

The state of the FDB authority slice as it is actually built and measured. Where these differ from the vision,
these are the truth of the running system.

- [design/LOCKSTEP.md](design/LOCKSTEP.md) — the tick model: deterministic lockstep and t+1, with the failure modes.
- [design/INVENTORY.md](design/INVENTORY.md) — known knowns, known unknowns, and the measurement queue.
- [evidence/README.md](evidence/README.md) — the standing rule that a measured claim cites a reproducible run, and the measurement records.

## The one seam to watch

The vision targets a 64 Hz tick; the running system ticks at 20 Hz and a physics island measures 30 to 40,
because the FoundationDB commit dominates the budget. The design docs mark 64 Hz as the target and state the
running rate; `LOCKSTEP.md` carries the reasoning and `INVENTORY.md` tracks closing the gap with evidence.

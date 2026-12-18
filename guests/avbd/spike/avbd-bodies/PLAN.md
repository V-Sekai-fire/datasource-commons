# Plan: the AVBD body kinds into the live hidama demo (ifiregames/hidama)

The three spikes proved the physics in the **Lean oracle** and gave a universal acceptance gate
(`spike/avbd-bodies`, `at rest ∧ residual ≤ 1 mm`, planted controls). The live demo runs the **Slang kernel** —
as the netphysd resident guest ELF and as the same engine compiled to threaded wasm in the browser (`?sim=wasm`).
A green `main` commit auto-publishes to `ifiregames/hidama` (html + windows) via butler. Nothing goes straight from
the spike PRs to itch; it flows:

    interactor-avbd-guest (kernel) → cube.elf release → datasource-foundationdb (netphysd)
      → deploy off-live → deploy live → hidama-cube-sandbox (page/wasm) → butler → itch

Each step is one PR with its gate and a planted control red in the same run (Gall's law). No step starts before its
predecessor is live.

## Step 0 (prerequisite) — the oracle passes the universal gate

The gate (`lean/Cube/Bodies.lean`) is green for the rigid cube but **red for the skeleton chain and the cloth**:
a single weld to a fixed frame holds under gravity, but a chain of dynamic-parent welds and a sprung sheet do not
settle with a one-sided Gauss–Seidel weld. Do not touch the kernel until this is green.

- Port the fabric solver's **two-sided (momentum-conserving) body-on-body** constraint and the **triangle
  membrane + bending** constraints from `interactor-drape-guest` (`TriangleMembraneForce`, `TriangleBending`,
  their `…DualUpdate`) into `stepAll` as more universal rows (`Cube/Gate.lean`).
- Gate: `spike/avbd-bodies` all green (rigid, skeleton_chain, soft_cloth); the planted controls stay red.

## Step 1 — the constraints in the Slang kernel

`slang/AvbdSlang/Solve.lean` runs **contacts only** today (plus the driven-body hold, slot 31). Add the weld and
spring/membrane rows to the kernel's per-body gather and the dual, as new buffers (weld parent/offset/λ/k, spring
a/b/restLen/λ/k) alongside `body`/`contact`. Keep the fused dot products so it stays bit-exact.

- Gate: the Lean↔Slang differential (`flowrv_differential`) and the universal gate, both built into `cube.elf`.

## Step 2 — cut a reproducible guest release

`guest/build-scratch.sh` → `cube.elf` (reproducible: same sha256 twice), publish as the `avbd-guest-<sha>` release
asset (`.github/scripts/build-resident-guest.sh`), proven by `resident_proof` (all scenarios, including the hold
gates `holdsample`/`holdinsolver`).

## Step 3 — netphysd ops and state

`datasource-foundationdb`: wire ops to spawn a bone chain and a cloth, and `grab` = a weld to the hand; carry the
weld/spring state in the entity rows; pin the new guest sha and seed it (`fdbserver/netphys/tools/seed.cpp`).

- Gate: `resident_proof` + the netphys differentials; lands through the merge queue.

## Step 4 — deploy (OWNER-GATED, irreversible)

Off-live first in a quiet window: `hidama-fly-offlive-page/cube-sandbox-one-node/deploy.sh`, run the smoke. Then
live: `hidama-fly-one-node/cube-sandbox-one-node/deploy.sh` with the operator's approval in the GitHub environment.
An agent must not trigger the live deploy.

## Step 5 — the page, touch-interactable

`hidama-cube-sandbox`: spawn + grab ("touch") UI for the rigid / soft / skeleton props; render the new body kinds
from the feed; `?sim=wasm` runs the same guest in-browser. A `main` commit that passes CI auto-publishes to
`ifiregames/hidama`. "Touch" is the grab = the weld primitive; touching a bone or a cloth node welds it to the hand.

## Status

- Done: the three oracle spikes and the universal gate are on `main` (PRs #7, #8, #9).
- Next code: Step 0 (two-sided + membrane rows → gate green). Everything after waits on it.
- Blocked-for-agent: Step 4's live deploy (owner approval).

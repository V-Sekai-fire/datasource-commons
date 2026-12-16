# Evidence for measures

**Status:** Living · **Contributors:** K. S. Ernest (iFire) Lee; V-Sekai

Every measured claim in [../design/INVENTORY.md](../design/INVENTORY.md) cites a reproducible run with raw data, not an
assertion. A box in the inventory flips from `[ ]` to `[x]`, and a tag changes from `[design]` to `[measured]`,
only when an evidence record exists in this directory. A number without a record here is a guess.

## What a record contains

Each record is a dated file, `YYYYMMDD-<measure>.md`, with its raw data in a sibling file or `raw/` directory.
A record states:

- The inventory item it resolves.
- The exact command and cluster configuration, so the run reproduces.
- The raw data: the sample file alongside, or its path and a checksum.
- The computed result, with the statistic named (p50, p99, p99.9, max).
- Scope and caveats: what the number does and does not measure.
- The commit the binaries were built from, and the date of the run.

## Scope of the current instruments

- `web/run_fdb_gate.sh` measures whether Slice 1 runs end to end, the sustained TICK_END rate (the
  authoritative tick rate), and that the keyspace is populated and the tick row advances. These are direct.
- `web/measure_fdb.sh` samples FoundationDB's `status json` latency probe (commit, read, and read-version),
  the ratekeeper limit, and transaction rates over time. The latency probe is FoundationDB's own synthetic
  transaction, refreshed periodically, so it reflects cluster commit latency under the present load. It is
  **coarse** commit-latency evidence, and consecutive samples may repeat; it is not the tidepool per-tick
  commit latency.
- The rigorous per-tick commit latency distribution — the p99 and p99.9 against one tick that
  [../design/LOCKSTEP.md](../design/LOCKSTEP.md) names as the calibration criterion — requires server-side
  instrumentation. The tick commit already records timing in `fdb_layer` (`committed_at_ns` and its
  neighbors); emitting a per-tick histogram at the end of a run is the next instrument to build. Until it
  exists, commit-latency evidence is labeled coarse and the inventory box stays unchecked.

## Standing rule

Collect the evidence before changing the claim. If an instrument cannot yet measure a thing honestly, the
inventory says so and the box stays open. A passing gate is evidence the gate ran, not evidence of a
distribution; name the statistic the instrument actually produced.

# Slice 1 end to end on real FoundationDB

**Status:** Measured · **Date:** 2026-12-16 · **Contributors:** K. S. Ernest (iFire) Lee; V-Sekai

One gate run resolves three inventory measures: Slice 1 runs end to end, the tidepool layer runs on a
stock-API cluster, and the real-browser playthrough holds about 20 TICK_END per second. The run does not
resolve comingling or the commit-latency distribution.

## Inventory items resolved

- Slice 1 runs end to end against a real cluster, rather than only compiling.
- The custom tidepool layer runs correctly on a stock-API FoundationDB cluster with no fork features active.
- The real-browser playthrough passes against the FDB-backed server at about 20 TICK_END per second.

## Build

The gate rebuilds `tidepool_server` and `tidepool_bot` from commit `c813c88fb6` with the flake's gcc 16.
`fdbserver` and `fdbcli` come from the fork's single derivation (protocol B080, API 800).

## Cluster configuration

One `fdbserver` process runs the memory storage engine behind one coordinator, created with
`configure new single memory`. No FlowRV, hidama, or netphys role is engaged. The server reaches the cluster
through its own `g_network` and a cluster file.

## Commands

```bash
# Setup. Stand up and configure the cluster; fdbcli creates the database. Prints CLUSTER_FILE.
FDBSERVER=.../bin/fdbserver FDBCLI=.../bin/fdbcli FDB_PORT=4701 \
  layers/tidecaller/web/fdb_up.sh /tmp/tp-fresh

# Test. Rebuild, run the referee and real-browser gate against the cluster, read the keyspace back.
FDBCLI=.../bin/fdbcli GATE_CLUSTER_FILE=/tmp/tp-fresh/fdb.cluster \
  layers/tidecaller/web/run_fdb_gate.sh <tidecaller-build-dir>

# Teardown.
layers/tidecaller/web/fdb_down.sh /tmp/tp-fresh
```

## Raw data

`raw/20261216-slice1-gate.log` holds the full run: the rebuild, the referee, the browser leg, and the
readback. Its SHA-256 is `475cb73cb2074a77a59b3ffba66dbbfdc33db4c1506e482da5f64e139b989eac`.

## Result

The gate reports a pass on each leg.

- Referee. One hundred bots over twenty seconds exit 0 with no `SevError`. Every conformance check passes
  (`Welcomed`, `PositionsExact`, `MovesAcknowledged`, `Hotspot`, `VisibilityNear`, `VisibilityFar`,
  `UseOdds`, `FramesWellFormed`, and the rest), and the timing check records no missed tick.
- Browser. Headful Firefox joins through the ws-to-UDP bridge, receives a tick stream the gate measures at
  about 20 TICK_END per second, advances the avatar on `MOVE` with the move sequence acknowledged, and holds
  the connection.
- Readback. The `("tidepool", …)` subspace holds three keys: a `block` row, a player `name`, and the `tick`
  row. The planted control, a subspace the layer never writes, returns empty.

The combined verdict is `FDB_GATE_PASS`.

## Statistic

The gate produces a pass or fail and a mean TICK_END rate over the run. It does not produce a latency
percentile.

## Scope and caveats

- The cluster is a single-process memory engine, not a replicated topology. The pass confirms the layer needs
  nothing fork-specific from the server, which is a necessary condition for sharing a cluster with upstream
  8.0.1. It does not demonstrate comingling. Two agents sharing one keyspace remains an open measure.
- The readback confirms that the keyspace is populated and that the control is empty. It is not a per-tick
  advance check. The three keys reflect the browser leg, because process 0 resets the subspace at startup.
- The record claims no commit-latency percentile. The calibration criterion in
  [../design/LOCKSTEP.md](../design/LOCKSTEP.md) requires a server-side per-tick histogram, which does not
  yet exist.

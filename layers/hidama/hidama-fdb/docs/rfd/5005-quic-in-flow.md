# RFD66606-5005 — U4: QUIC / HTTP-3 in Flow, or external

Arc `1.3.6.1.4.1.66606.1.5`. Status: **decided — keep QUIC/HTTP-3 external to the simulation.**
A decision, not a runnable spike; the evidence is investigation, recorded here.

> **Superseded (2026-12-02).** This verdict — an external C gateway on `ngtcp2` + `nghttp3` — no longer holds: QUIC/HTTP-3 now terminates in-process inside `fdbserver` via the sans-io `fz_quic` core (vendored **picoquic** + **picotls**), so there is no external QUIC gateway. See [the edge-transport design](../design/edge-transport.md). The original decision is kept below as the record.

## Question

The external RPC is QUIC/HTTP-3. Should QUIC be added to Flow's transport so RPC runs *inside* the
FoundationDB simulation, or terminated outside it?

## Verdict — external

Terminate QUIC/HTTP-3 at a stateless gateway (C, `ngtcp2` + `nghttp3`). In-simulation RPC stays on
Flow's TCP `IConnection` request streams. The Rust `quinn`/`h3` prototype is dropped.

## Reasoning

- Flow's simulator has a deterministic *UDP* path but **no QUIC library**, and its in-sim TLS is
  punted/stubbed. Making QUIC deterministic under `fdbserver -r simulation` would mean bringing a
  QUIC stack and a real TLS handshake under Sim2's control — a large, low-value effort.
- What the simulation must determinize is hidama's **own** concurrency — many-writer commit, retry,
  failover, interleavings — and that is reachable through in-sim Flow request streams. The failover
  workload (see R2 / RFD66606-5008) is driven that way, so routing and failover stay inside the sim
  without QUIC in the loop.
- The external QUIC path is exercised separately by the hosted crash-fault deploy, where real
  network behaviour is the point.

See also RFD66606-5006 (transport-in-sim), which is the same boundary viewed from the test side.

## What would reopen this

A requirement that QUIC-level behaviour (0-RTT, connection migration, path MTU) participate in
seed-reproducible failover testing. Absent that, external is strictly simpler and loses no coverage
of hidama's own logic.

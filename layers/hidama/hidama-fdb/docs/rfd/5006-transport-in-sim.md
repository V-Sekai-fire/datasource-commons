# RFD66606-5006 — R3: transport in the simulation

Arc `1.3.6.1.4.1.66606.1.5`. Status: **decided — the failover loop is driven by in-sim Flow
request streams; the external transport is tested separately.** A decision, not a runnable spike.

## Question

If zone input arrives over an external (non-Flow) transport, routing and failover happen outside
the FoundationDB simulation — so are they covered by the seed-reproducible tests?

## Verdict

Yes, by construction: the failover workload (R2 / RFD66606-5008) injects requests through **in-sim
Flow request streams**, not the external transport. So lease hand-off, zombie-owner fencing, and
durable-event idempotency are all inside Sim2 and reproduce from a seed. The external QUIC/HTTP-3
path (RFD66606-5005) is exercised by the hosted crash-fault deploy, where real packet loss and
reordering are the point.

## Reasoning

- The property under test is hidama's **own** distributed behaviour — many-writer commit, lease
  mutual exclusion, exactly-once durable events under `commit_unknown_result`, transient loss
  bounded by save cadence. All of that is reachable from an in-sim request stream; the wire format
  that carried the request to the process boundary is irrelevant to it.
- Putting the external transport *inside* the sim would require QUIC + real TLS under Sim2
  (rejected in RFD66606-5005), for no additional coverage of these properties.
- The split is explicit: **in-sim** request streams for hidama-logic determinism;
  **out-of-sim** hosted deploy for transport/network-fault behaviour.

## What would reopen this

Evidence that a failure mode lives in the *interaction* between the external transport and
failover (e.g. a request retried over a migrated QUIC connection double-applying across a lease
hand-off). That would argue for modelling the transport's at-least-once semantics as an in-sim
request-stream adversary — still without bringing QUIC itself into Sim2.

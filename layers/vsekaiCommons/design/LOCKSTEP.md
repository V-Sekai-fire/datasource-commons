# The tick model: deterministic lockstep and t+1 (v1)

**Status:** Draft · **Contributors:** K. S. Ernest (iFire) Lee; V-Sekai

This note describes when the authority commits, and why a durable distributed store can carry a real-time
world without a commit landing inside a render frame. It accompanies the state contract in [CORE.md](CORE.md)
and the wire operations in [PROTOCOL.md](PROTOCOL.md).

## Commit latency

Most apparent limits in FoundationDB are either a tunable knob or a scaling axis. The transaction lifetime is a
knob, `MAX_READ_TRANSACTION_LIFE_VERSIONS`. Write throughput is a scaling axis: the cluster recruits more
commit proxies, GRV proxies, resolvers, transaction logs, and storage servers. An operator sets the role
counts for a given hardware profile, and ratekeeper and data distribution adjust to load at runtime.

One quantity is neither a knob nor a scaling axis. A durable commit travels from the GRV proxy to a commit
proxy, to the resolvers, to the transaction logs for an fsync, and back as an acknowledgment. That path is a
network round trip and a durable write, so no configuration reduces a single commit below a few milliseconds on
a replicated cluster. If the authority had to commit within the frame that produced an input, FoundationDB
could not serve the loop. The authority does not commit within that frame. The reason is deterministic
lockstep.

## Deterministic lockstep and t+1

In deterministic lockstep, peers exchange commands rather than state, and each command executes a fixed number
of turns after it is issued. That offset is the turn delay. Every peer holds all commands for a turn before the
turn runs, so latency is absorbed by the schedule rather than waited on. The model requires a deterministic
simulation: identical commands produce identical state on every peer. Age of Empires uses this model (Terrano
and Bettner, "1500 Archers on a 28.8: Network Programming in Age of Empires and Beyond," GDC 2001).

The authority applies a turn delay of one tick, written t+1: inputs committed during tick *t* take effect at
tick *t+1*.

- A commit has one tick to complete, not one frame. The commit for tick *t* has until tick *t+1* to land, which
  is one tick period. At the running reference rate of 20 ticks per second (the server's
  `data/core.json`, `tick_hz`; the design target in `design/core.json` is 64) that period is 50 ms, rather
  than the 16 ms of a 60 Hz frame. A commit of about 13 ms completes well within that budget.
- No commit blocks its own tick. Tick *t+1* steps while tick *t*'s commit completes. The netphysd authority is
  built for this overlap: each island ticks in turn and waits on its commit (see [PROTOCOL.md](PROTOCOL.md)),
  and the gain comes from overlapping the commit of tick *N* with the step of tick *N+1* rather than from
  additional CPU. The t+1 delay makes that overlap part of the contract.
- Commit latency leaves the critical path. The requirement becomes commit latency less than one tick period,
  with one tick of slack under the overlap. A 13 ms commit satisfies a 50 ms budget, and a 30 ms commit
  satisfies a world running at 30 ticks per second.

## FoundationDB as the turn log

Lockstep diverges as soon as two peers disagree, so it requires bit-identical simulation. This fork already
enforces that property as deterministic re-step, verified by bit-identical replay (see [CORE.md](CORE.md)).
Reads are key-ordered and every iterated container is a `std::vector`, so a range query returns the same bytes
in the same order on every node (see [PROTOCOL.md](PROTOCOL.md)). Key-ordered reads are the read side of
determinism, and the committed action is the write side.

FoundationDB therefore serves as the shared, durable, consistent turn log that the deterministic simulation
reads its scheduled commands from. The authority is a lockstep peer implemented on a distributed database, and
FoundationDB provides that turn log with durability, consistency, and crash recovery.

## Calibration criterion

Because a commit must complete before its tick is consumed, the measure of a scaling sweep is commit latency
against the tick budget rather than raw throughput:

> The 99th-percentile commit latency remains below one tick period as islands and FoundationDB roles are added.

The knee of the system is the load at which the 99th-percentile commit latency reaches one tick period. Beyond
that point, a tick's effect misses its t+1 slot and the authority falls behind, and a late tick is not made up.
This defines a calibrate-and-lock procedure: size the structural roles (commit proxies, resolvers, and
transaction logs) so that the 99th-percentile commit latency stays below one tick for the planned island count
on the current hardware, lock that configuration, and recalibrate when the machine or hardware profile changes.
Ratekeeper and data distribution handle load variation beneath the locked role counts.

## Consequences

- The per-client real-time loop (rendering, physics integration, and input-to-feedback at 60 to 144 Hz) runs
  in the in-memory GuestRV guest, with client-side prediction and interpolation over the authoritative tick.
  FoundationDB carries the authoritative, durable, consistent world, and the guest carries the frame.
- World size scales by adding systems: more islands, each a deterministic turn log and colour-partitioned so
  that resolvers stay independent, over more FoundationDB roles. The per-tick latency stays hidden by t+1.
- The authoritative tick rate (20 ticks per second as the reference, and 30 to 40 measured for a physics
  island) is chosen so that one tick period exceeds the 99th-percentile commit latency, which keeps the t+1
  budget satisfied.

## Risks and open questions

The model above is a design, not a measured result. Four conditions can break it, and each is a thing to
measure rather than assume.

- Recovery pauses. When the transaction system recovers, after a process failure, a leader change, or a
  configuration change, commits stall for the duration of recovery, which can be seconds. Every island stalls
  together, so a recovery is a world-wide hitch rather than a local one. The deployment must either tolerate
  that hitch or bound recovery time below the tolerance.
- Commit tail latency. The t+1 budget holds only while commit latency stays below one tick at the tail, not
  only at the median. Contention on shared keys, data-distribution movement, storage-server work, and
  ratekeeper throttling all lengthen the tail, and a tick whose commit exceeds its budget is late. The
  calibration criterion therefore has to bound a high percentile with margin, not the average.
- Per-tick mutation volume. Each tick commits its changed state, so a dense island raises commit size and time
  toward the transaction limits (about 10 MB per transaction, with a 100 KB value cap). Island size is bounded,
  not only island count; a region that changes too much per tick must be partitioned.
- Scale is unproven here. The measured evidence to date is one lightly loaded island. The horizontal-scaling
  claim rests on FoundationDB's general behavior and the deterministic-lockstep model, not on a measured curve
  from this system. The scaling sweep, which varies role counts and island counts and reads `status json`,
  is what turns the claim into evidence, and it must include behavior across a recovery event.

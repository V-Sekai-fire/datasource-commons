# How many players fit on the current game server — first measurement

**Short answer: not even one at the target rate, and more hardware won't change that.**

The game runs physics 64 times a second. On the server we have today, a single *zone* — one patch
of the world, here 16 objects — ticks at 61 Hz while empty, but:

- one grabbed object drops it to 46 Hz,
- one player (holding 20 objects) drops it to 11 Hz,
- at the 64 Hz the game targets, a zone holds **zero** players.

## The one thing this spike found

**The server is waiting on the database, not computing physics.**

It runs each zone in a single loop. Every tick, that loop makes a separate FoundationDB round-trip
for each awake object (to read it back), another for each player update, and one more to commit the
tick — and it waits for each round-trip before doing the next. Those waits are **90–97% of every
tick.** The physics itself (MuJoCo, run on the FlowRV interpreter) is 3–10%.

That ratio is the whole result. It is an instance of Amdahl's law: if 95% of the tick is spent waiting
on the database, then making everything *else* faster — faster physics, a faster CPU, a second core —
can shorten the tick by at most about 10%. We checked this directly: a controlled one-core-vs-two-core
run showed no difference, because the loop is a single thread blocked on the database. So the fix is
not more cores and not more machines. **The fix is to stop waiting on the database in the middle of the
tick.**

## What it means for scale

At the design target of about 157,000 players in one space, the current server would need roughly
**313,000 machines** and would ask FoundationDB for about **47 million committing transactions per
second** — on the order of 8,000× what the lab's 3-node cluster sustains. That is not a tuning gap; the
shape of the tick is wrong.

Take the database off the tick's critical path and the *same* physics measurement implies about
**49,000 machines**. Still large, but a real target to aim at and re-measure.

## The fix is already in progress

Three changes merged this week remove most of the per-tick database work; the fourth is the larger
port that Amdahl says actually moves the number.

- Build each broadcast from the tick's own memory instead of re-reading every object from the database
  ([fork #73](https://github.com/V-Sekai-fire/datasource-foundationdb/pull/73), merged).
- Collapse a player's many position updates to the newest one per object per tick
  ([fork #70](https://github.com/V-Sekai-fire/datasource-foundationdb/pull/70), merged).
- Send an object's position only when it diverges from what both sides already predict
  ([#163](https://github.com/V-Sekai-fire/hidama-fdb/pull/163), in review).
- Port the loop onto FoundationDB's own async runtime so commits pipeline instead of blocking the tick
  (the main remaining work). This is the one Amdahl points at.

Step 10 of [`one-engine.md`](../../docs/design/one-engine.md) re-measures after that port. Everything
below is the evidence for the summary above.

---

## The measurements

All numbers are **FlowRV, one desk core (AMD Ryzen 7 3800X, WSL2), the current engine**: `netphysd`
from `V-Sekai-fire/datasource-foundationdb` at `9bae96a` (the lab's pinned build), stepping the MuJoCo
guest on FlowRV, against the lab's 3-node FoundationDB 8.0 cluster. `analyze.py` prints every table from
`data/`; `data/summary.json` holds every derived number, including the two-core, interleaved and
per-tick serial-fraction tables not reproduced here.

### Players: one zone on the lab database

`netphys_loadclient` bots open N sessions, grab 20 objects each, and stream position updates at 15 Hz;
the tick rate is read from netphysd's own log. One desk core:

| sessions | objects held | tick Hz | database commits per tick |
|---:|---:|---:|---:|
| 0 (idle) | 0 | 61.3 | 1.0 |
| 1 | 20 | 10.8 | 2.0 |
| 2 | 40 | 5.2 | 3.1 |
| 3 | 60 | 3.5 | 4.0 |

Smaller holds, to show the drop from the first object: 1 object → 45.5 Hz, 2 → 36.6, 5 → 26.1,
10 → 17.3. A second core changes none of this (10 objects: 17.4–18.1 Hz on one core, 18.1–18.7 on two,
measured in turn under one desk-lock hold).

Fit, where the feed keeps up with the tick: loop time per tick = 19.5 ms + **3.69 ms per held object**.
Of that 3.69 ms, **3.52 ms is the database** (a read version plus three reads, in series) and only
0.175 ms is FlowRV.

### Physics alone, no database

With the database taken out — netphysd's physics step called directly — one core holds far more:

- **0.175 ms per held object** per tick, **0.121 ms per resting object**.
- 64 held objects fit inside the 15.6 ms budget at p95 (the median fit is 90).
- Under the Fly shared-CPU quota, 4 held objects fit.

This is the regime the Flow port aims for, and the basis of the ~49,000-machine figure above.

### The database's own ceiling

The lab cluster (3 `fdbserver` processes, double redundancy, SSD) saturates at about **5,900** of the
read-plus-commit transactions netphysd uses per push, and about 16,200 blind commits/s. Past that, more
clients only add latency. The target space would need ~47M of those per second — the 8,000× gap.

### Node counts for 157,000 players (3,134,320 held objects)

One zone per machine. "At 64 Hz" means the zone keeps at least 97% of its idle rate (netphysd does not
catch up a late tick, so an idle zone runs at 61 Hz, not 64).

| engine | objects per zone | machines |
|---|---:|---:|
| current (database-bound), 64 Hz | 0 | a zone overruns with one object |
| current, relaxed to a 15 Hz tick | 10 | 313,432 |
| database off the tick (physics alone), 64 Hz | 64 | 48,974 |

## Where the tick goes (the detail behind "90–97% database")

Code at `9bae96a`, `fdbserver/netphys/netphysd_main.cpp`:

1. **One database read per awake object per tick** (`snapshotCube`, lines 2112–2123): ~3 ms each on
   the lab, so 20 held objects cost ~60 ms of a 93 ms tick. ([fork #73](https://github.com/V-Sekai-fire/datasource-foundationdb/pull/73) removes this.)
2. **One database transaction per accepted position update** (`rebacApply`, line 1929): ~7 ms each.
   ([fork #70](https://github.com/V-Sekai-fire/datasource-foundationdb/pull/70) and [#163](https://github.com/V-Sekai-fire/hidama-fdb/pull/163) cut how many run.)
3. **One committed tick per tick** (`leaseCommitTick`, line 2065): read-plus-commit shaped.
4. **The wait burns a whole core.** The loop's socket is level-triggered, so while a packet is pending
   `epoll_wait` returns at once and the loop spins — netphysd uses ~1.0 core even though it is mostly
   waiting, and under the Fly quota the spin eats the budget, dropping a one-session zone to 0.4 Hz.
5. **One datagram slot each way in the transport**, so from four players up the server also drops
   position updates before it even processes them.

## Gaps (what this spike does *not* cover)

- No avatar pose relay and no interest management yet: today every awake object goes to every player
  every tick, each as its own database transaction. The design relays poses at 30 Hz, bounded by
  distance ([`one-engine.md`](../../docs/design/one-engine.md), step 10).
- A zone is capped at 256 objects in the guest.
- Resting objects are not free (0.121 ms each), and the first settling tick after a reset is costly.

## Method

- **Physics alone** (`run_bodies.sh`, `tick_cost`): loads the guest into FlowRV and calls netphysd's
  own `stepWorldTick` once per tick, no database, no network, core 7 with the lab's `fdbserver`s moved
  off it.
- **Players** (`run_players.sh`): a fresh zone and netphysd per run with the lab's settings; bots open
  sessions, grab objects and stream at 15 Hz; netphysd under `taskset` with the client on cores 4–5 and
  the lab's `fdbserver`s on cores 0–3.
- **Database ceiling** (`run_commit_ceiling.sh`): the three transaction shapes netphysd uses, from 1 to
  8 client processes, until the rate stops rising.
- The lab ran other work during these runs (load average 4–8); the run-in-turn one-vs-two-core test
  held the desk lock to compare the two sizes on an equal desk.

## Re-run

Scripts expect the lab (`~/.local/state/hidama-lab`) and keep their own state in
`~/.local/state/t5-sizing`; `T5_*` variables override the paths.

```sh
FORK=<datasource-foundationdb at 9bae96a> ./build.sh bin
SEED_ZONES=$(seq -s, 9001 9060) <fork .#seed>/bin/seed <cluster-file> <mjc_world_guest.elf>
for zone in $(seq 9001 9060); do bin/seed_players <cluster-file> "$zone" 1000 12; done
./run_bodies.sh bin/tick_cost <mjc_world_guest.elf>
./run_all_players.sh <fork .#netphys-loadclient>/bin/netphys_loadclient
./run_commit_ceiling.sh bin/commit_ceiling
python3 analyze.py
```

## Provenance

- netphysd: fork `9bae96a` (the lab's build), libfdb_c 8.0 (API 800).
- Load client: `netphys_loadclient` from fork [#63](https://github.com/V-Sekai-fire/datasource-foundationdb/pull/63) at `a8e5e24f27`, built with system g++ 13.
- `tick_cost`, `commit_ceiling`, `seed_players`: `build.sh` (GCC 16.2.0, glibc 2.44).
- Desk: AMD Ryzen 7 3800X, WSL2, 8 vCPUs (`data/bodies-env.txt`).
- Full tables (two-core, interleaved, per-tick serial fraction, the 24-row body sweep, the full
  ceiling sweep) are printed by `analyze.py` from `data/` and stored in `data/summary.json`.

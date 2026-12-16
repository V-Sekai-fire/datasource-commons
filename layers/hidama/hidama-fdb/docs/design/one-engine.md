<!--
SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>
SPDX-License-Identifier: MIT
-->

# Plan: the live page plays distributed islands with failover, on one engine

## Context
The live page is `https://v-sekai-fire.github.io/hidama-fdb/`. Two browsers play one MuJoCo world. The world is split into contact islands across a small hosted cluster that tolerates crashes. A node dies and play does not stop.

Every step serves that page inside a small budget. Upgrading a formed cluster is painful. So the lifetime feature set of the game server is decided here, by upgrade cost, and only the page's share of it is built.

There is one engine: the evaluator of the logic language. It runs every program as rules converted ahead of time. That covers rule sets, and guests (MuJoCo included) that are compiled for RV64 and converted into rules by the seed tool.

There is one store: the engine's relational store, in FDB's standard tuple format. All state is facts of relations. The physical layout of each relation is itself data. Nothing writes raw key tuples.

A change to physics, the island layer, a game or a relation is a data commit. It is never a cluster upgrade.

## State on 2026-12-04
- Fork `V-Sekai-fire/datasource-foundationdb` `main` carries the island layer as host C++ in netphysd (#48 to #53). The MuJoCo world runs as an RV64 guest on the FlowRV interpreter. netphysd is its own executable (libnetphys and `libfdb_c` only). It runs beside fdbserver in one container image.
- netphysd writes its state as raw tuples. These are hand-coded tag-byte subspaces (`NetphysKeys.h`): a 9-byte `authKey` (tag, zone, gid) for tags 2 to 17, and 13-byte Morton-ordered transform keys. Values use hand-written codecs.
- The evaluator has its own hardcoded keyspaces (`RelEngine.h`): binary facts ("edb", relation, a0, a1) with a reverse index, rules, and chunked assets.
- So the evaluator cannot query netphysd's state. No key carries a space. The wire format (`NetphysWire.h`) carries no version.
- `V-Sekai-fire/hidama-fdb` `main` carries the client with owner routing (#76), the Lean spec tree, the witness executables as required checks (#77), and the earlier design doc (#78), which this file replaces.
- The hidama design specifies the store that all state belongs in (`docs/hidama-design.md`, `docs/design/the-design.md`). It has ETNF relations under their keys, satellite relations instead of nulls, keys in the order-preserving tuple layer, and values that are positional and bit-minimal under a catalog version (`Hidama/Key.lean`, `Hidama/Value.lean`, over the `Hidama/Storage.lean` port). The lease is an ordinary relation. `Hidama/EntityEtnf.lean` projects the entity packet onto seven relations.
- Spike 5019 proved that a relation's whole physical layout (key columns, value columns, encoding) can be a row of a `schema` relation. One generic codec over FDB's byte key-value API serves it. One bootstrap stays hardcoded: the meta-schema, which is the catalog root. No production code does this yet.
- None of the three tuple codecs in use is FDB's standard tuple layer. `Hidama/Tuple.lean` has no type codes and ends each element with 0x00 0x01. The evaluator types every element 0x02 (Unicode string), even for raw bytes. netphysd uses bare tag bytes. Values are fixed-width little-endian packet fields (`EntityEtnf.lean`) or bit-minimal (`Hidama/Value.lean`).
- FlowRV's guest store calls 20 to 22 and 30 to 31 address keys by index, not by fact.
- The evaluator of netphysd (`RelEngine.h`, specified by `Hidama/RelEngine.lean`) resolves goals top-down over binary byte-string relations. Fuel (default 10,000 steps per query) and depth bound it. Its only builtins are `ext_of` and a count fold. It has no arithmetic.
- FlowRV (`FlowRV.h`, 1,320 lines) implements RV64GC with RISC-V-exact floating point, a Linux-syscall bridge, the tick hypercall and a per-slice instruction budget. `Hidama/FlowRV.lean` specifies its RV64IM integer core and the ECALL ABI. It does not specify F, D, A or C.
- The MuJoCo world guest has 2.7 MB of RV64 code. It runs 0.87M to 10.83M instructions per tick (`resident_proof`, 150-cube scene). Each node's guest holds the whole world. Failover adopts a ghost's shadow checkpoint.
- The query guests and the grab-scenario guest only call the store through ECALLs and check the answers.
- Outside hidama, `usd.elf` is the largest asset guest. It runs on godot-sandbox, with 12.0 MB of RV64 code, 69 MB of zeroed data and oneTBB linked in.
- The hosted app `cube-sandbox` has no machines, volumes or IPs. The page has no backend.
- Hosting metrics for the clusters of 2026-12-02 and 12-03 show the one busy node (the netphysd leader) CPU-bound and throttled 35% to 91% of the time. FDB-only nodes peak at 2% to 8% of a vCPU.
- A shared vCPU gets 5 ms per 80 ms (6.25%), with a 5 s initial and 500 s maximum burst balance. FlowRV steps the world in about 5 ms on a desk machine. That is about five times the baseline at 64 Hz.
- Fork CI builds no netphys code. No cachix cache exists. No ruleset enforces checks on fork `main` (ruleset 24309238 is disabled).
- The model slice (#80) and fork CI (#112) are designed and ready. The slice design finds two problems. Fork `leaseRelease` restarts the epoch at 1, so after a release two different owners commit under the same epoch, and the epoch no longer fences the old owner's writes. The model's shrunk 14-step counterexample is in #123. And the claim in `IslandLease` is unconditional, while the fork blocks a claim during another owner's live lease.
- Island source: the production source of islands is the MuJoCo guest's own deterministic union-find over AABB overlap (`sleepIslandPass` in `fdbserver/workloads/guests/mjc_world_guest.c` of the fork). It is not MuJoCo's native constraint islands. The union runs over ascending body index, the representative is the minimum body index, and it is published in `CubePose.flags >> 8`.

## Feature set (lifetime, by upgrade cost)
Basis (speculation): creators act as dungeon masters. They make any game with language models and earn monthly subscriptions from their audiences. Code is cheap, so a game is data: rules, guests, facts and assets. The server gives general primitives and a meter, and leaves the rest to the creator. Every feature sits in the cheapest tier that holds it. Only what never changes is native.

- **Tier 0: fixed for the cluster's life.** A change re-forms FDB or migrates data. Every format carries a version.
  - FDB fork 8.0, `double`, 3 nodes. FDB's serializable commit is the only consensus.
  - The relational store v1. Every piece of state is a fact of a relation in the engine's store: poses, holds, leases, ghost logs, the node directory, accounts, rules, programs and blobs. Every relation's physical layout is a row of the `schema` relation.
  - Keys and values are FDB standard tuple-layer tuples, the encoding that `design/tuple.md` defines and that the Java, Go and Ruby bindings and fdbclient's C++ `Tuple` share. A key is (space, relation, key columns...). A value is (catalog version, value columns...).
  - A space is one hosted place that runs one creator's game. Its zones are its islands. A space is one key range. Space 0 holds the platform's own relations (accounts, listings, the shared guests).
  - Any FDB client in any language reads and writes the store with its own tuple layer and the catalog. An absent attribute is a missing satellite fact, never a null.
  - The only fixed storage format is this layout and the meta-schema bootstrap (the catalog root). Ids are wide enough that no relation caps players, objects or islands.
  - The session handshake carries the core version. Wire message kinds are additive.
  - Programs are facts. A `program` row gives each program's kind, version and the SHA-512/256 address of its content. The program itself is a content-addressed casync blob, chunked and indexed as desync does it. Kind 1 is the resolved program: portable data, canonical, for rule sets and converted guests alike. Other kinds are reserved.
  - Meter units: fuel in evaluator steps, bandwidth and storage in bytes. All are deterministic.
- **Tier 1: netphysd.** A change is an all-nodes restart, never an FDB re-form. Additions take new stable ids, so old artifacts replay identically. It holds only what never changes.
  - The store: FDB's byte key-value API under the tuple layer, the meta-schema bootstrap and the catalog. The catalog loads like a program (decoded off-thread, swapped between ticks), so the tick thread never reads schema from FDB. Nothing else writes keys.
  - The evaluator over every relation the catalog describes, whatever its arity and layout. It has stratified negation, aggregates, fuel and depth bounds, and program swap between ticks. The RV64GC operations are builtin relations: integer, RISC-V-exact floating point, memory and control transfer, over a bounded linear memory per guest instance. RV64GC is ratified and frozen, so this set is completed once.
  - The guest C ABI v1. It is FlowRV's Linux-syscall subset (memory, stdout, exit; clock and entropy through the deterministic io seam), the tick yield, the relational calls over facts (query, next, guarded commit), and each exported guest function callable from rules as a relation. It is additive by stable id. FlowRV's key-level store calls (ops 20 to 22, 30 to 31) do not carry over.
  - Primitives that standards freeze: SHA-512/256 for content addresses (casync and desync), Ed25519 verification for session identity.
  - Sessions and relay: WebTransport. Identity is bound to the session by an Ed25519 token. Per-session limits. Forwarding sets for pose, voice and chat, with a rate per recipient, computed by rules each tick. Node-to-node fan-out for large audiences.
  - Blobs by SHA-512/256, as `chunk` and `chunk_index` rows in desync's format. One query, subscribe and commit API for players, dungeon-master tools and bridges. Meters per session, space and creator, exposed as facts.
- **Tier 2: seed data.** A change can land at any time, per space.
  - The catalog: each relation's `schema` row. A new or changed relation is a data commit. Readers keep every catalog version, and rows re-encode on their next write. The relations that netphysd's native code reads (lease, transforms, holds, the node directory) are pinned by stable id and heading until step 9 moves their logic into rules.
  - Each game's rules, guests and assets.
  - The shared guests: MuJoCo physics with ray, overlap and contact queries as relations, Morton codes, swept-AABB prediction, counter-based RNG, and later navmesh paths, character move-and-slide and noise.
  - The island layer: lease, merge and split, ghost, routing, interest cells.
  - Accounts, profiles, friends, blocks, groups, presence, invites, space listings, REBAC and trust levels.
  - Subscription tiers, entitlements and gated spaces, sessions and perks, with revenue counts.
  - Moderation (bans, reports, ratings, age gates). Discovery, notifications, events, chat and direct messages. Tunables.
- **Clients and bridges.** These are replaceable and sit outside the cluster.
  - The seed tool converts guest ELFs into kind-1 programs. The evaluator compiles rule sets from their rows at commit.
  - The auth bridge turns OIDC and passkeys into session tokens.
  - The payment bridge turns a merchant of record's webhooks into entitlement facts.
  - The asset bridge arrives with the converted asset guests (`usd.elf`, and later Basis Universal, Apache-2.0). It runs them on a creator's uploads and stores their outputs as blobs, such as Basis Universal textures that each client transcodes for its GPU. It commits what the server needs, such as collider shapes and bounds, as validated facts.
  - Dungeon-master tools, moderation and creator dashboards, the website, and Godot clients (rendering, avatars and IK, voice capture and spatial mixing, and prediction on the same evaluator with the same converted physics).
- **Never in the game server:** card data, email or SMS, a second execution engine, raw key tuples outside the store, code generated at runtime, media transcoding or mixing, ML models, full-text search, federation.
- **Sizing.** No format caps players or spectators. The design target is Cosmic Princess Kaguya scale in one space: 156,716 concurrent players with 20 entities each at 15 Hz, about 47M entity updates per second. A zone holds what the zone-capacity spike measures as its maximum (step 10). A space reaches the target by spreading its zones across nodes. Interest bounds each player's downstream: the nearest players at full pose rate, farther ones at rates that fall with distance. So a node's load tracks its own sessions. Physics at 64 Hz, pose at 30 Hz, voice in 50 Hz frames and fuel per island per tick are tunables.

## Decisions
- **One engine.** The evaluator of the logic language is the only execution engine in the game server and in hidama's clients. No RISC-V or script interpreter runs beside it. Rule sets and guests both run on it as rules converted ahead of time. So physics, the island layer and every game change by a data commit, never by a cluster upgrade. FlowRV leaves once converted guests match it bit for bit. RV64 stays as the guests' compile target (any language clang targets). `Hidama/FlowRV.lean` stays as the converter's specification. godot-sandbox keeps running the asset guests outside hidama until they convert (Parked). The asset bridge arrives with them.
- **One store, standard tuples.** The engine's relational store is the only storage format. Rules, converted guests (through the guest C ABI's relational calls) and netphysd's native code all read and write facts of catalogued relations. Each relation's layout is a `schema` row (spike 5019). Keys and values use FDB's tuple layer, so FDB's language bindings read the store without hidama code. Subspaces are tuple prefixes (space, relation). The directory layer is not used, since it adds a prefix allocator. `Hidama/Tuple.lean` moves to the standard encoding and keeps its API and theorems, so the specs built on it follow. The flow-free C++ codec is differential-tested against it and against FDB's own `Tuple`. This replaces the bit-minimal values of the design doc (`Hidama/Value.lean`). By that doc's own measure, round trips dominate cost and bytes come a distant second. The terms of the evaluator are packed tuple elements, so equality and order stay byte comparisons and key order stays deterministic.
- **Guests become rules ahead of time.** The seed tool decodes the RV64GC code of an ELF and turns each straight-line block into a rule. Registers become the rule's variables. Each instruction becomes a body literal over an RV64 operation relation. Guest memory is the instance's linear-memory relation. An ECALL is a literal over the guest C ABI. The successor block is the last goal. An indirect jump finds its block through a relation from every instruction start in `.text`. The rule set then resolves like any other into a kind-1 program.
  - Guest memory is a value threaded through each block's rule. A store literal yields the next memory value, which later literals read. The converter uses each memory value once, so the evaluator updates it in place.
  - Every RV64 operation relation is functional, so a converted block has exactly one solution.
  - A last-goal call runs as a jump. So a guest loop spends fuel, one unit per instruction as the budget of FlowRV counts today, and never grows the depth bound.
  - FlowRV is split, not rewritten. Its decode moves into the seed tool. Its execute semantics, including the floating-point code (rounding modes, canonical NaN, flags), become the RV64 operations of the evaluator.
  - An instruction the decoder does not know becomes a trap. The converter refuses writable code.
  - Converted code runs at interpreter speed. Node sizes follow from the CPU budget. That is the accepted price of one engine.
- **AOT, no JIT, no native code at runtime.** A rule set's source is its rows in the `rule` relation, one row per clause ([`ecto-wire-v1.md`](ecto-wire-v1.md), "Rules"). When a commit changes a space's rule rows, the evaluator compiles the rule set into a resolved program as part of that commit, and caches it under the SHA-512/256 hash of the rows, so an unchanged or restored rule set reuses its program (owner decision, 2026-12-06). When a guest ELF commits, the seed tool (a `libfdb_c` client outside Flow) converts it into a resolved program. Rules are decoded once, constants are interned to integer ids, variables are numbered into slots, predicates are resolved to indices, and goal order and index choice are fixed. Either way the program is committed beside its source as a kind-1 artifact, and nodes run it through the evaluator; queries never run the rows directly. Nothing converts at query time and no executable memory is mapped. So one artifact runs on servers and on every client platform, including those that forbid loading native code. Spikes 5023 and 5024 locate the rule-side win in removing per-query rule scans and decoding (2.4x, clang-LTO) and in integer values (3.96x, asmjit). A native server artifact is a reserved kind. The seed tool builds it only if steps 9 and 10 measure the evaluator as too slow.
- **Low-latency load.** A background thread watches the active program keys. It reads an artifact, checks its SHA-512/256 addresses and decodes it into memory. The tick thread swaps one pointer between ticks and never waits on I/O. A rule set converts and loads in microseconds, so an edit by a dungeon master takes effect at the next tick. A guest converts once per ELF, at commit.
- **Bit-identical everywhere.** Each guest is one RV64 build that runs everywhere under RISC-V semantics. So physics agrees bit for bit across x86-64, arm64, clients, and a ghost that replays its owner. The evaluator implements RISC-V floating point exactly in a pinned host environment (never x87, FTZ/DAZ off, `-ffp-contract=off`, no `long double`). It is checked against Berkeley SoftFloat (BSD-3-Clause) on edge cases.
- **Two architectures.** The core gates (rule outcomes, converted-guest digests, the evaluator differentials) run in CI on x86-64 and arm64 (GitHub-hosted runners). The hosted cluster runs x86-64.
- **Cluster.** 3 nodes, `double`, ssd, stoppable, at the smallest size the CPU budget allows. FDB is pinned to the 8.0 line of the fork. The cluster forms once, on the relational store v1. A netphysd update restarts machines one at a time and never re-forms FDB.
- **CPU budget.** Each node's sustained CPU stays under the baseline of its size. The host's CPU-throttle metric reads zero on every node through each page run. A role that throttles goes to a larger size. Physics runs interpreted, first on FlowRV and then on the evaluator. The FlowRV leader throttled on shared-cpu-1x, so the nodes of the page take the size that the step 5 run picks. One tick is one thread with 15.6 ms at 64 Hz, and no size shortens it. Step 8 measures the converted tick before it builds. A miss brings the native artifact kind into step 8.
- **Fault model.** A crash-fault cluster (the coordinator count is a parameter) with gray failure and detected corruption. Byzantine clients are met by the input validation of the relay.
- **Sandbox boundary.** Every program is untrusted. Rule sets and converted guests are bounded by fuel, depth and a memory limit per guest instance. They hold values and their own linear memory, never host memory. A bad address, a jump into no instruction, an unknown call or spent fuel ends a guest in a deterministic trap. The trap halts only its island, the same way on every replica. Native code is only the evaluator, the frozen primitives and the I/O plumbing. Creator assets reach the cluster only as blobs and validated facts that the asset guests produce outside it.
- **Method.** Model first. TDD on GitHub: the first commit of each PR is its failing gate, red in CI, then green. CI is the only evidence. Work flows from issue to PR to merge within `V-Sekai-fire`. The only stop is the approval of the owner on an irreversible destroy. New dependencies carry permissive licenses (Apache-2.0, MIT, BSD-2/3, Zlib).

## Steps
Each step is an issue in the "Live page on one engine" milestone. Each PR goes red first in CI.

0. **Backlog and doc** (#113). The milestone holds only the issues of this plan.
   - Issues the one engine does not need close as not planned: the RVA23 platform, vectors, devices and OS oracles of the RISC-V machine, rules compiled to RV64, and transport and the evaluator as guests.
   - Issues inside a step fold into it: hard float, the guest runtime and the bare-metal tick into step 8, and freezing the host into step 11.
   - The HTTP/3 to REBAC issue, machine translation at load and guest adopt-bodies go to a *Parked* milestone.
   - This doc records the architecture, the feature set and the steps. The READMEs and sims of spikes 5025 and 5027 name the union-find of the guest over AABB overlap (`flags >> 8`) as the island source. The `IslandLease` header gets the same fix in step 2.
1. **CI baselines** (#112). `hidama-fdb` runs the witness executables as required checks (done). The `netphys.yml` workflow of the fork builds `.#netphysd` through the GitHub Actions cache (magic-nix-cache), fixes the `netphysdDrv` RPATH in `installPhase`, and runs the netphys differential tools and the determinism proof on every PR. A fork PR merges only after its green run.
2. **Model slice** (#80). The lease as rules over the FDB placeholder (`Hidama.Storage`) with a guarded commit. Crash, partition, drop and `commitUnknown` faults. Plausible decides through a Hidama-side driver with a fixed seed and shrinking. `at_most_one_writer` with a failing planted control. The `Record`/`Op` fold of `IslandLease` is the gold oracle. The claim of the model follows the policy of the fork, and `IslandLease` reconciles to it. Release joins the model as a transfer to nobody: the owner empties and the epoch bumps. So the epoch of the island stays monotonic across it.
3. **Relational store v1.** Two issues, both before the cluster forms.
   - **3a. Store and catalog** (#114). The first PR is one Lean spec that fixes the format: FDB's tuple layer for keys and values (the type codes hidama uses), the key layout (space, relation, key columns), the value layout (catalog version, value columns), the meta-schema and the `schema` rows. It supersedes the bytes of `Hidama/Tuple.lean`, `Key.lean`, `Value.lean`, the one-byte tags of `EntityEtnf.lean`, and the untyped schema of spike 5019. Then a flow-free C++ tuple codec in libnetphys. The hardcoded keyspaces of the evaluator (facts, reverse index, rules, assets) become `schema` rows. Its terms become packed tuple elements, and it reads and writes relations of any arity. The catalog loads like a program. Programs become `program` rows. Gates, each red first:
     - the Lean and C++ differential on generated tuples (round trip, order preservation);
     - the C++ codec matching the `Tuple` of FDB (fdbclient) byte for byte;
     - a planted non-standard element (bytes typed 0x02) is caught;
     - a relation added by a `schema` row alone, with no rebuild;
     - old rows still decode after a catalog change (#83 folds in here).
   - **3b. State of netphysd into relations** (#115). The first PR inventories every key writer (tags 2 to 17, the world snapshot, the positional keys). The state then moves into relations: the seven of `Hidama/EntityEtnf.lean` (`Entity`, `Transform`, `Motion`, `Owner`, `Clock`, and the satellites `SubIndex` and `Payload`), the lease and its committed tick, the Morton index, the ghost op log, the node directory and the centroids. It keeps what the raw layout bought. A zone's transforms stay Morton-ordered for area reads. Each authority decision stays one key, so two writers still conflict (the zero-forks invariant of spike 5014). `NetphysKeys.h` leaves. The session handshake (`NetphysWire.h`) carries the core version, with the Lean spec as the wire contract of record. Gates: only the codec of the store writes keys, with a planted raw write as the failing control; the netphys differential tools and determinism proof of the fork are green over the relational layout. The page and the tools run on it.
4. **Authority hardening** (#116). `leaseRelease` becomes a transfer to nobody: the owner empties and the epoch bumps, so the next claim bumps again. The stale-write counterexample of the model is the regression gate. The `lease_differential` of the fork follows the reconciled claim policy.
   - Client hazards in `spike/5020-cube-sandbox`: `CubeTrack.ingest` lets a stale datagram overwrite newer state. Replies carry no request id, so a late DENIED reverts a newer grab. RELEASE has no ack, so a lost RELEASE leaves `holds` set. `sampleMs` keyed by gid collides across islands. `net/loopback.mjs` uses the pre-#76 signatures.
   - The relay binds the player id to the session, drops non-finite, out-of-range and teleporting poses, and rate-limits each session. Malformed inputs replay against netphysd in fork CI.
   - Each fix lands with its counterexample as a regression gate.
5. **Form the cluster** (#85). 3 nodes, `double`, ssd, on the relational store v1 with its catalog seeded. Island mode is on (lease, merge, ghost, routing), and physics runs on FlowRV. fdbserver, netphysd and a ghost share each node. A 10-minute two-browser run keeps `fly_instance_cpu_throttle` at zero on every node. The run starts at the smallest size whose baseline covers the measured tick of FlowRV, and moves up until it holds.
6. **Prove it on the page** (#86). A GitHub Actions workflow starts the cluster. It drives two headless browsers through throws across islands, a kill of 1 of 3 during play, and a kill of 2 then recovery. Then it stops the cluster.
7. **Stoppable** (#103). The host proxy's autostart triggers on TCP, not UDP, and autostop judges idleness from proxied traffic. The discovery fetch of the page wakes a node. The woken node starts its two peers through the Machines API. Proxy autostop stays off. netphysd stops itself after N idle minutes with zero WebTransport sessions. The page shows a waking state until the first frame. A started machine holds only a 5 s burst balance, so the page proof re-runs from a stopped cluster with zero throttle from the first frame.
8. **One engine** (#117). The evaluator compiles rule sets from their rows at commit, the seed tool converts RV64 guest ELFs, both into kind-1 programs, and the evaluator of netphysd runs both. This needs the resolved-program format (slots, interned integer ids, fixed goal order), the RV64 operation relations over a bounded linear memory, and the guest C ABI v1.
   - The first PR measures before anything is built. It takes the FlowRV instructions per tick of the page's 16-cube scene, times the cost per instruction of the RV64 operations of the evaluator in a one-core micro-benchmark, and compares that with the 15.6 ms tick. A miss brings the native artifact kind into this step. The seed tool would compile a converted program to native code for servers. Clients keep the portable kind.
   - Gates, each red first:
     - every instruction class that `Hidama/FlowRV.lean` specifies (RV64IM), converted and run, matches its step on Plausible-generated states (fixed seed, shrinking);
     - a planted mis-conversion (an arithmetic shift converted as a logical one) is found and shrunk;
     - the spec grows to the A and C forms under the same property;
     - F and D match Berkeley SoftFloat and FlowRV on edge-case corpora on x86-64 and arm64;
     - the MuJoCo world and the scenario and query guests, converted, produce the outputs, state digests and instruction counts of FlowRV on every tick, across double runs and across x86-64 and arm64;
     - rule sets give the answers of the Lean evaluator;
     - fuzzed ELFs (bad addresses, jumps into no instruction, unknown calls, spent fuel) end in deterministic traps;
     - two conversions of one input produce identical bytes.
   - Evaluator steps and time per tick are recorded beside those of FlowRV. netphysd restarts onto converted physics, and the page re-proves (step 6).
9. **The island layer into rules** (#98). The lease, merge and split, ghost and routing become rules over the relations that step 3 moved their state into (from the lease rules of the model slice). Morton codes and swept-AABB prediction become guests. Differential checks run against the merged C++ on replayed schedules, and against the Lean evaluator on the same rule text. The bench of spike 5024 gains the evaluator over an int-keyed resident store, beside native code over the same store. Gates: x86-64 and arm64 produce identical outcomes; a program swap during play leaves the 64 Hz tick sequence unbroken. netphysd restarts onto the rules, the page re-proves (step 6), and the host C++ island code leaves the tree.
10. **Zone-capacity spike** (#118). One netphysd zone on a single node, on the one engine, driven by `netphys_wtclient` bots. It ramps players (20 entities each at 15 Hz, poses relayed with interest) and dynamic bodies until a tick overruns or the CPU budget of the node is spent, on two sizes. The measured maximum per zone and per node, with evaluator steps per player-tick and per body-tick, sets the zone tunables. It gives the node count that a 156,716-player space needs. With the bench of step 9, it settles whether servers ever need the native artifact kind.
11. **Delete FlowRV and freeze the host** (#119). The FlowRV interpreter leaves netphysd and the workloads of the fork. The guests stay as RV64 sources that the seed tool converts. The Lean SMP and RVWMO modules and their witness executables leave `hidama-fdb`, since every guest that steps 8 to 11 convert runs on one hart. `Hidama/FlowRV.lean` stays as the converter's specification. netphysd seals (`readelf` NEEDED is `libfdb_c` and libc). Every later change to physics, the island layer or a game is a data commit. This doc describes the one-engine architecture and the feature set.

## Verification
- Required checks are green on both repos, with the core gates on both architectures:
  - the witness executables;
  - the slice property (its planted-false control finds and shrinks a counterexample);
  - the Lean and C++ tuple differential of the store, and its byte match with the `Tuple` of FDB;
  - a relation added by data alone;
  - the only-the-codec-writes-keys check with its planted raw write;
  - the handshake round-trips;
  - the netphys differential tools and determinism proof of the fork;
  - the lease-release, client-hazard and malformed-input regression gates;
  - the gates of the converter: the per-instruction property with its planted mis-conversion found and shrunk, the SoftFloat edge cases, the whole-guest differential against FlowRV, and the trap fuzz.
- On the page, from Actions:
  - with 1 of 3 nodes killed, play continues with no visible freeze;
  - with 2 down, commits stall without forking;
  - after recovery, progress resumes;
  - the two browsers converge;
  - `fly_instance_cpu_throttle` stays at zero on every node;
  - a stopped cluster reaches its first frame within the measured cold-start bound;
  - the cluster is stopped at the end of every run.
- After step 11, the same page run passes with every program converted, physics and the island layer included. The outcomes of the rules match the merged C++ on every replayed schedule. A program swap during play never misses a tick. Physics digests match bit for bit across x86-64, arm64 and a ghost. No RISC-V interpreter remains in either repository. A new MuJoCo build deploys as a data commit with no netphysd restart.

## Cost
Today nothing runs. Stopped, the cluster costs about $3 a month (3 volumes and a dedicated IPv4). Running, it bills per second for 3 nodes at the size that step 5 picks, only during test runs and play. Interpreted physics needs more CPU than shared-cpu-1x gives. That is the price of one engine.

## Parked
- The strengthened FDB placeholder: versions, a serializability theorem, one commit style, the live-FDB port.
- Federation, and fraud proofs from deterministic replay.
- The HTTP/3 to REBAC path inside the FDB simulator (#110).
- Machine translation at load (#96).
- Guest adopt-bodies (#101): per-island physics worlds that fuse on merge, which scale needs once a node stops holding the whole world.
- A bit-minimal value kind (`Hidama/Value.lean`), only if bytes per commit ever dominate.
- The native artifact kind, built by the seed tool, never at load.
- The later shared guests: navmesh paths, move-and-slide, noise.
- The asset guests (`usd.elf`, Basis Universal), rebuilt against the guest C ABI and converted. Their threading (oneTBB) is settled then. The asset bridge that runs them comes with them.
- A full load test of one space at the 156,716-player target.
- Fork CI reuses a cached `libfdb_c` in netphys-only PRs (#120).

/*
 * IslandAuthority.cpp
 *
 * This source file is part of the FoundationDB open source project
 *
 * Copyright 2013-2026 Apple Inc. and the FoundationDB project authors
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

// IslandAuthority — the Level-1 island-authority role. One recruited process holds one island (zone 0),
// claims its lease, and commits a tick under the lease's epoch fence each cadence. This is netphysd's
// authority loop (fdbserver/netphys/) composed over FoundationDB's own Flow transaction instead of the
// libfdb_c sidecar: the libnetphys lease templates are instantiated over the seam-A Flow adapter
// (NetphysFlowTxn.h), so each netphys call is a Flow coroutine this role co_awaits.
//
// Level 1 is deliberately GUEST-FREE. leaseCommitStaged CASes the island's durable tick
// (authKey(LEASE_STATE_TAG, zone, 0): prevTick -> prevTick+1) under the held epoch independent of what is
// staged, so an empty fenced commit advances the tick and proves the recruited role holds the island and
// drives its lease clock. The resident physics world (beginResidentWorld + stepWorldTick over the
// content-addressed guest ELF) is the next level: it is load-bearing for database stability (world held
// resident + per-tick deltas instead of re-reading state each tick) but has never run under the Sim2
// simulator, so it is added one attribute at a time rather than here.

#include <optional>
#include <utility>
#include <variant>
#include <vector>

#include "fdbclient/NativeAPI.h"
#include "fdbserver/core/ServerDBInfo.h"
#include "fdbserver/core/WaitFailure.h"
#include "fdbserver/core/WorkerInterface.h"
#include "fdbserver/islandauthority/IslandAuthority.h"
#include "fdbserver/netphys/NetphysKeys.h"
#include "fdbserver/netphys/NetphysLease.h"
#include "fdbserver/workloads/NetphysFlowTxn.h"
#include "flow/ActorCollection.h"
#include "flow/Trace.h"
#include "flow/flow.h"
#include "flow/network.h"

namespace {

// The island this Level-1 role holds. One process, one island; horizontal scale is N processes over
// disjoint zones competing on the lease, not one process over many zones.
constexpr uint32_t ISLAND_AUTHORITY_ZONE = 0;

// The lease TTL. A held island renews its expiry on every committed tick, well inside this window; the TTL
// governs only how soon a dead owner's island is admitted to a takeover (NetphysLease.h).
constexpr uint64_t LEASE_TTL_MS = 3000;

// The heartbeat cadence between fenced tick commits. Deterministic (a fixed delay on the sim clock), so a
// double run at one seed is bit-identical.
constexpr double TICK_PERIOD_SECONDS = 1.0 / 64.0;

// The epoch and ownership this role holds, lifted out of the core loop's coroutine frame so the entry
// actor can release the lease on a clean halt (the core is cancelled before that release runs, so its own
// frame is already gone). Mirrors ConsistencyScan's memory-state object.
struct IslandAuthorityState : public ReferenceCounted<IslandAuthorityState> {
	uint64_t owner = 0;
	uint64_t epoch = 0;
	bool held = false; // true == we still hold the lease at `epoch`, so a release is meaningful
};

uint64_t nowMilliseconds() {
	return static_cast<uint64_t>(g_network->now() * 1000.0);
}

// Run a libnetphys lease call (which catches netphys::TxnError in its own retry loop) and relabel any
// TxnError that still escapes — from its trailing onError handshake on a non-retryable code — back to a
// real Flow Error, so the integer code reaches the trace instead of surfacing as unknown_error(4000) ==
// SevError, which would fail the determinism gate. It does NOT retry; the lease call already did.
template <class ResultType, class Operation>
Future<ResultType> guardTxnError(Operation operation) {
	try {
		ResultType value = co_await operation();
		co_return value;
	} catch (netphys::TxnError& txnError) {
		if (txnError.code == netphys::TXN_OPERATION_CANCELLED) {
			throw; // 1101 == actor_cancelled: never swallowed
		}
		throw Error::fromCode(txnError.code);
	}
}

// The island loop: claim the lease, then stage an empty attempt and commit it under the epoch fence each
// cadence, advancing the durable tick, until we are fenced out. The entry actor owns lease release (it must
// survive this frame's cancellation on a halt), so this loop never releases.
Future<Void> islandAuthorityCore(Database database,
                                 IslandAuthorityInterface interface,
                                 Reference<IslandAuthorityState> state) {
	Transaction transaction(database);
	netphys::gate::FlowTxnAdapter adapter{ &transaction };

	uint32_t zone = ISLAND_AUTHORITY_ZONE;
	uint64_t me = interface.leaseOwnerId();
	state->owner = me;

	// Claim the island lease. leaseClaim catches TxnError internally; while a live owner still holds the
	// island it returns claimed == false, so wait a beat and try again. The claim bumps the epoch (our
	// fence token) and reads back the durable committed tick (claim preserves it -> a bit-identical resume).
	netphys::ClaimResult claim;
	for (;;) {
		claim = co_await guardTxnError<netphys::ClaimResult>(
		    [&adapter, zone, me]() { return netphys::leaseClaim(adapter, zone, me, nowMilliseconds(), LEASE_TTL_MS); });
		if (claim.claimed) {
			break;
		}
		co_await delay(1.0);
	}
	state->epoch = claim.epoch;
	state->held = true;
	TraceEvent("IslandAuthority_Claimed", interface.id())
	    .detail("Zone", zone)
	    .detail("Owner", me)
	    .detail("Epoch", claim.epoch)
	    .detail("Tick", claim.tick);

	netphys::IslandTickChain chain;
	chain.epoch = claim.epoch;
	chain.tick = claim.tick;

	for (;;) {
		// Stage the Level-1 heartbeat: no state writes. leaseCommitStaged dereferences chain.staged, so an
		// attempt must be staged before the commit; the fenced commit advances the durable tick regardless
		// of the (here empty) staged writes.
		if (chain.stepsWorld()) {
			chain.stage(std::vector<std::pair<netphys::ByteString, std::optional<netphys::ByteString>>>{});
		}

		int outcome = co_await guardTxnError<int>([&adapter, zone, me, &chain]() {
			return netphys::leaseCommitStaged(adapter, zone, me, chain, nowMilliseconds(), LEASE_TTL_MS);
		});
		chain.resolve(outcome);

		if (outcome == netphys::LEASE_FENCED) {
			// Another node bumped the epoch past ours: we no longer hold the island, so stop. The new owner
			// takes it from here and no release is owed.
			state->held = false;
			TraceEvent("IslandAuthority_Fenced", interface.id()).detail("Zone", zone).detail("Epoch", chain.epoch);
			co_return;
		}

		co_await delay(TICK_PERIOD_SECONDS);
	}
}

// Release the lease we still hold, in a fresh transaction, outside the cancelled core's frame. leaseRelease
// catches TxnError internally; the guard only relabels a straggler.
Future<Void> releaseIslandLease(Database database, Reference<IslandAuthorityState> state) {
	Transaction transaction(database);
	netphys::gate::FlowTxnAdapter adapter{ &transaction };
	co_await guardTxnError<bool>([&adapter, state]() {
		return netphys::leaseRelease(adapter, ISLAND_AUTHORITY_ZONE, state->owner, state->epoch);
	});
	state->held = false;
}

} // namespace

Future<Void> islandAuthority(IslandAuthorityInterface interf, Reference<AsyncVar<ServerDBInfo> const> dbInfo) {
	Database db = openDBOnServer(dbInfo, TaskPriority::DefaultEndpoint, LockAware::True);
	ActorCollection actors;
	Reference<IslandAuthorityState> state = makeReference<IslandAuthorityState>();

	TraceEvent("IslandAuthority_Start", interf.id()).log();
	actors.add(traceRole(Role::ISLAND_AUTHORITY, interf.id()));
	actors.add(waitFailureServer(interf.waitFailure.getFuture()));
	Future<Void> core = islandAuthorityCore(db, interf, state);

	try {
		// actors.getResult() never returns without throwing. core returns when it is fenced off the island;
		// a halt request arrives on index 1.
		std::variant<Void, HaltIslandAuthorityRequest, Void> result =
		    co_await race(core, interf.haltIslandAuthority.getFuture(), actors.getResult());
		core = Void(); // cancel the island loop before releasing so no in-flight commit races the release

		if (state->held) {
			co_await releaseIslandLease(db, state);
		}

		if (result.index() == 1) {
			HaltIslandAuthorityRequest request = std::get<1>(std::move(result));
			request.reply.send(Void());
			TraceEvent("IslandAuthority_Halted", interf.id()).detail("ReqID", request.requesterID);
		} else {
			TraceEvent("IslandAuthority_Dropped", interf.id());
		}
	} catch (Error& error) {
		// On cancellation the island is handed over by TTL expiry (a release cannot be co_awaited while
		// unwinding a cancellation). Any other error is a role failure the worker re-recruits past; rethrow
		// either way, and never at SevError here, so a benign cancellation does not fail the run.
		TraceEvent("IslandAuthority_Error", interf.id()).errorUnsuppressed(error);
		throw;
	}
}

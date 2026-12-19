/*
 * IslandAuthorityGate.cpp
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

/*
 * A Level-1 simulation gate for the recruited IslandAuthority role (the netphys island authority).
 *
 * With SERVER_KNOBS->ISLAND_AUTHORITY_ENABLED on (the pass toml sets island_authority_enabled = true),
 * the cluster controller recruits one IslandAuthority worker. That worker claims zone 0's island lease and
 * commits a tick under the lease epoch each cadence; the lease-epoch CAS advances the durable tick counter
 * at authKey(LEASE_STATE_TAG, 0, 0) independent of what is staged. Level 1 is guest-free: no resident
 * physics world steps yet, so the tick advances on empty fenced commits (the resident world is Level 2).
 *
 * Success is defined before the run and all three conditions must hold:
 *   1. an IslandAuthority interface is present in ServerDBInfo (dbInfo->get().islandAuthority.present());
 *   2. zone 0's lease is held by the recruited role (the lease owner id is the role's node id, and not
 *      the released/unowned owner LEASE_OWNER_NOBODY); and
 *   3. zone 0's durable tick advanced over the run (an end read strictly greater than a start read).
 *
 * This is a gate that can FAIL: the planted control (island_authority_enabled = false, see
 * IslandAuthorityGate-control.toml) recruits no role, the interface never appears, and check() returns
 * false rather than skipping. The gate only reads the keyspace; it does not drive the role.
 */

#include <cstdint>
#include <optional>
#include <set>
#include <string_view>

#include "fdbclient/NativeAPI.h"
#include "fdbserver/core/ServerDBInfo.h" // workloads.h only forward-declares ServerDBInfo; islandAuthority needs the definition
#include "fdbserver/tester/workloads.h"
#include "flow/Trace.h"

// The gate drives seam-A: a Flow Transaction wrapped as the NetphysTxn concept, so the flow-free lease
// templates read the authority keyspace over FoundationDB's own runtime.
#include "NetphysFlowTxn.h"
#include "fdbserver/netphys/INetphysTxn.h"
#include "fdbserver/netphys/NetphysKeys.h"
#include "fdbserver/netphys/NetphysLease.h"

struct IslandAuthorityGateWorkload : TestWorkload {
	static constexpr auto NAME = "IslandAuthorityGate";

	uint32_t zone;
	double presenceTimeoutSeconds; // bound on the wait for the recruited interface to appear
	double tickTimeoutSeconds; // bound on the wait for the durable tick to advance
	bool verified = false;

	// One consistent read of zone 0's lease directory + its durable tick counter.
	struct Observation {
		bool leasePresent = false;
		uint64_t owner = 0;
		uint64_t tick = 0;
	};

	IslandAuthorityGateWorkload(WorkloadContext const& wcx) : TestWorkload(wcx) {
		zone = (uint32_t)getOption(options, "zone"_sr, 0);
		presenceTimeoutSeconds = getOption(options, "presenceTimeoutSeconds"_sr, 60.0);
		tickTimeoutSeconds = getOption(options, "tickTimeoutSeconds"_sr, 30.0);
	}

	Future<Void> start(Database const& cx) override { return clientId == 0 ? _run(this, cx) : Void(); }
	Future<bool> check(Database const& cx) override { return clientId != 0 || verified; }
	void getMetrics(std::vector<PerfMetric>&) override {}

	// Attrition reboots a random worker. Killing the single recruited IslandAuthority would force a
	// re-recruit under a fresh id and a lease-TTL failover — a question this L1 gate does not test.
	void disableFailureInjectionWorkloads(std::set<std::string>& out) const override { out.insert("Attrition"); }

	// The gate ties the lease owner to the recruited role through the interface's own leaseOwnerId(), the
	// same accessor the role uses when it claims and commits, so the two can never drift.

	// Read the lease record and the durable tick for one zone in a single transaction, so owner and tick
	// come from one consistent snapshot. Over the Flow adapter a failed read propagates Flow's own Error,
	// so the retry loop branches on .code() (actor_cancelled is rethrown, never swallowed).
	static Future<Observation> observe(Database cx, uint32_t zone) {
		Transaction transaction(cx);
		netphys::gate::FlowTxnAdapter adapter{ &transaction };
		for (;;) {
			int transientCode = 0;
			try {
				std::optional<netphys::keys::LeaseRecord> leaseRecord = co_await netphys::leaseRead(adapter, zone);
				std::optional<netphys::ByteString> stateRaw =
				    co_await adapter.get(netphys::keys::authKey(netphys::keys::LEASE_STATE_TAG, zone, 0));
				Observation observation;
				observation.leasePresent = leaseRecord.has_value();
				observation.owner = leaseRecord.has_value() ? leaseRecord->owner : 0;
				observation.tick = stateRaw.has_value() ? netphys::keys::parseU64(*stateRaw) : 0;
				co_return observation;
			} catch (Error& error) {
				// co_await is not allowed in a catch handler: capture the code, replay below.
				if (error.code() == error_code_actor_cancelled) {
					throw;
				}
				transientCode = error.code();
			}
			co_await adapter.onError(transientCode);
		}
	}

	static Future<Void> _run(IslandAuthorityGateWorkload* self, Database cx) {
		// 1. Wait, bounded, for the recruited singleton to broadcast into ServerDBInfo. The planted control
		// (knob off) recruits no role, so this wait expires and the gate fails rather than hanging.
		double presenceDeadline = g_network->now() + self->presenceTimeoutSeconds;
		bool rolePresent = false;
		while (g_network->now() < presenceDeadline) {
			if (self->dbInfo->get().islandAuthority.present()) {
				rolePresent = true;
				break;
			}
			co_await delay(1.0);
		}
		if (!rolePresent) {
			TraceEvent(SevWarnAlways, "IslandAuthorityGateRoleAbsent")
			    .detail("Zone", self->zone)
			    .detail("WaitedSeconds", self->presenceTimeoutSeconds);
			self->verified = false; // the planted control lands here: FAIL, not skip
			ASSERT(self->verified); // hard FDB-verdict failure: a run that recruits no role is not a pass
			co_return;
		}

		// 2. Record the durable tick now that the role exists; require a later read strictly greater.
		Observation startObservation = co_await observe(cx, self->zone);
		uint64_t startTick = startObservation.tick;

		// 3. Let several island ticks commit, polling until the role holds zone 0's lease and the tick
		// advances past the start. expectedOwner is recomputed from the live interface each pass, so the
		// comparison and the trace reflect the interface as read at the end of the run.
		double advanceDeadline = g_network->now() + self->tickTimeoutSeconds;
		bool ownerHeld = false;
		bool tickAdvanced = false;
		Observation lastObservation = startObservation;
		UID lastInterfaceId;
		uint64_t lastExpectedOwner = 0;
		while (g_network->now() < advanceDeadline) {
			co_await delay(1.0);
			if (!self->dbInfo->get().islandAuthority.present()) {
				continue; // role vanished mid-run (should not happen with Attrition disabled)
			}
			lastInterfaceId = self->dbInfo->get().islandAuthority.get().id();
			lastExpectedOwner = self->dbInfo->get().islandAuthority.get().leaseOwnerId();
			lastObservation = co_await observe(cx, self->zone);
			ownerHeld = lastObservation.leasePresent && lastObservation.owner != netphys::LEASE_OWNER_NOBODY &&
			            lastObservation.owner == lastExpectedOwner;
			tickAdvanced = lastObservation.tick > startTick;
			if (ownerHeld && tickAdvanced) {
				break;
			}
		}

		bool stillPresent = self->dbInfo->get().islandAuthority.present();
		self->verified = stillPresent && ownerHeld && tickAdvanced;
		TraceEvent(self->verified ? SevInfo : SevWarnAlways, "IslandAuthorityGateResult")
		    .detail("Zone", self->zone)
		    .detail("RolePresent", stillPresent)
		    .detail("InterfaceId", lastInterfaceId)
		    .detail("ExpectedOwner", lastExpectedOwner)
		    .detail("LeaseOwner", lastObservation.owner)
		    .detail("OwnerHeld", ownerHeld)
		    .detail("StartTick", startTick)
		    .detail("EndTick", lastObservation.tick)
		    .detail("TickAdvanced", tickAdvanced);
		// Fail by FDB's own verdict (non-zero exit) unless the recruited role held the lease and advanced the
		// tick. check() returning false does not fail the run on its own, so the planted control needs this.
		ASSERT(self->verified);
		co_return;
	}
};

WorkloadFactory<IslandAuthorityGateWorkload> IslandAuthorityGateWorkloadFactory(UntrustedMode::False);

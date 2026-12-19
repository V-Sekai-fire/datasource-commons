/*
 * IslandAuthorityInterface.h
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

#pragma once

#include "fdbclient/FDBTypes.h"
#include "fdbrpc/Locality.h"
#include "fdbrpc/fdbrpc.h"
#include "flow/serialize.h"

// The recruited-role interface for the IslandAuthority role, a minimal mirror of ConsistencyScanInterface:
// a waitFailure stream the cluster controller monitors and a halt stream it uses to retire the role. Unlike
// ConsistencyScanInterface this is a SERVER-side header (fdbserver/core), deliberately kept out of the
// client library so the new serialized types do not perturb the client build hash: its only includers are
// the carried WorkerInterface.h and ServerDBInfo.h, which the hidama-free library builds see in their
// pristine Apple form.
struct IslandAuthorityInterface {
	constexpr static FileIdentifier file_identifier = 4710331;
	RequestStream<ReplyPromise<Void>> waitFailure;
	RequestStream<struct HaltIslandAuthorityRequest> haltIslandAuthority;
	struct LocalityData locality;
	UID myId;

	IslandAuthorityInterface() = default;
	explicit IslandAuthorityInterface(const struct LocalityData& l, UID id) : locality(l), myId(id) {}

	void initEndpoints() {}
	UID id() const { return myId; }
	NetworkAddress address() const { return waitFailure.getEndpoint().getPrimaryAddress(); }
	bool operator==(const IslandAuthorityInterface& r) const { return id() == r.id(); }
	bool operator!=(const IslandAuthorityInterface& r) const { return !(*this == r); }

	// The id this authority writes into an island lease's owner slot. Both the role (when it claims and
	// commits) and the gate (when it checks who holds the island) derive the owner the same way through
	// here, so the two can never drift. The lease rejects owner 0 (NetphysLease.h LEASE_OWNER_NOBODY), so a
	// UID that happens to fold to zero folds to 1 instead.
	uint64_t leaseOwnerId() const {
		uint64_t owner = myId.first() ^ myId.second();
		return owner == 0 ? 1 : owner;
	}

	template <class Archive>
	void serialize(Archive& ar) {
		serializer(ar, waitFailure, haltIslandAuthority, locality, myId);
	}
};

struct HaltIslandAuthorityRequest {
	constexpr static FileIdentifier file_identifier = 4710332;
	UID requesterID;
	ReplyPromise<Void> reply;

	HaltIslandAuthorityRequest() = default;
	explicit HaltIslandAuthorityRequest(UID uid) : requesterID(uid) {}

	template <class Ar>
	void serialize(Ar& ar) {
		serializer(ar, requesterID, reply);
	}
};

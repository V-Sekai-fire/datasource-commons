/*
 * hold_differential.cpp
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

// hold_differential.cpp -- the idempotency gate for netphys::releaseLapsedHold's commit-retry
// (NetphysHold.h), run over the in-memory Txn with NO FDB and NO flow, mirroring rebac_differential.cpp.
//
// releaseLapsedHold is the LIVE release path: netphysd re-invokes it every tick for each lapsed hold, and
// its committed CubeAuthority feeds island.authority[gid-1], which cubeFrame broadcasts. So a commit that
// reported commit_unknown_result (1021) but LANDED must resolve to OUT_COMMITTED with the committed
// authority -- not report a transient error (today) that, next tick, re-reads the cleared hold and returns
// OUT_DENIED, a branch the caller never uses to refresh the authority, leaving the lapsed player broadcast
// at a stale clock. This gate seeds a fresh in-memory store per row, arms a commit fault, runs the real
// releaseLapsedHold, and asserts the Outcome, the authority rows, and the reported CubeAuthority.
//
// Rows 1-3 (no fault, DENIED, 1020) hold today. Rows 4-7 are the retry-and-resolve rows: they FAIL on the
// current single-shot code (any non-1020/1101 code returns OUT_ERR), because today there is no onError loop
// at all. Row 5 is the landed-1021 row the fix exists for, row 6 the not-landed-1021 re-apply, row 7 the
// clock-guard discriminator (a concurrent actor cleared the hold and advanced the clock past our target,
// so the resolve must NOT fire and the re-read reports DENIED). Row 8 is the planted control: a
// known-correct release asserted against the off-by-one clock a double-bump would produce, which the
// harness must CATCH.
#include "fdbserver/netphys/NetphysCore.h"
#include "fdbserver/netphys/NetphysHold.h"
#include "fdbserver/netphys/NetphysKeys.h"
#include "fdbserver/netphys/tools/MemTxn.h"

#include <cstdint>
#include <cstdio>
#include <functional>
#include <map>
#include <optional>
#include <string>

static const uint32_t ZONE = 3;
static const uint32_t GID = 7;
static const uint32_t PLAYER = 11; // "P" throughout the matrix
static const uint32_t OTHER_PLAYER = 22; // "Q", the player holding the cube in the DENIED row

static std::string authKeyFor(uint8_t p_tag) {
	return netphys::keys::authKey(p_tag, ZONE, GID);
}
static void seedU32(std::map<std::string, std::string>& r_store, uint8_t p_tag, uint32_t p_value) {
	r_store[authKeyFor(p_tag)] = netphys::keys::valueU32(p_value);
}
static void seedClock(std::map<std::string, std::string>& r_store, uint64_t p_value) {
	r_store[authKeyFor(5)] = netphys::keys::valueU64(p_value);
}

// The authority rows as they stand after a row runs: holds (tag 9), controls (tag 4), clock (tag 5).
struct AuthorityRows {
	std::optional<uint32_t> holds;
	std::optional<uint32_t> owner;
	uint64_t clock = 0;
};
static std::optional<uint32_t> readU32(std::map<std::string, std::string> const& p_store, uint8_t p_tag) {
	std::string const key = authKeyFor(p_tag);
	if (!p_store.contains(key)) {
		return std::nullopt;
	}
	std::string const& value = p_store.at(key);
	uint32_t result = 0;
	for (int index = 0; index < 4 && index < (int)value.size(); index++) {
		result = (result << 8) | (uint8_t)value[index];
	}
	return result;
}
static AuthorityRows readAuthority(std::map<std::string, std::string> const& p_store) {
	std::string const clockKey = authKeyFor(5);
	uint64_t clock = p_store.contains(clockKey) ? netphys::keys::parseU64(p_store.at(clockKey)) : 0;
	return AuthorityRows{ readU32(p_store, 9), readU32(p_store, 4), clock };
}

static const char* outcomeName(int p_outcome) {
	switch (p_outcome) {
	case netphys::OUT_COMMITTED:
		return "COMMITTED";
	case netphys::OUT_DENIED:
		return "DENIED";
	case netphys::OUT_CONFLICT:
		return "CONFLICT";
	default:
		return "ERR";
	}
}

static int g_fail = 0;
// A planted control runs with g_planted set: a mismatch is then the point (CAUGHT), and a match is the
// failure (MISSED), as rebac_differential's control does.
static bool g_planted = false;
static int g_caught = 0;

// What a row expects: the Outcome, the three authority rows, and -- when the outcome is COMMITTED -- the
// CubeAuthority the function reported, which the live caller writes into island.authority.
struct Expectation {
	int outcome = netphys::OUT_COMMITTED;
	bool holdsPresent = false;
	uint32_t holdsPlayer = 0;
	uint32_t owner = 0;
	uint64_t clock = 0;
	uint32_t committedOwner = 0;
	uint64_t committedClock = 0;
};

static void expectAuthority(const char* p_what,
                            int p_outcome,
                            AuthorityRows const& p_got,
                            netphys::CubeAuthority const& p_committed,
                            Expectation p_want) {
	bool holdsOk =
	    p_got.holds.has_value() == p_want.holdsPresent && (!p_want.holdsPresent || *p_got.holds == p_want.holdsPlayer);
	uint32_t ownerValue = p_got.owner.value_or(0);
	// The reported CubeAuthority is only read on a COMMITTED outcome; on any other it is left untouched.
	bool committedOk = p_outcome != netphys::OUT_COMMITTED ||
	                   (p_committed.owner == p_want.committedOwner && p_committed.clock == p_want.committedClock);
	bool ok = p_outcome == p_want.outcome && holdsOk && ownerValue == p_want.owner && p_got.clock == p_want.clock &&
	          committedOk;
	char gotText[128];
	std::snprintf(gotText,
	              sizeof(gotText),
	              "got %s holds=%lld owner=%u clock=%llu auth=(%u,%llu)",
	              outcomeName(p_outcome),
	              p_got.holds.has_value() ? (long long)*p_got.holds : -1,
	              ownerValue,
	              (unsigned long long)p_got.clock,
	              p_committed.owner,
	              (unsigned long long)p_committed.clock);
	char wantText[128];
	std::snprintf(wantText,
	              sizeof(wantText),
	              "want %s holds=%lld owner=%u clock=%llu auth=(%u,%llu)",
	              outcomeName(p_want.outcome),
	              p_want.holdsPresent ? (long long)p_want.holdsPlayer : -1,
	              p_want.owner,
	              (unsigned long long)p_want.clock,
	              p_want.committedOwner,
	              (unsigned long long)p_want.committedClock);
	if (g_planted) {
		std::printf("  %-52s %-52s %-52s %s\n", p_what, gotText, wantText, ok ? "MISSED" : "CAUGHT");
		g_caught += ok ? 0 : 1;
		return;
	}
	std::printf("  %-52s %-52s %-52s %s\n", p_what, gotText, wantText, ok ? "PASS" : "FAIL");
	if (!ok) {
		g_fail++;
	}
}

static void expectTrue(const char* p_what, bool p_ok, const char* p_detail) {
	std::printf("  %-52s %-106s %s\n", p_what, p_detail, p_ok ? "PASS" : "FAIL");
	if (!p_ok) {
		g_fail++;
	}
}

// Drive the real releaseLapsedHold over the in-memory Txn to completion, capturing the reported authority.
// valueOr surfaces an unexpected thrown error as OUT_ERR rather than aborting, so a row that throws reads as
// a loud mismatch, not a crash.
static int runRelease(std::map<std::string, std::string>& r_store,
                      MemFaults& r_faults,
                      uint32_t p_player,
                      netphys::CubeAuthority& r_committed) {
	MemTxn txn{ &r_store, {}, &r_faults };
	return valueOr(netphys::releaseLapsedHold(txn, ZONE, GID, p_player, &r_committed), (int)netphys::OUT_ERR);
}

// A MemTxn whose onError first lets a concurrent writer touch the store, so a row can model another actor
// clearing the hold and advancing the clock between our lost commit and its replay -- the state in which the
// 1021 resolve's clock guard earns its keep. Satisfies the seam-A concept by delegating to an inner MemTxn.
struct HookedTxn {
	MemTxn inner;
	std::function<void()> onFirstError;

	template <class T>
	using Result = Sync<T>;
	using Error = netphys::TxnError;
	static int code(netphys::TxnError const& p_error) { return p_error.code; }

	Sync<std::optional<netphys::ByteString>> get(netphys::ByteView p_key) { co_return co_await inner.get(p_key); }
	void set(netphys::ByteView p_key, netphys::ByteView p_value) { inner.set(p_key, p_value); }
	void clear(netphys::ByteView p_key) { inner.clear(p_key); }
	Sync<netphys::Unit> commit() { co_return co_await inner.commit(); }
	Sync<netphys::Unit> onError(int p_code) {
		if (onFirstError) {
			std::function<void()> hook = std::move(onFirstError);
			onFirstError = nullptr;
			hook();
		}
		co_return co_await inner.onError(p_code);
	}
	void reset() { inner.reset(); }
};

int main() {
	std::printf("hold_differential -- netphys::releaseLapsedHold commit-retry idempotency (landed 1021)\n");

	// 1. The lapsed hold P still holds, no fault: holds + controls cleared, clock c -> c+1, authority (0, c+1).
	{
		std::map<std::string, std::string> store;
		seedU32(store, 9, PLAYER); // P holds
		seedU32(store, 4, PLAYER); // and controls
		seedClock(store, 5); // c = 5
		MemFaults faults;
		netphys::CubeAuthority committed;
		int outcome = runRelease(store, faults, PLAYER, committed);
		expectAuthority("1. a lapsed hold clears and bumps the clock",
		                outcome,
		                readAuthority(store),
		                committed,
		                Expectation{ netphys::OUT_COMMITTED, false, 0, 0, 6, 0, 6 });
	}

	// 2. The hold row has moved on to another player: DENIED, nothing written.
	{
		std::map<std::string, std::string> store;
		seedU32(store, 9, OTHER_PLAYER); // Q now holds
		seedClock(store, 5);
		MemFaults faults;
		netphys::CubeAuthority committed;
		int outcome = runRelease(store, faults, PLAYER, committed);
		expectAuthority("2. a hold held by another: denied",
		                outcome,
		                readAuthority(store),
		                committed,
		                Expectation{ netphys::OUT_DENIED, true, OTHER_PLAYER, 0, 5, 0, 0 });
	}

	// 3. A 1020 at commit is the observed conflict: terminal OUT_CONFLICT, nothing applied.
	{
		std::map<std::string, std::string> store;
		seedU32(store, 9, PLAYER);
		seedU32(store, 4, PLAYER);
		seedClock(store, 5);
		MemFaults faults;
		faults.armed = { CommitFault::CONFLICT };
		netphys::CubeAuthority committed;
		int outcome = runRelease(store, faults, PLAYER, committed);
		expectAuthority("3. a 1020 at commit is a terminal conflict",
		                outcome,
		                readAuthority(store),
		                committed,
		                Expectation{ netphys::OUT_CONFLICT, true, PLAYER, PLAYER, 5, 0, 0 });
		expectTrue("3. the armed 1020 was consumed", faults.armed.empty(), "the fault reached the Txn");
	}

	// 4. A 1007 did NOT land: onError replays the attempt from a fresh read, which commits once -- clock +1.
	//    FAILS on the single-shot code, which returns OUT_ERR for a 1007 (there is no onError loop today).
	{
		std::map<std::string, std::string> store;
		seedU32(store, 9, PLAYER);
		seedU32(store, 4, PLAYER);
		seedClock(store, 5);
		MemFaults faults;
		faults.armed = { CommitFault::TRANSACTION_TOO_OLD };
		netphys::CubeAuthority committed;
		int outcome = runRelease(store, faults, PLAYER, committed);
		expectAuthority("4. a not-landed 1007 replays and commits once",
		                outcome,
		                readAuthority(store),
		                committed,
		                Expectation{ netphys::OUT_COMMITTED, false, 0, 0, 6, 0, 6 });
		expectTrue("4. the armed 1007 was consumed", faults.armed.empty(), "the fault reached the Txn");
	}

	// 5. The release whose commit LANDED, then reported 1021. The hold and controls are already cleared
	//    durably and the clock reached c+1, so the correct answer is OUT_COMMITTED with authority (0, c+1).
	//    The single-shot code returns OUT_ERR; next tick the live caller would re-read the empty hold and get
	//    OUT_DENIED, a branch that never refreshes island.authority -- the stale-clock broadcast this fixes.
	{
		std::map<std::string, std::string> store;
		seedU32(store, 9, PLAYER);
		seedU32(store, 4, PLAYER);
		seedClock(store, 5);
		MemFaults faults;
		faults.armed = { CommitFault::UNKNOWN_APPLIED };
		netphys::CubeAuthority committed;
		int outcome = runRelease(store, faults, PLAYER, committed);
		expectAuthority("5. release, landed 1021: committed, authority refreshed",
		                outcome,
		                readAuthority(store),
		                committed,
		                Expectation{ netphys::OUT_COMMITTED, false, 0, 0, 6, 0, 6 });
		expectTrue("5. the armed 1021 was consumed", faults.armed.empty(), "the fault reached the Txn");
	}

	// 6. The release whose commit did NOT land, then reported 1021 (UNKNOWN_LOST). The replay re-reads the
	//    hold still present, so the resolve does not fire: the attempt re-applies to clock c+1.
	{
		std::map<std::string, std::string> store;
		seedU32(store, 9, PLAYER);
		seedU32(store, 4, PLAYER);
		seedClock(store, 5);
		MemFaults faults;
		faults.armed = { CommitFault::UNKNOWN_LOST };
		netphys::CubeAuthority committed;
		int outcome = runRelease(store, faults, PLAYER, committed);
		expectAuthority("6. release, not-landed 1021: re-applies to c+1",
		                outcome,
		                readAuthority(store),
		                committed,
		                Expectation{ netphys::OUT_COMMITTED, false, 0, 0, 6, 0, 6 });
		expectTrue("6. the armed 1021 was consumed", faults.armed.empty(), "the fault reached the Txn");
	}

	// 7. The clock-guard discriminator. Our commit did NOT land (1021 UNKNOWN_LOST); between it and the
	//    replay, a concurrent actor cleared the hold and controls and advanced the clock to c+2. The replay
	//    then sees hold absent and controls 0 -- rebacLanded(RELEASE) true -- but the clock has overrun our
	//    target c+1, so the clock guard blocks the resolve and the re-read reports OUT_DENIED: our release did
	//    not land, and we do not claim credit for another actor's. WITHOUT the clock guard the resolve fires
	//    on the unchanged predicate and wrongly reports OUT_COMMITTED at the clock we never wrote.
	{
		std::map<std::string, std::string> store;
		seedU32(store, 9, PLAYER);
		seedU32(store, 4, PLAYER);
		seedClock(store, 5); // c = 5, our target would be 6
		MemFaults faults;
		faults.armed = { CommitFault::UNKNOWN_LOST };
		HookedTxn txn{ MemTxn{ &store, {}, &faults }, [&store]() {
			              store.erase(authKeyFor(9)); // a concurrent actor released it first
			              store.erase(authKeyFor(4));
			              store[authKeyFor(5)] = netphys::keys::valueU64(7); // and advanced the clock to c+2
			          } };
		netphys::CubeAuthority committed;
		int outcome = valueOr(netphys::releaseLapsedHold(txn, ZONE, GID, PLAYER, &committed), (int)netphys::OUT_ERR);
		expectAuthority("7. not-landed 1021, clock overran: denied (clock guard)",
		                outcome,
		                readAuthority(store),
		                committed,
		                Expectation{ netphys::OUT_DENIED, false, 0, 0, 7, 0, 0 });
		expectTrue("7. the armed 1021 was consumed", faults.armed.empty(), "the fault reached the Txn");
	}

	// 8. PLANTED CONTROL. A known-correct release (no fault) commits clock c -> c+1 = 6. We assert the
	//    off-by-one c+2 = 7 a double-bump would produce. The harness MUST catch this mismatch (CAUGHT); a
	//    MISSED here would mean rows 5 and 6 prove nothing about the clock.
	{
		std::map<std::string, std::string> store;
		seedU32(store, 9, PLAYER);
		seedU32(store, 4, PLAYER);
		seedClock(store, 5); // c = 5, so the correct post-release clock is 6
		MemFaults faults;
		netphys::CubeAuthority committed;
		int outcome = runRelease(store, faults, PLAYER, committed);
		g_planted = true;
		expectAuthority("8. PLANTED: wrong clock c+2 must be caught",
		                outcome,
		                readAuthority(store),
		                committed,
		                Expectation{ netphys::OUT_COMMITTED, false, 0, 0, 7, 0, 7 });
		g_planted = false;
		expectTrue("8. the planted wrong value was caught", g_caught == 1, "the clock comparison can see it");
	}

	std::printf("RESULT: %s\n",
	            g_fail == 0 ? "releaseLapsedHold's commit-retry is idempotent on every row"
	                        : "NON-IDEMPOTENT REPLAY FOUND (releaseLapsedHold mishandles a landed 1021)");
	return g_fail == 0 ? 0 : 1;
}

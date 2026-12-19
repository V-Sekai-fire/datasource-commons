/*
 * rebac_differential.cpp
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

// rebac_differential.cpp -- the idempotency gate for netphys::rebacApply's commit-retry (NetphysCore.h),
// run over the in-memory Txn with NO FDB and NO flow, mirroring lease_differential.cpp.
//
// A commit that reports commit_unknown_result (1021) may already have LANDED its writes; the FDB client
// cannot tell. rebacApply replays such a commit through onError, so the replay MUST be idempotent: a GRAB
// that landed must not bump the clock a second time, and a RELEASE that landed must not read its own cleared
// hold back and report OUT_DENIED. This gate seeds a fresh in-memory store per row, arms the landed-1021
// fault (MemFaults::UNKNOWN_APPLIED), runs the real rebacApply, and asserts the Outcome together with the
// holds/owner/clock rows against the CORRECT post-replay semantics.
//
// Rows 1-4 exercise the no-fault, blocked, terminal-conflict (1020) and replay-a-not-landed-transient (1007)
// paths, which hold today. Rows 5-7 are the landed-1021 idempotency rows: they FAIL on the current code
// (the clock double-bumps on GRAB/STATE, and the replayed RELEASE returns OUT_DENIED) -- the bug this gate
// exists to catch. Rows 8-9 are the clock-guard rows: a NOT-landed 1021 (UNKNOWN_LOST) on STATE/TAKE, whose
// rebacLanded predicate (controller == player) is already true, so only the clock guard keeps the resolve
// from firing on the unchanged clock and dropping the write. Row 10 is the planted control: a known-correct
// GRAB asserted against the off-by-one clock the bug produces, which the harness must CATCH, proving the
// clock comparison can see a wrong value.
#include "fdbserver/netphys/NetphysCore.h"
#include "fdbserver/netphys/NetphysKeys.h"
#include "fdbserver/netphys/tools/MemTxn.h"

#include <cstdint>
#include <cstdio>
#include <map>
#include <optional>
#include <string>

// One cube in one zone is enough: the authority rows (holds=tag 9, owner/controls=tag 4, clock=tag 5) all
// key on (zone, gid), so the whole matrix contends on this single cube.
static const uint32_t ZONE = 3;
static const uint32_t GID = 7;
static const uint32_t PLAYER = 11; // "P" throughout the matrix
static const uint32_t OTHER_PLAYER = 22; // "Q", the player that holds the cube in the blocked row

static std::string authKeyFor(uint8_t p_tag) {
	return netphys::keys::authKey(p_tag, ZONE, GID);
}
static void seedU32(std::map<std::string, std::string>& r_store, uint8_t p_tag, uint32_t p_value) {
	r_store[authKeyFor(p_tag)] = netphys::keys::valueU32(p_value);
}
static void seedClock(std::map<std::string, std::string>& r_store, uint64_t p_value) {
	r_store[authKeyFor(5)] = netphys::keys::valueU64(p_value);
}

// The authority rows as they stand after a row runs. An absent holds/owner row is std::nullopt (a cleared
// hold is observably distinct from one still held); an absent clock reads as 0, as rebacApply itself reads it.
struct AuthorityRows {
	std::optional<uint32_t> holds;
	std::optional<uint32_t> owner;
	uint64_t clock = 0;
};
static std::optional<uint32_t> readU32(std::map<std::string, std::string> const& p_store, uint8_t p_tag) {
	std::map<std::string, std::string>::const_iterator row = p_store.find(authKeyFor(p_tag));
	if (row == p_store.end()) {
		return std::nullopt;
	}
	uint32_t result = 0;
	for (int index = 0; index < 4 && index < (int)row->second.size(); index++) {
		result = (result << 8) | (uint8_t)row->second[index];
	}
	return result;
}
static AuthorityRows readAuthority(std::map<std::string, std::string> const& p_store) {
	std::map<std::string, std::string>::const_iterator clockRow = p_store.find(authKeyFor(5));
	uint64_t clock = clockRow == p_store.end() ? 0 : netphys::keys::parseU64(clockRow->second);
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
// failure (MISSED) -- the harness proving it can see a wrong value, as lease_differential's control does.
static bool g_planted = false;
static int g_caught = 0;

// What a row expects: the Outcome plus the three authority rows. holdsPlayer is read only when holdsPresent.
struct Expectation {
	int outcome = netphys::OUT_COMMITTED;
	bool holdsPresent = false;
	uint32_t holdsPlayer = 0;
	uint32_t owner = 0;
	uint64_t clock = 0;
};

static void expectAuthority(const char* p_what, int p_outcome, AuthorityRows const& p_got, Expectation p_want) {
	bool holdsOk =
	    p_got.holds.has_value() == p_want.holdsPresent && (!p_want.holdsPresent || *p_got.holds == p_want.holdsPlayer);
	uint32_t ownerValue = p_got.owner.value_or(0);
	bool ok = p_outcome == p_want.outcome && holdsOk && ownerValue == p_want.owner && p_got.clock == p_want.clock;
	char gotText[96];
	std::snprintf(gotText,
	              sizeof(gotText),
	              "got %s holds=%lld owner=%u clock=%llu",
	              outcomeName(p_outcome),
	              p_got.holds.has_value() ? (long long)*p_got.holds : -1,
	              ownerValue,
	              (unsigned long long)p_got.clock);
	char wantText[96];
	std::snprintf(wantText,
	              sizeof(wantText),
	              "want %s holds=%lld owner=%u clock=%llu",
	              outcomeName(p_want.outcome),
	              p_want.holdsPresent ? (long long)p_want.holdsPlayer : -1,
	              p_want.owner,
	              (unsigned long long)p_want.clock);
	if (g_planted) {
		std::printf("  %-54s %-44s %-44s %s\n", p_what, gotText, wantText, ok ? "MISSED" : "CAUGHT");
		g_caught += ok ? 0 : 1;
		return;
	}
	std::printf("  %-54s %-44s %-44s %s\n", p_what, gotText, wantText, ok ? "PASS" : "FAIL");
	if (!ok) {
		g_fail++;
	}
}

static void expectTrue(const char* p_what, bool p_ok, const char* p_detail) {
	std::printf("  %-54s %-90s %s\n", p_what, p_detail, p_ok ? "PASS" : "FAIL");
	if (!p_ok) {
		g_fail++;
	}
}

// Drive the real rebacApply over the in-memory Txn to completion. valueOr surfaces an unexpected thrown error
// as OUT_ERR rather than aborting the process, so a row that throws reads as a loud mismatch, not a crash.
static int runRebac(std::map<std::string, std::string>& r_store, MemFaults& r_faults, uint32_t p_player, int p_action) {
	MemTxn txn{ &r_store, {}, &r_faults };
	netphys::CubeAuthority committed;
	return valueOr(netphys::rebacApply(txn, ZONE, GID, p_player, p_action, &committed), (int)netphys::OUT_ERR);
}

int main() {
	std::printf("rebac_differential -- netphys::rebacApply commit-retry idempotency (landed 1021)\n");

	// 1. GRAB on a free cube, no fault: the straight commit path, holds=P, owner=P, clock 0 -> 1.
	{
		std::map<std::string, std::string> store;
		MemFaults faults;
		int outcome = runRebac(store, faults, PLAYER, netphys::ACTION_GRAB);
		expectAuthority("1. GRAB on a free cube commits",
		                outcome,
		                readAuthority(store),
		                Expectation{ netphys::OUT_COMMITTED, true, PLAYER, PLAYER, 1 });
	}

	// 2. GRAB on a cube another player holds: denied, with no write at all.
	{
		std::map<std::string, std::string> store;
		seedU32(store, 9, OTHER_PLAYER); // held by Q
		MemFaults faults;
		int outcome = runRebac(store, faults, PLAYER, netphys::ACTION_GRAB);
		expectAuthority("2. GRAB on a cube held by another: denied",
		                outcome,
		                readAuthority(store),
		                Expectation{ netphys::OUT_DENIED, true, OTHER_PLAYER, 0, 0 });
	}

	// 3. A 1020 at commit is the observed conflict: terminal OUT_CONFLICT, nothing applied.
	{
		std::map<std::string, std::string> store;
		MemFaults faults;
		faults.armed = { CommitFault::CONFLICT };
		int outcome = runRebac(store, faults, PLAYER, netphys::ACTION_GRAB);
		expectAuthority("3. a 1020 at commit is a terminal conflict",
		                outcome,
		                readAuthority(store),
		                Expectation{ netphys::OUT_CONFLICT, false, 0, 0, 0 });
		expectTrue("3. the armed 1020 was consumed", faults.armed.empty(), "the fault reached the Txn");
	}

	// 4. A 1007 did NOT land: onError replays the attempt from a fresh read, which commits once -- clock +1.
	{
		std::map<std::string, std::string> store;
		MemFaults faults;
		faults.armed = { CommitFault::TRANSACTION_TOO_OLD };
		int outcome = runRebac(store, faults, PLAYER, netphys::ACTION_GRAB);
		expectAuthority("4. a not-landed 1007 replays and commits once",
		                outcome,
		                readAuthority(store),
		                Expectation{ netphys::OUT_COMMITTED, true, PLAYER, PLAYER, 1 });
		expectTrue("4. the armed 1007 was consumed", faults.armed.empty(), "the fault reached the Txn");
	}

	// 5. GRAB whose commit LANDED, then reported 1021. The replay re-reads holds=P (not blocked) and the
	//    correct answer is OUT_COMMITTED at clock c+1 -- the landed write counted once. A blind replay bumps
	//    the clock to c+2.
	{
		std::map<std::string, std::string> store;
		seedClock(store, 5); // c = 5
		MemFaults faults;
		faults.armed = { CommitFault::UNKNOWN_APPLIED };
		int outcome = runRebac(store, faults, PLAYER, netphys::ACTION_GRAB);
		expectAuthority("5. GRAB, landed 1021: no double-bump",
		                outcome,
		                readAuthority(store),
		                Expectation{ netphys::OUT_COMMITTED, true, PLAYER, PLAYER, 6 });
		expectTrue("5. the armed 1021 was consumed", faults.armed.empty(), "the fault reached the Txn");
	}

	// 6. RELEASE whose commit LANDED, then reported 1021. The hold is already cleared durably, so the correct
	//    answer is OUT_COMMITTED (the release happened), holds cleared, clock c+1. A blind replay re-reads the
	//    now-empty hold and returns OUT_DENIED -- the release reported as a failure though it committed.
	{
		std::map<std::string, std::string> store;
		seedU32(store, 9, PLAYER); // P holds
		seedU32(store, 4, PLAYER); // and controls
		seedClock(store, 5); // c = 5
		MemFaults faults;
		faults.armed = { CommitFault::UNKNOWN_APPLIED };
		int outcome = runRebac(store, faults, PLAYER, netphys::ACTION_RELEASE);
		expectAuthority("6. RELEASE, landed 1021: stays committed",
		                outcome,
		                readAuthority(store),
		                Expectation{ netphys::OUT_COMMITTED, false, 0, 0, 6 });
		expectTrue("6. the armed 1021 was consumed", faults.armed.empty(), "the fault reached the Txn");
	}

	// 7. STATE whose commit LANDED, then reported 1021. STATE leaves holds/owner and bumps the clock, so the
	//    correct answer is OUT_COMMITTED at clock c+1. A blind replay bumps the clock to c+2.
	{
		std::map<std::string, std::string> store;
		seedU32(store, 9, PLAYER); // P holds
		seedU32(store, 4, PLAYER); // and owns, so STATE is allowed
		seedClock(store, 5); // c = 5
		MemFaults faults;
		faults.armed = { CommitFault::UNKNOWN_APPLIED };
		int outcome = runRebac(store, faults, PLAYER, netphys::ACTION_STATE);
		expectAuthority("7. STATE, landed 1021: no double-bump",
		                outcome,
		                readAuthority(store),
		                Expectation{ netphys::OUT_COMMITTED, true, PLAYER, PLAYER, 6 });
		expectTrue("7. the armed 1021 was consumed", faults.armed.empty(), "the fault reached the Txn");
	}

	// 8. STATE whose commit did NOT land, then reported 1021 (UNKNOWN_LOST). The replay re-reads the clock
	//    UNCHANGED (c, not c+1), so the landed-commit resolve must NOT fire -- the attempt re-applies and the
	//    clock reaches c+1. STATE's rebacLanded (controller == player) is its own precondition, so WITHOUT the
	//    clock guard the resolve would fire on the unchanged clock and silently drop the write at clock c.
	{
		std::map<std::string, std::string> store;
		seedU32(store, 9, PLAYER); // P holds
		seedU32(store, 4, PLAYER); // and owns, so STATE is allowed
		seedClock(store, 5); // c = 5
		MemFaults faults;
		faults.armed = { CommitFault::UNKNOWN_LOST };
		int outcome = runRebac(store, faults, PLAYER, netphys::ACTION_STATE);
		expectAuthority("8. STATE, not-landed 1021: re-applies to c+1 (clock guard)",
		                outcome,
		                readAuthority(store),
		                Expectation{ netphys::OUT_COMMITTED, true, PLAYER, PLAYER, 6 });
		expectTrue("8. the armed 1021 was consumed", faults.armed.empty(), "the fault reached the Txn");
	}

	// 9. TAKE that P already controls, whose commit did NOT land (1021 UNKNOWN_LOST). As with STATE, TAKE's
	//    rebacLanded (controller == player) already holds, so only the clock guard keeps the resolve from
	//    firing on the unchanged clock: the attempt re-applies and reaches c+1.
	{
		std::map<std::string, std::string> store;
		seedU32(store, 9, PLAYER); // P holds
		seedU32(store, 4, PLAYER); // and already controls
		seedClock(store, 5); // c = 5
		MemFaults faults;
		faults.armed = { CommitFault::UNKNOWN_LOST };
		int outcome = runRebac(store, faults, PLAYER, netphys::ACTION_TAKE);
		expectAuthority("9. TAKE, not-landed 1021: re-applies to c+1 (clock guard)",
		                outcome,
		                readAuthority(store),
		                Expectation{ netphys::OUT_COMMITTED, true, PLAYER, PLAYER, 6 });
		expectTrue("9. the armed 1021 was consumed", faults.armed.empty(), "the fault reached the Txn");
	}

	// 10. PLANTED CONTROL. A known-correct GRAB (free cube, no fault) commits clock c -> c+1 = 6. We assert the
	//    off-by-one c+2 = 7 the bug produces. The harness MUST catch this mismatch (CAUGHT); a harness that
	//    reported MISSED could not tell the correct clock from the double-bumped one, so rows 5 and 7 would
	//    prove nothing.
	{
		std::map<std::string, std::string> store;
		seedClock(store, 5); // c = 5, so the correct post-GRAB clock is 6
		MemFaults faults;
		int outcome = runRebac(store, faults, PLAYER, netphys::ACTION_GRAB);
		g_planted = true;
		expectAuthority("10. PLANTED: wrong clock c+2 must be caught",
		                outcome,
		                readAuthority(store),
		                Expectation{ netphys::OUT_COMMITTED, true, PLAYER, PLAYER, 7 });
		g_planted = false;
		expectTrue("10. the planted wrong value was caught", g_caught == 1, "the clock comparison can see it");
	}

	// 11. An out-of-range action (5, outside GRAB/TAKE/STATE/RELEASE) is rejected before any read or write.
	//    Seeded with a held cube and the landed-1021 fault armed: the guard returns OUT_DENIED ahead of the
	//    commit path, so the fault never fires and the rows are untouched. Without the guard, action 5 runs
	//    the RELEASE branch, commits, and -- its rebacLanded being false for an unknown code -- cannot resolve
	//    its own landed 1021, re-opening the double-apply this gate exists to catch.
	{
		std::map<std::string, std::string> store;
		seedU32(store, 9, PLAYER); // P holds
		seedU32(store, 4, PLAYER); // P controls
		seedClock(store, 5);
		MemFaults faults;
		faults.armed = { CommitFault::UNKNOWN_APPLIED };
		int outcome = runRebac(store, faults, PLAYER, 5);
		expectAuthority("11. an out-of-range action is denied, nothing written",
		                outcome,
		                readAuthority(store),
		                Expectation{ netphys::OUT_DENIED, true, PLAYER, PLAYER, 5 });
		expectTrue("11. the armed 1021 never fired (no commit attempted)",
		           !faults.armed.empty(),
		           "the guard returned before the commit path");
	}

	std::printf("RESULT: %s\n",
	            g_fail == 0 ? "rebacApply's commit-retry is idempotent on every row"
	                        : "NON-IDEMPOTENT REPLAY FOUND (rebacApply double-applies a landed 1021)");
	return g_fail == 0 ? 0 : 1;
}

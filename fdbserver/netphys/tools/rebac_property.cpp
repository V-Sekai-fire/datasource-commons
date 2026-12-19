/*
 * rebac_property.cpp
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

// rebac_property.cpp -- the PROPERTY-BASED idempotency gate for netphys::rebacApply's commit-retry
// (NetphysCore.h), run over the in-memory Txn with NO FDB and NO flow. It generalizes the example-based
// rebac_differential.cpp: instead of ten hand-picked rows it draws the whole pre-state x action x player x
// commit-fault matrix from the witness-cpp ladder and checks every draw against a model written from the
// hidama authority spec (not from the code), so a wrong constant in the code is a disagreement.
//
// A commit that reports commit_unknown_result (1021) may already have LANDED its writes; the FDB client
// cannot tell, so rebacApply replays such a commit and the replay MUST be idempotent: a landed GRAB/STATE/
// TAKE must not bump the clock a second time, and a landed RELEASE must not read its own cleared hold back
// and report OUT_DENIED. The properties pin exactly that, plus the model-free cores (refusal leaves the
// store byte-identical; the clock bumps at most once; a committed state is the same whether the commit
// landed, was lost, or ran clean) and one falsifiability lane per outcome so a generator that never reached
// a branch cannot pass silently.
//
// Planted builds (see fdbserver/netphys/CMakeLists.txt): rebac_property_plant_noguard drops the clock guard
// from the 1021 resolve, rebac_property_plant_blind disables the resolve entirely (the naive blind retry).
// Each is marked WILL_FAIL; noguard is caught by the full-model and fault-independence properties, blind by
// those plus the clock-bump property.

#define DOCTEST_CONFIG_IMPLEMENT_WITH_MAIN
#define DOCTEST_CONFIG_USE_STD_HEADERS

#include "witness/doctest.h"

#include "fdbserver/netphys/NetphysCore.h"
#include "fdbserver/netphys/NetphysKeys.h"
#include "fdbserver/netphys/tools/MemTxn.h"

#include <cstdint>
#include <functional>
#include <map>
#include <optional>
#include <ostream>
#include <string>

namespace {

// One cube in one zone is enough: the authority rows (holds=tag 9, owner/controls=tag 4, clock=tag 5) all
// key on (zone, gid), so the whole matrix contends on this single cube.
const uint32_t ZONE = 3;
const uint32_t GID = 7;
const uint32_t PLAYER_A = 11;
const uint32_t PLAYER_B = 22;

// A row holder/controller is one of {absent, PLAYER_A, PLAYER_B}, encoded as 0/1/2 so the generator can draw
// it with a plain element generator.
const int SLOT_ABSENT = 0;
const int SLOT_A = 1;
const int SLOT_B = 2;

// A commit fault, encoded so the generator can draw it; 0 is the no-fault (clean commit) path.
const int FAULT_NONE = 0;
const int FAULT_CONFLICT = 1; // 1020, nothing applied, terminal
const int FAULT_TOO_OLD = 2; // 1007, nothing applied, replayed
const int FAULT_UNKNOWN_APPLIED = 3; // 1021, writes applied (landed)
const int FAULT_UNKNOWN_LOST = 4; // 1021, nothing applied (lost)

// The full generated input: the pre-state, the action, the acting player, and the single armed commit fault.
struct Case {
	int action = netphys::ACTION_GRAB;
	uint32_t player = PLAYER_A;
	int holderSlot = SLOT_ABSENT;
	int controllerSlot = SLOT_ABSENT;
	uint64_t clock = 0;
	int fault = FAULT_NONE;
};

const char* actionName(int p_action) {
	switch (p_action) {
	case netphys::ACTION_GRAB:
		return "GRAB";
	case netphys::ACTION_TAKE:
		return "TAKE";
	case netphys::ACTION_STATE:
		return "STATE";
	case netphys::ACTION_RELEASE:
		return "RELEASE";
	default:
		return "?";
	}
}
const char* slotName(int p_slot) {
	switch (p_slot) {
	case SLOT_ABSENT:
		return "absent";
	case SLOT_A:
		return "11";
	default:
		return "22";
	}
}
const char* faultName(int p_fault) {
	switch (p_fault) {
	case FAULT_NONE:
		return "none";
	case FAULT_CONFLICT:
		return "1020";
	case FAULT_TOO_OLD:
		return "1007";
	case FAULT_UNKNOWN_APPLIED:
		return "1021-landed";
	default:
		return "1021-lost";
	}
}

std::ostream& operator<<(std::ostream& p_os, const Case& p_case) {
	p_os << "{action=" << actionName(p_case.action) << " player=" << p_case.player
	     << " holds=" << slotName(p_case.holderSlot) << " owner=" << slotName(p_case.controllerSlot)
	     << " clock=" << p_case.clock << " fault=" << faultName(p_case.fault) << "}";
	return p_os;
}

bool slotPresent(int p_slot) {
	return p_slot != SLOT_ABSENT;
}
uint32_t slotValue(int p_slot) {
	return p_slot == SLOT_B ? PLAYER_B : PLAYER_A;
}
CommitFault faultOf(int p_fault) {
	switch (p_fault) {
	case FAULT_CONFLICT:
		return CommitFault::CONFLICT;
	case FAULT_TOO_OLD:
		return CommitFault::TRANSACTION_TOO_OLD;
	case FAULT_UNKNOWN_APPLIED:
		return CommitFault::UNKNOWN_APPLIED;
	default:
		return CommitFault::UNKNOWN_LOST;
	}
}

// ---- the store seam: seed a fresh pre-state, run the real rebacApply, read the authority rows back -------

std::string authKeyFor(uint8_t p_tag) {
	return netphys::keys::authKey(p_tag, ZONE, GID);
}

std::map<std::string, std::string> seedStore(const Case& p_case) {
	std::map<std::string, std::string> store;
	if (slotPresent(p_case.holderSlot)) {
		store[authKeyFor(9)] = netphys::keys::valueU32(slotValue(p_case.holderSlot));
	}
	if (slotPresent(p_case.controllerSlot)) {
		store[authKeyFor(4)] = netphys::keys::valueU32(slotValue(p_case.controllerSlot));
	}
	store[authKeyFor(5)] = netphys::keys::valueU64(p_case.clock); // always present, so a draw reads a known clock
	return store;
}

// The three authority rows as they stand after a run. An absent holds/owner row is distinguished from a
// present one (a cleared hold is observably different from one still held); an absent clock reads as 0.
struct Rows {
	bool holdsPresent = false;
	uint32_t holder = 0;
	bool ownerPresent = false;
	uint32_t controller = 0;
	uint64_t clock = 0;
};

std::optional<uint32_t> readU32(std::map<std::string, std::string> const& p_store, uint8_t p_tag) {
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

Rows readRows(std::map<std::string, std::string> const& p_store) {
	Rows rows;
	std::optional<uint32_t> holds = readU32(p_store, 9);
	std::optional<uint32_t> owner = readU32(p_store, 4);
	rows.holdsPresent = holds.has_value();
	rows.holder = holds.value_or(0);
	rows.ownerPresent = owner.has_value();
	rows.controller = owner.value_or(0);
	std::map<std::string, std::string>::const_iterator clockRow = p_store.find(authKeyFor(5));
	rows.clock = clockRow == p_store.end() ? 0 : netphys::keys::parseU64(clockRow->second);
	return rows;
}

struct RunResult {
	int outcome = netphys::OUT_ERR;
	Rows rows;
	bool faultArmedEmpty = true; // the armed fault was consumed (i.e. a commit was reached)
};

// Drive the real rebacApply over the in-memory Txn to completion. valueOr surfaces an unexpected thrown
// error as OUT_ERR rather than aborting the process, so a draw that throws reads as a loud mismatch.
RunResult runCase(const Case& p_case) {
	std::map<std::string, std::string> store = seedStore(p_case);
	MemFaults faults;
	if (p_case.fault != FAULT_NONE) {
		faults.armed = { faultOf(p_case.fault) };
	}
	MemTxn txn{ &store, {}, &faults };
	netphys::CubeAuthority committed;
	RunResult result;
	result.outcome =
	    valueOr(netphys::rebacApply(txn, ZONE, GID, p_case.player, p_case.action, &committed), (int)netphys::OUT_ERR);
	result.rows = readRows(store);
	result.faultArmedEmpty = faults.armed.empty();
	return result;
}

// Run and keep the final store itself, for the model-free whole-store comparisons.
std::map<std::string, std::string> runCaseStore(const Case& p_case, int* r_outcome) {
	std::map<std::string, std::string> store = seedStore(p_case);
	MemFaults faults;
	if (p_case.fault != FAULT_NONE) {
		faults.armed = { faultOf(p_case.fault) };
	}
	MemTxn txn{ &store, {}, &faults };
	netphys::CubeAuthority committed;
	*r_outcome =
	    valueOr(netphys::rebacApply(txn, ZONE, GID, p_case.player, p_case.action, &committed), (int)netphys::OUT_ERR);
	return store;
}

// ---- the model: written from the hidama authority spec, independent of NetphysCore.h -------------------

struct Model {
	int outcome = netphys::OUT_COMMITTED;
	Rows rows;
	bool faultArmedEmpty = true;
};

// One clean application decides, then the single armed fault acts only if the decision reached commit.
Model modelOf(const Case& p_case) {
	bool holdsPresent = slotPresent(p_case.holderSlot);
	uint32_t holder = slotValue(p_case.holderSlot);
	bool ownerPresent = slotPresent(p_case.controllerSlot);
	uint32_t controller = slotValue(p_case.controllerSlot);
	uint32_t controllerRead = ownerPresent ? controller : 0; // the code reads 0 for an absent owner row
	bool blocked = holdsPresent && holder != p_case.player;

	Model model;
	// The pre-state is the default final state (unchanged); a committing decision overwrites it below.
	model.rows.holdsPresent = holdsPresent;
	model.rows.holder = holder;
	model.rows.ownerPresent = ownerPresent;
	model.rows.controller = controller;
	model.rows.clock = p_case.clock;

	// An out-of-range action is rejected before any read or write (NetphysCore.h guards it ahead of the
	// retry loop): DENIED, the pre-state stands, and the armed fault never reaches a commit.
	if (p_case.action < netphys::ACTION_GRAB || p_case.action > netphys::ACTION_RELEASE) {
		model.outcome = netphys::OUT_DENIED;
		model.faultArmedEmpty = p_case.fault == FAULT_NONE;
		return model;
	}

	bool committing = false;
	switch (p_case.action) {
	case netphys::ACTION_GRAB:
	case netphys::ACTION_TAKE:
		committing = !blocked;
		break;
	case netphys::ACTION_STATE:
		committing = controllerRead == p_case.player;
		break;
	default: // RELEASE
		committing = holdsPresent && holder == p_case.player;
		break;
	}

	if (!committing) {
		model.outcome = netphys::OUT_DENIED;
		model.faultArmedEmpty = p_case.fault == FAULT_NONE; // the fault never reached a commit
		return model;
	}

	// The decision reached commit, so the armed fault is consumed whatever it is.
	model.faultArmedEmpty = true;
	if (p_case.fault == FAULT_CONFLICT) {
		model.outcome = netphys::OUT_CONFLICT; // 1020 is terminal; nothing is applied, the pre-state stands
		return model;
	}

	// none / 1007 / 1021-landed / 1021-lost all commit exactly once: the writes of this action, at clock c+1.
	model.outcome = netphys::OUT_COMMITTED;
	switch (p_case.action) {
	case netphys::ACTION_GRAB:
		model.rows.holdsPresent = true;
		model.rows.holder = p_case.player;
		model.rows.ownerPresent = true;
		model.rows.controller = p_case.player;
		break;
	case netphys::ACTION_TAKE:
		model.rows.ownerPresent = true;
		model.rows.controller = p_case.player;
		break;
	case netphys::ACTION_STATE:
		break; // holds / owner unchanged
	default: // RELEASE
		model.rows.holdsPresent = false;
		model.rows.ownerPresent = false;
		model.rows.controller = 0;
		break;
	}
	model.rows.clock = p_case.clock + 1;
	return model;
}

bool rowsEqual(const Rows& p_a, const Rows& p_b) {
	if (p_a.holdsPresent != p_b.holdsPresent) {
		return false;
	}
	if (p_a.holdsPresent && p_a.holder != p_b.holder) {
		return false;
	}
	if (p_a.ownerPresent != p_b.ownerPresent) {
		return false;
	}
	if (p_a.ownerPresent && p_a.controller != p_b.controller) {
		return false;
	}
	return p_a.clock == p_b.clock;
}

// ---- generators (sized from the ladder's fin_bound for the clock) --------------------------------------

Case drawFull(witness::RNG& p_rng, const witness::Level& p_level) {
	Case drawn;
	drawn.action = p_rng.int_range(0, 4); // 0..3 are the defined actions; 4 probes the out-of-range reject
	drawn.player = p_rng.int_range(0, 1) == 0 ? PLAYER_A : PLAYER_B;
	drawn.holderSlot = p_rng.int_range(0, 2);
	drawn.controllerSlot = p_rng.int_range(0, 2);
	drawn.clock = static_cast<uint64_t>(p_rng.int64_range(0, p_level.fin_bound));
	drawn.fault = p_rng.int_range(0, 4);
	return drawn;
}

witness::Shrinker<Case> noShrink() {
	return &witness::no_shrink<Case>;
}
std::function<void(std::ostream&, const Case&)> casePrinter() {
	return [](std::ostream& p_os, const Case& p_case) { p_os << p_case; };
}

} // namespace

TEST_CASE("[rebac] full-model equality: observed outcome and authority rows match the spec model") {
	witness::Generator<Case> generator = &drawFull;
	std::function<bool(const Case&)> predicate = [](const Case& p_case) {
		RunResult observed = runCase(p_case);
		Model expected = modelOf(p_case);
		witness::classify(observed.outcome == netphys::OUT_COMMITTED, "COMMITTED");
		witness::classify(observed.outcome == netphys::OUT_DENIED, "DENIED");
		witness::classify(observed.outcome == netphys::OUT_CONFLICT, "CONFLICT");
		witness::classify(p_case.fault == FAULT_UNKNOWN_APPLIED, "1021-landed");
		witness::classify(p_case.fault == FAULT_UNKNOWN_LOST, "1021-lost");
		return observed.outcome == expected.outcome && rowsEqual(observed.rows, expected.rows) &&
		       observed.faultArmedEmpty == expected.faultArmedEmpty;
	};
	witness::Trial trial =
	    witness::resolve<Case>("rebacApply matches the model", generator, predicate, noShrink(), casePrinter());
	INFO(trial.message);
	MESSAGE(trial.message);
	CHECK(trial.outcome != witness::Outcome::FOUND);
}

TEST_CASE("[rebac] the clock bumps at most once: final clock is c or c+1, never c+2 (model-free)") {
	witness::Generator<Case> generator = &drawFull;
	std::function<bool(const Case&)> predicate = [](const Case& p_case) {
		RunResult observed = runCase(p_case);
		return observed.rows.clock == p_case.clock || observed.rows.clock == p_case.clock + 1;
	};
	witness::Trial trial =
	    witness::resolve<Case>("clock bumps at most once", generator, predicate, noShrink(), casePrinter());
	INFO(trial.message);
	MESSAGE(trial.message);
	CHECK(trial.outcome != witness::Outcome::FOUND);
}

TEST_CASE("[rebac] a refusal leaves the store byte-identical (model-free)") {
	witness::Generator<Case> generator = &drawFull;
	std::function<bool(const Case&)> predicate = [](const Case& p_case) {
		std::map<std::string, std::string> before = seedStore(p_case);
		int outcome = netphys::OUT_ERR;
		std::map<std::string, std::string> after = runCaseStore(p_case, &outcome);
		witness::assume(outcome == netphys::OUT_DENIED || outcome == netphys::OUT_CONFLICT);
		return after == before; // whole map, the stand-in tag 2 included
	};
	witness::Trial trial =
	    witness::resolve<Case>("a refusal writes nothing", generator, predicate, noShrink(), casePrinter());
	INFO(trial.message);
	MESSAGE(trial.message);
	CHECK(trial.outcome != witness::Outcome::FOUND);
}

TEST_CASE(
    "[rebac] fault-independence: a committed state is the same whether the commit landed, was lost, or ran clean") {
	witness::Generator<Case> generator = &drawFull;
	std::function<bool(const Case&)> predicate = [](const Case& p_case) {
		Case clean = p_case;
		clean.fault = FAULT_NONE;
		int cleanOutcome = netphys::OUT_ERR;
		std::map<std::string, std::string> cleanStore = runCaseStore(clean, &cleanOutcome);
		witness::assume(cleanOutcome == netphys::OUT_COMMITTED); // only the committing decisions are in scope
		int faults[3] = { FAULT_UNKNOWN_APPLIED, FAULT_UNKNOWN_LOST, FAULT_TOO_OLD };
		for (int index = 0; index < 3; index++) {
			Case variant = p_case;
			variant.fault = faults[index];
			int variantOutcome = netphys::OUT_ERR;
			std::map<std::string, std::string> variantStore = runCaseStore(variant, &variantOutcome);
			if (variantOutcome != netphys::OUT_COMMITTED || variantStore != cleanStore) {
				return false;
			}
		}
		return true;
	};
	witness::Trial trial = witness::resolve<Case>(
	    "the committed state is fault-independent", generator, predicate, noShrink(), casePrinter());
	INFO(trial.message);
	MESSAGE(trial.message);
	CHECK(trial.outcome != witness::Outcome::FOUND);
}

// ---- falsifiability lanes: each MUST be FOUND, proving the generator reaches the branch it names --------

TEST_CASE("[rebac] falsifiability: a landed-1021 RELEASE does return COMMITTED (not DENIED)") {
	witness::Generator<Case> generator = [](witness::RNG& p_rng, const witness::Level& p_level) -> Case {
		Case drawn;
		drawn.action = netphys::ACTION_RELEASE;
		drawn.player = p_rng.int_range(0, 1) == 0 ? PLAYER_A : PLAYER_B;
		drawn.holderSlot = drawn.player == PLAYER_A ? SLOT_A : SLOT_B; // P holds, so the release is allowed
		drawn.controllerSlot = drawn.holderSlot; // P also controls
		drawn.clock = static_cast<uint64_t>(p_rng.int64_range(0, p_level.fin_bound));
		drawn.fault = FAULT_UNKNOWN_APPLIED;
		return drawn;
	};
	std::function<bool(const Case&)> predicate = [](const Case& p_case) {
		RunResult observed = runCase(p_case);
		return observed.outcome != netphys::OUT_COMMITTED; // claim it is never COMMITTED -- must be falsified
	};
	witness::Trial trial =
	    witness::resolve<Case>("landed RELEASE never commits", generator, predicate, noShrink(), casePrinter());
	INFO(trial.message);
	MESSAGE(trial.message);
	CHECK(trial.outcome == witness::Outcome::FOUND);
}

TEST_CASE("[rebac] falsifiability: a not-landed-1021 STATE/TAKE with controller==P does reach clock c+1") {
	// The lane the no-guard plant depends on: rebacLanded is already true in the pre-state, so only the clock
	// guard keeps the resolve from firing on the unchanged clock and dropping the write at clock c.
	witness::Generator<Case> generator = [](witness::RNG& p_rng, const witness::Level& p_level) -> Case {
		Case drawn;
		drawn.action = p_rng.int_range(0, 1) == 0 ? netphys::ACTION_STATE : netphys::ACTION_TAKE;
		drawn.player = p_rng.int_range(0, 1) == 0 ? PLAYER_A : PLAYER_B;
		drawn.holderSlot = SLOT_ABSENT; // nothing blocks a TAKE; STATE ignores the hold
		drawn.controllerSlot = drawn.player == PLAYER_A ? SLOT_A : SLOT_B; // P already controls
		drawn.clock = static_cast<uint64_t>(p_rng.int64_range(0, p_level.fin_bound));
		drawn.fault = FAULT_UNKNOWN_LOST;
		return drawn;
	};
	std::function<bool(const Case&)> predicate = [](const Case& p_case) {
		RunResult observed = runCase(p_case);
		return observed.rows.clock != p_case.clock + 1; // claim it never reaches c+1 -- must be falsified
	};
	witness::Trial trial =
	    witness::resolve<Case>("lost STATE/TAKE never reaches c+1", generator, predicate, noShrink(), casePrinter());
	INFO(trial.message);
	MESSAGE(trial.message);
	CHECK(trial.outcome == witness::Outcome::FOUND);
}

TEST_CASE("[rebac] falsifiability: a GRAB on a cube held by another does return DENIED") {
	witness::Generator<Case> generator = [](witness::RNG& p_rng, const witness::Level& p_level) -> Case {
		Case drawn;
		drawn.action = netphys::ACTION_GRAB;
		drawn.player = p_rng.int_range(0, 1) == 0 ? PLAYER_A : PLAYER_B;
		drawn.holderSlot = drawn.player == PLAYER_A ? SLOT_B : SLOT_A; // held by the other player
		drawn.controllerSlot = drawn.holderSlot;
		drawn.clock = static_cast<uint64_t>(p_rng.int64_range(0, p_level.fin_bound));
		drawn.fault = FAULT_NONE;
		return drawn;
	};
	std::function<bool(const Case&)> predicate = [](const Case& p_case) {
		RunResult observed = runCase(p_case);
		return observed.outcome != netphys::OUT_DENIED; // claim it is never DENIED -- must be falsified
	};
	witness::Trial trial =
	    witness::resolve<Case>("a blocked GRAB never denies", generator, predicate, noShrink(), casePrinter());
	INFO(trial.message);
	MESSAGE(trial.message);
	CHECK(trial.outcome == witness::Outcome::FOUND);
}

TEST_CASE("[rebac] falsifiability: a 1020 at commit does surface as CONFLICT") {
	witness::Generator<Case> generator = [](witness::RNG& p_rng, const witness::Level& p_level) -> Case {
		Case drawn;
		drawn.action = netphys::ACTION_GRAB;
		drawn.player = p_rng.int_range(0, 1) == 0 ? PLAYER_A : PLAYER_B;
		drawn.holderSlot = SLOT_ABSENT; // a free cube, so GRAB reaches commit
		drawn.controllerSlot = SLOT_ABSENT;
		drawn.clock = static_cast<uint64_t>(p_rng.int64_range(0, p_level.fin_bound));
		drawn.fault = FAULT_CONFLICT;
		return drawn;
	};
	std::function<bool(const Case&)> predicate = [](const Case& p_case) {
		RunResult observed = runCase(p_case);
		return observed.outcome != netphys::OUT_CONFLICT; // claim CONFLICT never happens -- must be falsified
	};
	witness::Trial trial =
	    witness::resolve<Case>("a 1020 never conflicts", generator, predicate, noShrink(), casePrinter());
	INFO(trial.message);
	MESSAGE(trial.message);
	CHECK(trial.outcome == witness::Outcome::FOUND);
}

TEST_CASE("[rebac] falsifiability: a landed-1021 GRAB on a free cube commits at exactly clock c+1") {
	witness::Generator<Case> generator = [](witness::RNG& p_rng, const witness::Level& p_level) -> Case {
		Case drawn;
		drawn.action = netphys::ACTION_GRAB;
		drawn.player = p_rng.int_range(0, 1) == 0 ? PLAYER_A : PLAYER_B;
		drawn.holderSlot = SLOT_ABSENT;
		drawn.controllerSlot = SLOT_ABSENT;
		drawn.clock = static_cast<uint64_t>(p_rng.int64_range(0, p_level.fin_bound));
		drawn.fault = FAULT_UNKNOWN_APPLIED;
		return drawn;
	};
	std::function<bool(const Case&)> predicate = [](const Case& p_case) {
		RunResult observed = runCase(p_case);
		// Claim the landed GRAB does NOT land at exactly c+1 -- must be falsified (it both commits and is c+1).
		return !(observed.outcome == netphys::OUT_COMMITTED && observed.rows.clock == p_case.clock + 1);
	};
	witness::Trial trial =
	    witness::resolve<Case>("landed GRAB never lands at c+1", generator, predicate, noShrink(), casePrinter());
	INFO(trial.message);
	MESSAGE(trial.message);
	CHECK(trial.outcome == witness::Outcome::FOUND);
}

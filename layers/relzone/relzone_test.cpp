/*
 * relzone_test.cpp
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

// RZ.0 gate: the ported RelZone core (VClock, RelReplica, and the data-driven
// owner-range authority) in isolation, with no FDB and no cluster. A standalone
// main so the gate compiles and runs it in seconds. Every positive check is
// paired, where it can be, with a planted control the same run must still catch:
// a check whose control cannot fail is blind.

#include "relzone.hpp"

#include <cstdio>
#include <vector>

using RelZone::disjoint;
using RelZone::owner_count;
using RelZone::owner_of;
using RelZone::OwnerRange;
using RelZone::RelReplica;
using RelZone::VClock;

static int failures = 0;

static void checkOwnerOf(const std::vector<OwnerRange>& ranges, uint32_t key, uint32_t expectedOwner, bool& allRight);

static void check(bool condition, const char* label) {
	if (condition) {
		std::printf("  ok   %s\n", label);
	} else {
		std::printf("  FAIL %s\n", label);
		failures += 1;
	}
}

static VClock clock_of(std::vector<uint64_t> slots) {
	VClock made;
	made.ticks = slots;
	return made;
}

static void test_vclock() {
	std::printf("VClock\n");

	// tick advances only the caller's own slot.
	VClock base(3);
	VClock bumped = base.tick(1);
	check(bumped.ticks[0] == 0 && bumped.ticks[1] == 1 && bumped.ticks[2] == 0, "tick bumps only self slot");

	// merge is the componentwise maximum.
	VClock merged = VClock::merge(clock_of({ 3, 1, 0 }), clock_of({ 2, 4, 0 }));
	check(merged.ticks[0] == 3 && merged.ticks[1] == 4 && merged.ticks[2] == 0, "merge takes componentwise max");

	// le / lt on a true causal chain.
	VClock earlier = clock_of({ 1, 2, 0 });
	VClock later = clock_of({ 1, 3, 0 });
	check(VClock::le(earlier, later), "le holds along a causal chain");
	check(VClock::lt(earlier, later), "lt strict along a causal chain");
	check(!VClock::lt(later, earlier), "lt is not symmetric");
	// Control: equal clocks are <= but never <.
	check(VClock::le(earlier, earlier), "le reflexive");
	check(!VClock::lt(earlier, earlier), "lt irreflexive (control: equal is not strict-less)");

	// concurrent: each leads on a different slot, neither precedes the other.
	VClock crossA = clock_of({ 2, 1, 0 });
	VClock crossB = clock_of({ 1, 2, 0 });
	check(VClock::concurrent(crossA, crossB), "concurrent when each leads a different slot");
	// Control: a causally ordered pair must NOT be reported concurrent.
	check(!VClock::concurrent(earlier, later), "control: ordered pair is not concurrent");

	// Unequal-length clocks compare as if zero-padded (a late-joining node's slot).
	check(VClock::lt(clock_of({ 1, 1 }), clock_of({ 1, 1, 1 })), "shorter clock < clock that leads on a new slot");
}

static void test_rel_replica_stale() {
	std::printf("RelReplica::stale\n");
	const std::size_t author = 1;

	RelReplica ghost;
	ghost.author_zone = 1;
	ghost.sent_at = clock_of({ 0, 5, 0 });

	// Local has moved past what the author sent on the author's slot -> stale.
	check(ghost.stale(clock_of({ 0, 7, 0 }), author), "stale when local leads the author slot");
	// Control: at the sent value (or behind it) the ghost is fresh, not stale.
	check(!ghost.stale(clock_of({ 0, 5, 0 }), author), "control: fresh when local equals the sent slot");
	check(!ghost.stale(clock_of({ 9, 4, 9 }), author), "control: a lead on other slots does not make it stale");
}

static void test_owner_ranges() {
	std::printf("OwnerRange authority (key-range ownership)\n");

	// A clean partition of [0, 299] into three copies.
	std::vector<OwnerRange> good;
	good.push_back(OwnerRange{ 0, 0, 99 });
	good.push_back(OwnerRange{ 1, 100, 199 });
	good.push_back(OwnerRange{ 2, 200, 299 });

	check(disjoint(good), "disjoint partition reports disjoint");

	bool single_valued = true;
	bool boundaries_right = true;
	for (uint32_t key = 0; key <= 299; ++key) {
		if (owner_count(good, key) != 1) {
			single_valued = false;
		}
	}
	checkOwnerOf(good, 50, 0, boundaries_right);
	checkOwnerOf(good, 150, 1, boundaries_right);
	checkOwnerOf(good, 299, 2, boundaries_right);
	check(single_valued, "every key in the partition has exactly one owner");
	check(boundaries_right, "owner_of returns the range whose interval contains the key");

	// A key outside every range has no owner (no silent clamp to a last zone).
	check(!owner_of(good, 500).has_value, "a key past all ranges has no owner");

	// Planted control: overlapping boundaries. The authority invariant is broken,
	// and the detectors must say so in this same run; if disjoint() returned true
	// here, the gate would be blind to a double-owned key.
	std::vector<OwnerRange> overlap;
	overlap.push_back(OwnerRange{ 0, 0, 150 });
	overlap.push_back(OwnerRange{ 1, 100, 299 });
	check(!disjoint(overlap), "control: overlapping boundaries report NOT disjoint");
	check(owner_count(overlap, 120) == 2, "control: a key in the overlap is owned by two ranges");
}

// Helper kept out of line so the owner_of boundary check reads as one assertion.
static void checkOwnerOf(const std::vector<OwnerRange>& ranges, uint32_t key, uint32_t expectedOwner, bool& allRight) {
	RelZone::RelOptional<OwnerRange> found = owner_of(ranges, key);
	if (!found.has_value || found.value.owner != expectedOwner) {
		allRight = false;
	}
}

int main() {
	test_vclock();
	test_rel_replica_stale();
	test_owner_ranges();
	if (failures == 0) {
		std::printf("RELZONE_TEST PASS\n");
		return 0;
	}
	std::printf("RELZONE_TEST FAIL (%d)\n", failures);
	return 1;
}

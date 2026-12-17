/**************************************************************************/
/*  relzone.hpp                                                           */
/**************************************************************************/
/*                         This file is part of:                          */
/*                             GODOT ENGINE                               */
/*                        https://godotengine.org                         */
/**************************************************************************/
/* Copyright (c) 2014-present Godot Engine contributors (see AUTHORS.md). */
/* Copyright (c) 2007-2014 Juan Linietsky, Ariel Manzur.                  */
/*                                                                        */
/* Permission is hereby granted, free of charge, to any person obtaining  */
/* a copy of this software and associated documentation files (the        */
/* "Software"), to deal in the Software without restriction, including    */
/* without limitation the rights to use, copy, modify, merge, publish,    */
/* distribute, sublicense, and/or sell copies of the Software, and to     */
/* permit persons to whom the Software is furnished to do so, subject to  */
/* the following conditions:                                              */
/*                                                                        */
/* The above copyright notice and this permission notice shall be         */
/* included in all copies or substantial portions of the Software.        */
/*                                                                        */
/* THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,        */
/* EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF     */
/* MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. */
/* IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY   */
/* CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT,   */
/* TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE      */
/* SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.                 */
/**************************************************************************/

#pragma once

// RelZone: the causal-provenance core of "no ego, no god" authority, ported
// for the datasource-foundationdb-layers FDB layers from
// interactor-fabric-zone-guest/src/zone/relativistic_zone.h (itself a C++
// translation of PredictiveBVH.Relativistic.NoGod, Lean 4).
//
// Two deliberate departures from the source (see the repository plan):
//   - off LocalVector: this build has no Godot runtime, so containers are
//     std::vector and the optional is the source's own RelOptional.
//   - off compile-time VClock<N>: the process count is a runtime argument
//     (--nproc), so the vector clock is runtime-sized.
//
// What is NOT ported: the source's ZoneRange / geometric_authority /
// geometric_interest / NodeView gossip machinery. Authority here is the more
// primitive thing an instanced copy already has — ownership of a contiguous
// key range of the shared Morton-prefixed keyspace, whose boundaries are FDB
// data, not a fixed geometric function. OwnerRange / owner_of / disjoint below
// are the pure predicates over that boundary set; everything spatial is a
// range read on Morton-prefixed keys. VClock and RelReplica remain because
// causal provenance is orthogonal to how ownership is cut. HLC is not ported:
// it existed in the source only as the single-node (VClock<1>) special case, so
// with a runtime VClock it is a redundant second clock type — one node's own
// VClock slot is the monotone stamp it would have provided.

#include <algorithm>
#include <cstdint>
#include <vector>

namespace RelZone {

// ---------------------------------------------------------------------------
// RelOptional<Type>: the source's own optional, kept so owner_of has the same
// shape as the geometric_authority it replaces.
// ---------------------------------------------------------------------------

template <typename Type>
struct RelOptional {
	bool has_value = false;
	Type value{};

	static RelOptional<Type> none() { return {}; }
	static RelOptional<Type> some(const Type& given) {
		RelOptional<Type> made;
		made.has_value = true;
		made.value = given;
		return made;
	}

	const Type& operator*() const { return value; }
	Type& operator*() { return value; }
	explicit operator bool() const { return has_value; }
};

// ---------------------------------------------------------------------------
// VClock: causal vector clock, runtime-sized. Each node increments its own
// slot; merge takes the componentwise maximum. Clocks of unequal length are
// compared as if the shorter were zero-padded, so a clock that has never heard
// of a late-joining node still orders correctly against one that has.
// Mirrors Lean: structure VClock (n : Nat) where ticks : Fin n -> Nat.
// ---------------------------------------------------------------------------

struct VClock {
	std::vector<uint64_t> ticks;

	VClock() = default;
	explicit VClock(std::size_t node_count) : ticks(node_count, 0) {}

	VClock tick(std::size_t self) const {
		VClock result = *this;
		if (self >= result.ticks.size()) {
			result.ticks.resize(self + 1, 0);
		}
		result.ticks[self] += 1;
		return result;
	}

	static VClock merge(const VClock& first, const VClock& second) {
		std::size_t width = std::max(first.ticks.size(), second.ticks.size());
		VClock result(width);
		for (std::size_t slot = 0; slot < width; ++slot) {
			uint64_t left = slot < first.ticks.size() ? first.ticks[slot] : 0;
			uint64_t right = slot < second.ticks.size() ? second.ticks[slot] : 0;
			result.ticks[slot] = std::max(left, right);
		}
		return result;
	}

	// first <= second iff every slot of first is <= the matching slot of second.
	static bool le(const VClock& first, const VClock& second) {
		std::size_t width = std::max(first.ticks.size(), second.ticks.size());
		for (std::size_t slot = 0; slot < width; ++slot) {
			uint64_t left = slot < first.ticks.size() ? first.ticks[slot] : 0;
			uint64_t right = slot < second.ticks.size() ? second.ticks[slot] : 0;
			if (left > right) {
				return false;
			}
		}
		return true;
	}

	// Strict causality: first < second iff first <= second and some slot is less.
	static bool lt(const VClock& first, const VClock& second) {
		if (!le(first, second)) {
			return false;
		}
		std::size_t width = std::max(first.ticks.size(), second.ticks.size());
		for (std::size_t slot = 0; slot < width; ++slot) {
			uint64_t left = slot < first.ticks.size() ? first.ticks[slot] : 0;
			uint64_t right = slot < second.ticks.size() ? second.ticks[slot] : 0;
			if (left < right) {
				return true;
			}
		}
		return false;
	}

	// Neither clock causally precedes the other: the two are freely reorderable.
	static bool concurrent(const VClock& first, const VClock& second) {
		return !lt(first, second) && !lt(second, first);
	}

	bool operator==(const VClock& other) const { return ticks == other.ticks; }
	bool operator!=(const VClock& other) const { return ticks != other.ticks; }
};

// ---------------------------------------------------------------------------
// OwnerRange / owner_of / disjoint: authority as data, not geometry.
//
// A copy owns a contiguous [lo, hi] interval of the Morton-prefixed keyspace.
// The boundary set is read from FDB; because keys carry the Morton code, owning
// an interval is owning a spatial region, and because boundaries are data the
// cut can move without code (entity handoff and zone rebalance are the same
// key-owner change). These predicates replace the source's geometric_authority
// and DisjointRanges, which hardcoded a fixed partition.
// ---------------------------------------------------------------------------

struct OwnerRange {
	uint32_t owner = 0;
	uint32_t lo = 0;
	uint32_t hi = 0;

	bool contains(uint32_t key) const { return lo <= key && key <= hi; }
};

// The range that owns key, or none. Single-valued exactly when the boundary set
// is disjoint (see disjoint); the caller gates on that.
inline RelOptional<OwnerRange> owner_of(const std::vector<OwnerRange>& ranges, uint32_t key) {
	for (std::size_t index = 0; index < ranges.size(); ++index) {
		if (ranges[index].contains(key)) {
			return RelOptional<OwnerRange>::some(ranges[index]);
		}
	}
	return RelOptional<OwnerRange>::none();
}

// How many ranges own key. The authority invariant is that this is never > 1.
inline std::size_t owner_count(const std::vector<OwnerRange>& ranges, uint32_t key) {
	std::size_t found = 0;
	for (std::size_t index = 0; index < ranges.size(); ++index) {
		if (ranges[index].contains(key)) {
			found += 1;
		}
	}
	return found;
}

// DisjointRanges invariant: no key is owned by two ranges.
inline bool disjoint(const std::vector<OwnerRange>& ranges) {
	for (std::size_t first = 0; first < ranges.size(); ++first) {
		for (std::size_t second = first + 1; second < ranges.size(); ++second) {
			if (ranges[first].lo <= ranges[second].hi && ranges[second].lo <= ranges[first].hi) {
				return false;
			}
		}
	}
	return true;
}

// ---------------------------------------------------------------------------
// RelReplica: a ghost entity carried with its causal provenance. sent_at is the
// author's vector clock at publish; stale() lets a reader judge in its own frame
// whether it has since heard something newer from that author.
// Mirrors Lean: structure RelReplica (n : Nat).
// ---------------------------------------------------------------------------

struct RelReplica {
	uint64_t entity_id = 0;
	uint32_t author_zone = 0;
	uint32_t curve_code = 0;

	int64_t pos_x = 0;
	int64_t pos_y = 0;
	int64_t pos_z = 0;
	int64_t vel_x = 0;
	int64_t vel_y = 0;
	int64_t vel_z = 0;
	int64_t acc_x = 0;
	int64_t acc_y = 0;
	int64_t acc_z = 0;

	VClock sent_at;

	// True once the reader's own clock has advanced past what the author sent for
	// this author's slot — i.e. a newer publish from the author must exist.
	bool stale(const VClock& local_clock, std::size_t author_index) const {
		uint64_t sent = author_index < sent_at.ticks.size() ? sent_at.ticks[author_index] : 0;
		uint64_t local = author_index < local_clock.ticks.size() ? local_clock.ticks[author_index] : 0;
		return sent < local;
	}
};

} // namespace RelZone

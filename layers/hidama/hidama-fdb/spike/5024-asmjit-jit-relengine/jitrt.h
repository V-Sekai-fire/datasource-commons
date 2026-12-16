// SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>
// SPDX-License-Identifier: MIT
//
// jitrt.h — the runtime that the emitted machine code calls into. Everything the JIT does NOT
// open-code lives here as ordinary C functions, reached through a fixed function-pointer table at
// the head of JitCtx (the emitted code does `call [ctx + 8*index]`, never an absolute address, so
// the code bytes carry no load-time or ASLR-dependent value). The one algorithmic primitive kept
// from the generic engine is binary-fact resolution (rt_edb): facts stay data in the ordered store
// and are read at runtime, exactly as the interpreter reads them — so the JIT's fact reads are
// identical and the deterministic step meter cross-checks the two paths.
//
// Values are interned to dense int64 ids: -1 means "unbound" for a pattern slot or a binding, so
// unification in the emitted code is a plain integer compare. The id dictionary is internal; results
// are materialised back to strings for the differential check. The store, the FDB tuple key
// encoding, strinc, decodeTrailingElement and the ext_of rule (extensionOf) are reused verbatim
// from engine.h, so the JIT touches the identical key layout and the identical facts.
#ifndef JITRT_H
#define JITRT_H

#include "engine.h"
#include <cstdint>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

struct JitCtx {
	// --- reached by the emitted code through `call [ctx + 8*idx]` — must stay first ---------
	void* fn[8];

	rel::Store* store = nullptr;        // the ordered keyspace (same shim the interpreter uses)
	std::vector<std::string> predNames; // predId immediate → stored relation name

	// interning dictionary (never iterated → order comes only from insertion, deterministic)
	std::vector<std::string> idToStr;
	std::unordered_map<std::string, int64_t> strToId;

	// the frame stack: a sub-goal's solutions go into a pushed frame; the caller reads it back
	std::vector<std::vector<std::pair<int64_t, int64_t>>> frames;

	int64_t intern(const std::string& s) {
		auto it = strToId.find(s);
		if (it != strToId.end())
			return it->second;
		int64_t id = (int64_t)idToStr.size();
		idToStr.push_back(s);
		strToId.emplace(s, id);
		return id;
	}
	std::string strOf(int64_t id) const { return id < 0 ? std::string() : idToStr[(size_t)id]; }
};

extern "C" {

inline int64_t rt_push_frame(JitCtx* c) {
	c->frames.emplace_back();
	return (int64_t)c->frames.size() - 1;
}
inline void rt_pop_frame(JitCtx* c) { c->frames.pop_back(); }
inline int64_t rt_frame_count(JitCtx* c, int64_t f) { return (int64_t)c->frames[(size_t)f].size(); }
inline int64_t rt_frame_a(JitCtx* c, int64_t f, int64_t i) { return c->frames[(size_t)f][(size_t)i].first; }
inline int64_t rt_frame_b(JitCtx* c, int64_t f, int64_t i) { return c->frames[(size_t)f][(size_t)i].second; }
inline void rt_emit(JitCtx* c, int64_t f, int64_t a, int64_t b) {
	c->frames[(size_t)f].push_back({ a, b });
}

// The extensionOf builtin, interned. extensionOf is reused from engine.h so the JIT and the
// interpreter agree on the empty-extension (absent-not-null) case.
inline int64_t rt_ext_of(JitCtx* c, int64_t id) {
	return c->intern(rel::extensionOf(c->strOf(id)));
}

// Binary-fact resolution — the kept primitive. a/b are ids, or -1 for an unbound position. This is
// the exact point / forward-range / reverse-range logic of the generic engine's EDB half (and of
// 5023's aot_edb), reading the same ordered store and touching the same keys, with the same
// Store::meter.factReads accounting — which is how the JIT's fact reads are proven equal.
inline void rt_edb(JitCtx* c, int64_t f, int64_t predId, int64_t a, int64_t b) {
	const std::string& pred = c->predNames[(size_t)predId];
	rel::Store& s = *c->store;
	if (a >= 0 && b >= 0) {
		if (s.get(rel::encodeTuple({ "edb", pred, c->strOf(a), c->strOf(b) })))
			rt_emit(c, f, a, b);
	} else if (a >= 0) {
		std::string pre = rel::encodeTuple({ "edb", pred, c->strOf(a) });
		s.meter.factReads++;
		for (auto const& kv : s.getRange(pre, rel::strinc(pre)))
			rt_emit(c, f, a, c->intern(rel::decodeTrailingElement(kv.key, pre)));
	} else if (b >= 0) {
		std::string pre = rel::encodeTuple({ "edbr", pred, c->strOf(b) });
		s.meter.factReads++;
		for (auto const& kv : s.getRange(pre, rel::strinc(pre)))
			rt_emit(c, f, c->intern(rel::decodeTrailingElement(kv.key, pre)), b);
	}
}

} // extern "C"

inline void jitCtxInstallTable(JitCtx& c) {
	c.fn[0] = (void*)&rt_push_frame;
	c.fn[1] = (void*)&rt_pop_frame;
	c.fn[2] = (void*)&rt_frame_count;
	c.fn[3] = (void*)&rt_frame_a;
	c.fn[4] = (void*)&rt_frame_b;
	c.fn[5] = (void*)&rt_emit;
	c.fn[6] = (void*)&rt_edb;
	c.fn[7] = (void*)&rt_ext_of;
}

// Materialise the result frame to string tuples (ids → strings; -1 → "") for the differential check.
inline std::vector<std::vector<rel::Value>> jitMaterialize(JitCtx& c, int64_t frame) {
	std::vector<std::vector<rel::Value>> out;
	for (auto const& p : c.frames[(size_t)frame])
		out.push_back({ c.strOf(p.first), c.strOf(p.second) });
	return out;
}

#endif

// SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>
// SPDX-License-Identifier: MIT
//
// engine.h — the generic rules-as-data evaluator, ported standalone from
// `V-Sekai-fire/datasource-foundationdb` fdbserver/workloads/RelEngine.{h,cpp}
// (spike/5021-query-surface: recursive, multi-valued, depth+fuel bounded, union of
// rules and facts). The only shims are std::string for Value/Key and an ordered
// in-memory store in place of an FDB Transaction. Every read is key-ordered and every
// iteration is over a vector/ordered map (no hash iteration), so evaluation is
// deterministic and bit-stable — the property the authoritative path needs.
#ifndef AOT_RELENGINE_ENGINE_H
#define AOT_RELENGINE_ENGINE_H

#include <cstdint>
#include <map>
#include <optional>
#include <string>
#include <vector>

namespace rel {

using Value = std::string;

// --- the store: an ordered byte-keyed map standing in for the FDB keyspace ----------
// FDB string-tuple encoding (the engine owns keys; 0x00 escaped as 0x00 0xff), copied
// byte-for-byte from RelEngine.cpp so the on-the-wire key layout is identical.
inline void encodeElement(std::string& out, const std::string& e) {
	out.push_back('\x02');
	for (char c : e) {
		out.push_back(c);
		if (c == 0)
			out.push_back('\xff');
	}
	out.push_back('\x00');
}
inline std::string encodeTuple(std::vector<std::string> const& elements) {
	std::string encoded;
	for (auto const& e : elements)
		encodeElement(encoded, e);
	return encoded;
}
// Decode the one string element that `key` adds after `prefix` (reverses encodeElement).
inline Value decodeTrailingElement(const std::string& key, const std::string& prefix) {
	if (key.size() < prefix.size() + 1 || (uint8_t)key[prefix.size()] != 0x02)
		return Value();
	std::string out;
	for (size_t i = prefix.size() + 1; i < key.size();) {
		uint8_t byte = (uint8_t)key[i];
		if (byte == 0x00) {
			if (i + 1 < key.size() && (uint8_t)key[i + 1] == 0xff) {
				out.push_back('\x00');
				i += 2;
				continue;
			}
			break; // terminator
		}
		out.push_back((char)byte);
		i++;
	}
	return out;
}
// strinc: the smallest key greater than every key with `prefix` (FDB range end).
inline std::string strinc(std::string s) {
	while (!s.empty() && (uint8_t)s.back() == 0xff)
		s.pop_back();
	if (!s.empty())
		s.back() = (char)((uint8_t)s.back() + 1);
	return s;
}

struct KeyValue {
	std::string key;
	std::string value;
};

// The deterministic step meter: the AOT path removes exactly the rule-interpretation
// work (scans + deserializations + generic dispatch); fact reads must stay identical,
// which is how we prove the specialization is correctness-preserving, not lossy.
struct Meter {
	long ruleScans = 0;       // range reads over ("rule", pred, *) — gone in the AOT path
	long ruleDeserializations = 0; // byte-decode of a stored Rule — gone in the AOT path
	long termKindBranches = 0; // generic var/const term dispatch — gone in the AOT path
	long unifyAttempts = 0;    // generic head/body unify steps — inlined in the AOT path
	long factReads = 0;        // store reads for EDB facts — MUST match between paths
	void reset() { *this = Meter(); }
};

struct Store {
	std::map<std::string, std::string> kv; // ordered → key-ordered iteration, no hashing
	Meter meter;

	// A binary EDB fact rel(a,b): the forward key plus a reverse index (Zanzibar-style),
	// both empty-valued, so the relation is enumerable from either bound argument.
	void addFact(const std::string& rel, const std::string& a, const std::string& b) {
		kv[encodeTuple({ "edb", rel, a, b })] = "";
		kv[encodeTuple({ "edbr", rel, b, a })] = "";
	}
	void addRule(const std::string& headPred, int id, const std::string& serialized) {
		char idbuf[8];
		int n = 0;
		int v = id;
		do {
			idbuf[n++] = (char)('0' + v % 10);
			v /= 10;
		} while (v);
		std::string idStr;
		for (int i = n - 1; i >= 0; i--)
			idStr.push_back(idbuf[i]);
		kv[encodeTuple({ "rule", headPred, idStr })] = serialized;
	}
	std::optional<std::string> get(const std::string& key) {
		meter.factReads++;
		auto it = kv.find(key);
		if (it == kv.end())
			return std::nullopt;
		return it->second;
	}
	std::vector<KeyValue> getRange(const std::string& begin, const std::string& end) {
		std::vector<KeyValue> out;
		for (auto it = kv.lower_bound(begin); it != kv.end() && it->first < end; ++it)
			out.push_back({ it->first, it->second });
		return out;
	}
};

// --- rule model + the exact RelEngine.cpp byte serialization -------------------------
struct Term {
	bool isVariable = false;
	int variableIndex = 0;
	Value constant;
};
struct Literal {
	std::string predicate;
	std::vector<Term> arguments;
};
struct Rule {
	Literal head;
	std::vector<Literal> body;
	int variableCount = 0;
};

// Serialize a Rule to the stored byte format:
//   Rule := u8 bodyCount, Literal head, Literal body[]
//   Literal := u8 predLen, pred[], u8 argCount, Term[]
//   Term := u8 kind; 0 => u8 varIndex; 1 => u16 len, bytes[]
inline std::string serializeRule(Rule const& r) {
	std::string o;
	auto u8 = [&](int x) { o.push_back((char)(uint8_t)x); };
	auto lit = [&](Literal const& l) {
		u8((int)l.predicate.size());
		o += l.predicate;
		u8((int)l.arguments.size());
		for (Term const& t : l.arguments) {
			if (t.isVariable) {
				u8(0);
				u8(t.variableIndex);
			} else {
				u8(1);
				int len = (int)t.constant.size();
				u8(len & 0xff);
				u8((len >> 8) & 0xff);
				o += t.constant;
			}
		}
	};
	u8((int)r.body.size());
	lit(r.head);
	for (Literal const& l : r.body)
		lit(l);
	return o;
}

struct ByteReader {
	const uint8_t* p;
	const uint8_t* end;
	bool ok = true;
	uint8_t readByte() {
		if (p >= end) {
			ok = false;
			return 0;
		}
		return *p++;
	}
	uint16_t readUint16() {
		uint16_t lo = readByte(), hi = readByte();
		return (uint16_t)(lo | (hi << 8));
	}
	std::string readBytes(int n) {
		if (p + n > end) {
			ok = false;
			return {};
		}
		std::string s((const char*)p, n);
		p += n;
		return s;
	}
};
inline Term readTerm(ByteReader& r, int& varCount, Meter& m) {
	Term t;
	m.termKindBranches++;
	uint8_t kind = r.readByte();
	if (kind == 0) {
		t.isVariable = true;
		t.variableIndex = r.readByte();
		if (t.variableIndex + 1 > varCount)
			varCount = t.variableIndex + 1;
	} else {
		t.isVariable = false;
		t.constant = r.readBytes(r.readUint16());
	}
	return t;
}
inline Literal readLiteral(ByteReader& r, int& varCount, Meter& m) {
	Literal l;
	int plen = r.readByte();
	l.predicate = r.readBytes(plen);
	int argc = r.readByte();
	for (int i = 0; i < argc && r.ok; i++)
		l.arguments.push_back(readTerm(r, varCount, m));
	return l;
}
inline bool deserializeRule(const std::string& s, Rule& out, Meter& m) {
	m.ruleDeserializations++;
	ByteReader r{ (const uint8_t*)s.data(), (const uint8_t*)s.data() + s.size() };
	int bodyCount = r.readByte();
	out.head = readLiteral(r, out.variableCount, m);
	for (int i = 0; i < bodyCount && r.ok; i++)
		out.body.push_back(readLiteral(r, out.variableCount, m));
	return r.ok;
}

// --- builtins + bindings -------------------------------------------------------------
using Bindings = std::vector<std::optional<Value>>;

inline std::optional<Value> resolveTerm(Term const& t, Bindings const& b) {
	if (!t.isVariable)
		return t.constant;
	if (t.variableIndex < (int)b.size())
		return b[t.variableIndex];
	return std::nullopt;
}
// extensionOf: bytes after the last '.', empty if none. Pure, deterministic.
inline Value extensionOf(const Value& path) {
	int dot = -1;
	for (int i = 0; i < (int)path.size(); i++)
		if (path[i] == '.')
			dot = i;
	if (dot < 0 || dot + 1 >= (int)path.size())
		return Value();
	return path.substr(dot + 1);
}

static const int DEFAULT_DEPTH = 32;

// --- the generic interpreter (top-down, depth+fuel bounded, union of rules+facts) ----
void evaluateGoal(Store& store, const std::string& predicate,
                  std::vector<std::optional<Value>> const& pattern,
                  std::vector<std::vector<Value>>& solutions, int* fuel, int depth);
void continueBody(Store& store, Rule rule, int idx, Bindings bindings,
                  std::vector<std::vector<Value>>& solutions, int* fuel, int depth);

inline void continueBody(Store& store, Rule rule, int idx, Bindings bindings,
                         std::vector<std::vector<Value>>& solutions, int* fuel, int depth) {
	if (*fuel <= 0)
		return;
	if (idx == (int)rule.body.size()) {
		std::vector<Value> solution;
		for (Term const& h : rule.head.arguments) {
			auto r = resolveTerm(h, bindings);
			solution.push_back(r ? *r : Value());
		}
		solutions.push_back(std::move(solution));
		return;
	}
	Literal const& literal = rule.body[idx];
	if (literal.predicate == "ext_of" && literal.arguments.size() == 2) {
		auto path = resolveTerm(literal.arguments[0], bindings);
		if (!path)
			return;
		Value ext = extensionOf(*path);
		Term const& out = literal.arguments[1];
		store.meter.unifyAttempts++;
		if (out.isVariable) {
			auto saved = bindings[out.variableIndex];
			bindings[out.variableIndex] = ext;
			continueBody(store, rule, idx + 1, bindings, solutions, fuel, depth);
			bindings[out.variableIndex] = saved;
		} else if (out.constant == ext) {
			continueBody(store, rule, idx + 1, bindings, solutions, fuel, depth);
		}
		return;
	}
	std::vector<std::optional<Value>> subPattern;
	for (Term const& a : literal.arguments)
		subPattern.push_back(resolveTerm(a, bindings));
	std::vector<std::vector<Value>> subSolutions;
	evaluateGoal(store, literal.predicate, subPattern, subSolutions, fuel, depth - 1);
	for (auto const& sub : subSolutions) {
		if (sub.size() != literal.arguments.size())
			continue;
		Bindings extended = bindings;
		bool unified = true;
		for (int a = 0; a < (int)literal.arguments.size() && unified; a++) {
			Term const& t = literal.arguments[a];
			store.meter.unifyAttempts++;
			if (t.isVariable) {
				if (extended[t.variableIndex] && *extended[t.variableIndex] != sub[a])
					unified = false;
				else
					extended[t.variableIndex] = sub[a];
			} else if (t.constant != sub[a]) {
				unified = false;
			}
		}
		if (unified)
			continueBody(store, rule, idx + 1, extended, solutions, fuel, depth);
	}
}

inline void evaluateGoal(Store& store, const std::string& predicate,
                         std::vector<std::optional<Value>> const& pattern,
                         std::vector<std::vector<Value>>& solutions, int* fuel, int depth) {
	if (*fuel <= 0)
		return;
	--*fuel;
	if (depth > 0) {
		std::string begin = encodeTuple({ "rule", predicate });
		store.meter.ruleScans++;
		auto rules = store.getRange(begin, strinc(begin));
		for (auto const& row : rules) {
			Rule rule;
			if (!deserializeRule(row.value, rule, store.meter))
				continue;
			if (rule.head.arguments.size() != pattern.size())
				continue;
			Bindings bindings(rule.variableCount);
			bool unified = true;
			for (int a = 0; a < (int)pattern.size() && unified; a++) {
				if (!pattern[a])
					continue;
				Term const& h = rule.head.arguments[a];
				store.meter.unifyAttempts++;
				if (h.isVariable) {
					if (bindings[h.variableIndex] && *bindings[h.variableIndex] != *pattern[a])
						unified = false;
					else
						bindings[h.variableIndex] = pattern[a];
				} else if (h.constant != *pattern[a]) {
					unified = false;
				}
			}
			if (unified)
				continueBody(store, rule, 0, bindings, solutions, fuel, depth);
		}
	}
	if (pattern.size() == 2) {
		bool firstBound = pattern[0].has_value();
		bool secondBound = pattern[1].has_value();
		if (firstBound && secondBound) {
			auto point = store.get(encodeTuple({ "edb", predicate, *pattern[0], *pattern[1] }));
			if (point)
				solutions.push_back({ *pattern[0], *pattern[1] });
		} else if (firstBound) {
			std::string prefix = encodeTuple({ "edb", predicate, *pattern[0] });
			store.meter.factReads++;
			for (auto const& f : store.getRange(prefix, strinc(prefix)))
				solutions.push_back({ *pattern[0], decodeTrailingElement(f.key, prefix) });
		} else if (secondBound) {
			std::string prefix = encodeTuple({ "edbr", predicate, *pattern[1] });
			store.meter.factReads++;
			for (auto const& f : store.getRange(prefix, strinc(prefix)))
				solutions.push_back({ decodeTrailingElement(f.key, prefix), *pattern[1] });
		}
	}
}

// Order-preserving set fold ("sets and not bags"; never a hash set → Unseed-stable).
inline std::vector<std::vector<Value>> nub(std::vector<std::vector<Value>> const& raw) {
	std::vector<std::vector<Value>> out;
	for (auto const& c : raw) {
		bool seen = false;
		for (auto const& k : out)
			if (k == c) {
				seen = true;
				break;
			}
		if (!seen)
			out.push_back(c);
	}
	return out;
}

// The public query entry — RelEngine::query, with the de-dup pass.
inline std::vector<std::vector<Value>> query(Store& store, const std::string& predicate,
                                             std::vector<std::optional<Value>> const& pattern,
                                             int fuel = 10000) {
	int fuelRemaining = fuel;
	std::vector<std::vector<Value>> raw;
	evaluateGoal(store, predicate, pattern, raw, &fuelRemaining, DEFAULT_DEPTH);
	return nub(raw);
}

} // namespace rel

#endif

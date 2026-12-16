// SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>
// SPDX-License-Identifier: MIT
//
// jit_rules.h — the fixed rule sets as data: the *input* to the partial evaluator. Transcribed
// 1:1 from spike/5023's specialize.py RULESETS (the same four rule sets, same variable numbering)
// so the asmjit-JIT backend specializes exactly what the clang-LTO AOT backend did. Facts and the
// golden oracle still come from the shared corpus.h; this header carries only rule structure, which
// is all the code generator needs (unification compares + sub-goal dispatch + the recursion shape).
#ifndef JIT_RULES_H
#define JIT_RULES_H

#include <string>
#include <vector>

namespace jit {

struct JTerm {
	bool isVar;
	int var;         // when isVar
	std::string cst; // when !isVar
};
struct JLit {
	std::string pred;
	std::vector<JTerm> args;
};
struct JRule {
	JLit head;
	std::vector<JLit> body;
	int varCount;
};
struct JRuleSet {
	std::string name;
	std::vector<JRule> rules;
};

inline JTerm V(int i) { return JTerm{ true, i, {} }; }
inline JTerm C(const std::string& s) { return JTerm{ false, 0, s }; }
inline JLit L(const std::string& p, std::vector<JTerm> a) { return JLit{ p, std::move(a) }; }

// content_type: ctype(P,T) :- ext_of(P,E), mime(E,T).
// rebac_view:   can_view(S,O) :- viewer(O,S) ; can_view(S,P) :- parent(O,P), can_view(S,P).
// rebac_guest:  member(S,G)  :- member(S,M), subgroup(M,G) ; can_read(S,O) :- member(S,G), grant(G,O).
// reach:        reach(X,Y)   :- edge(X,Y) ; reach(X,Y) :- edge(X,Z), reach(Z,Y).
inline std::vector<JRuleSet> jitRuleSets() {
	return {
		{ "ctype",
		  { { L("ctype", { V(0), V(1) }), { L("ext_of", { V(0), V(2) }), L("mime", { V(2), V(1) }) }, 3 } } },
		{ "rebac_view",
		  { { L("can_view", { V(0), V(1) }), { L("viewer", { V(1), V(0) }) }, 2 },
		    { L("can_view", { V(0), V(1) }), { L("parent", { V(1), V(2) }), L("can_view", { V(0), V(2) }) }, 3 } } },
		{ "rebac_guest",
		  { { L("member", { V(0), V(1) }), { L("member", { V(0), V(2) }), L("subgroup", { V(2), V(1) }) }, 3 },
		    { L("can_read", { V(0), V(1) }), { L("member", { V(0), V(2) }), L("grant", { V(2), V(1) }) }, 3 } } },
		{ "reach",
		  { { L("reach", { V(0), V(1) }), { L("edge", { V(0), V(1) }) }, 2 },
		    { L("reach", { V(0), V(1) }), { L("edge", { V(0), V(2) }), L("reach", { V(2), V(1) }) }, 3 } } },
	};
}

// The IDB predicates of a rule set = the predicates that appear as a rule head (so a sub-goal to
// them dispatches to a specialized function; everything else is a stored binary fact → rt_edb).
inline std::vector<std::string> idbPreds(const JRuleSet& rs) {
	std::vector<std::string> out;
	for (auto const& r : rs.rules) {
		bool seen = false;
		for (auto const& p : out)
			if (p == r.head.pred)
				seen = true;
		if (!seen)
			out.push_back(r.head.pred);
	}
	return out;
}
inline bool isIdb(const JRuleSet& rs, const std::string& pred) {
	for (auto const& p : idbPreds(rs))
		if (p == pred)
			return true;
	return false;
}

// Global predicate-name → id table (deterministic first-appearance order over the rule sets).
// rt_edb maps the baked predId immediate back to the stored relation name; ext_of is a builtin and
// never gets an id. Baking ids (not strings) keeps the emitted machine code independent of any
// runtime value, which is what makes the codegen reproducible.
inline std::vector<std::string> predNameTable() {
	std::vector<std::string> names;
	auto add = [&](const std::string& n) {
		if (n == "ext_of")
			return;
		for (auto const& e : names)
			if (e == n)
				return;
		names.push_back(n);
	};
	for (auto const& rs : jitRuleSets()) {
		for (auto const& r : rs.rules) {
			add(r.head.pred);
			for (auto const& l : r.body)
				add(l.pred);
		}
	}
	return names;
}
inline int predId(const std::string& name) {
	auto names = predNameTable();
	for (int i = 0; i < (int)names.size(); i++)
		if (names[i] == name)
			return i;
	return -1;
}

} // namespace jit

#endif

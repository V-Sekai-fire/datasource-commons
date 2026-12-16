// SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>
// SPDX-License-Identifier: MIT
//
// check.cpp — differential correctness + determinism. For each corpus query it runs the generic
// interpreted engine (rules-as-data) and the AOT-specialized engine and asserts AOT == interpreted
// == the Lean oracle (golden), then asserts both are bit-stable under a double run. Prints the
// deterministic engine-step meters so the specialization's effect is visible. Exit != 0 on any miss.
#include "corpus.h"
#include "generated_aot.h"
#include <cstdio>
#include <algorithm>

using Set = std::vector<std::vector<rel::Value>>;

static Set sorted(Set s) {
	std::sort(s.begin(), s.end());
	return s;
}
static std::string render(const Set& s) {
	std::string o = "{";
	for (size_t i = 0; i < s.size(); i++) {
		o += "(";
		for (size_t j = 0; j < s[i].size(); j++) {
			o += s[i][j];
			if (j + 1 < s[i].size())
				o += ",";
		}
		o += ")";
		if (i + 1 < s.size())
			o += " ";
	}
	return o + "}";
}

int main() {
	auto queries = corpusQueries();
	int failures = 0;
	printf("%-56s %-9s %-9s %-9s | rule-scans deser fact-reads\n", "query", "interp", "aot", "oracle");
	printf("%s\n", std::string(104, '-').c_str());
	for (auto const& q : queries) {
		rel::Store si;
		buildStoreFor(q.ruleset, si);
		Set interp = sorted(rel::query(si, q.predicate, q.pattern, 100000));
		rel::Meter m = si.meter;

		rel::Store sa;
		buildStoreFor(q.ruleset, sa);
		Set aot = sorted(aot_query(q.label, sa));
		rel::Meter ma = sa.meter;

		Set gold = sorted(q.golden);

		// determinism: a second run must be bit-identical (ordered, not merely set-equal).
		rel::Store si2;
		buildStoreFor(q.ruleset, si2);
		bool interpStable = (rel::query(si2, q.predicate, q.pattern, 100000) ==
		                     rel::query(si, q.predicate, q.pattern, 100000));
		rel::Store sa2;
		buildStoreFor(q.ruleset, sa2);
		bool aotStable = (aot_query(q.label, sa2) == aot_query(q.label, sa));

		bool okDiff = (interp == aot);
		bool okOracle = (interp == gold);
		bool ok = okDiff && okOracle && interpStable && aotStable &&
		          ma.ruleScans == 0 && ma.ruleDeserializations == 0; // AOT specialized the rules away
		if (!ok)
			failures++;
		printf("%-56.56s %-9s %-9s %-9s | %6ld %6ld %6ld  %s\n", q.label.c_str(),
		       okDiff ? "ok" : "MISMATCH", okDiff ? "ok" : "MISMATCH", okOracle ? "ok" : "MISMATCH",
		       m.ruleScans, m.ruleDeserializations, m.factReads, ok ? "PASS" : "FAIL");
		if (!ok) {
			printf("    interp=%s\n    aot   =%s\n    oracle=%s\n", render(interp).c_str(),
			       render(aot).c_str(), render(gold).c_str());
			printf("    interpStable=%d aotStable=%d aot.ruleScans=%ld aot.deser=%ld\n", interpStable,
			       aotStable, ma.ruleScans, ma.ruleDeserializations);
		}
	}
	printf("%s\n", std::string(104, '-').c_str());
	printf("%s: %zu queries, %d failures (AOT == interpreted == Lean oracle, both bit-stable)\n",
	       failures ? "FAIL" : "PASS", queries.size(), failures);
	return failures ? 1 : 0;
}

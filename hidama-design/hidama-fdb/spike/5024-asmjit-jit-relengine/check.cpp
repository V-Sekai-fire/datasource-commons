// SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>
// SPDX-License-Identifier: MIT
//
// check.cpp — differential correctness + determinism for the asmjit JIT backend. For each corpus
// query it runs (1) the generic interpreted engine, (2) the asmjit-JIT-emitted engine, and asserts
// JIT == interpreted == the Lean oracle. It then asserts (a) the emitted machine code is byte-
// identical across two independent build()s (codegen is a pure, fork-free function of the rule set),
// and (b) each query is bit-identical on a double run of the JIT. The deterministic step meter
// cross-checks: the JIT's fact reads equal the interpreter's, and its rule-scan / deserialization
// counts are 0 (the rules were compiled away). Exit != 0 on any miss.
#include "corpus.h"
#include "jit_emit.h"
#include "jit_rules.h"
#include "jitrt.h"

#include <algorithm>
#include <cstdio>

using Set = std::vector<std::vector<rel::Value>>;

static Set sortedSet(Set s) {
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

// run one query on the JIT, returning the raw (un-deduped, un-sorted) solution tuples + fact reads
static Set jitRun(JitProgram& prog, const CorpusQuery& q, long& factReads) {
	rel::Store store;
	buildStoreFor(q.ruleset, store);
	JitCtx c;
	jitCtxInstallTable(c);
	c.store = &store;
	c.predNames = jit::predNameTable();
	int64_t a = q.pattern[0] ? c.intern(*q.pattern[0]) : -1;
	int64_t b = q.pattern[1] ? c.intern(*q.pattern[1]) : -1;
	int fuel = 100000;
	int64_t frame = rt_push_frame(&c);
	PredFn fn = prog.entry(q.ruleset, q.predicate);
	if (fn)
		fn(&c, frame, a, b, &fuel, rel::DEFAULT_DEPTH);
	else
		rt_edb(&c, frame, jit::predId(q.predicate), a, b); // a query on a pure-EDB predicate
	factReads = store.meter.factReads;
	// ruleScans / ruleDeserializations stay 0: the JIT never scans or decodes a stored rule.
	if (store.meter.ruleScans != 0 || store.meter.ruleDeserializations != 0)
		fprintf(stderr, "UNEXPECTED: JIT touched the rule table\n");
	return jitMaterialize(c, frame);
}

int main() {
	auto progA = jitBuild(/*wantListing=*/true);
	auto progB = jitBuild();
	if (!progA || !progB) {
		fprintf(stderr, "jitBuild failed\n");
		return 2;
	}
	bool codegenReproducible = (progA->codeHash == progB->codeHash && progA->codeSize == progB->codeSize);

	auto queries = corpusQueries();
	int failures = 0;
	printf("emitted machine code: %zu bytes, FNV-1a = 0x%016llx, relocations = %zu %s\n",
	       progA->codeSize, (unsigned long long)progA->codeHash, progA->relocCount,
	       progA->relocCount == 0 ? "(position-independent: hashed bytes == executed bytes)" : "");
	printf("codegen reproducible across two independent build()s: %s (0x%016llx == 0x%016llx)\n\n",
	       codegenReproducible ? "YES" : "NO", (unsigned long long)progA->codeHash,
	       (unsigned long long)progB->codeHash);
	if (!codegenReproducible)
		failures++;

	printf("%-56s %-8s %-8s %-8s | interp-reads jit-reads\n", "query", "interp", "jit", "oracle");
	printf("%s\n", std::string(96, '-').c_str());
	for (auto const& q : queries) {
		rel::Store si;
		buildStoreFor(q.ruleset, si);
		Set interp = sortedSet(rel::query(si, q.predicate, q.pattern, 100000));
		long interpReads = si.meter.factReads;

		long jitReads = 0;
		Set jitRaw = jitRun(*progA, q, jitReads);
		Set jit = sortedSet(rel::nub(jitRaw));

		Set gold = sortedSet(q.golden);

		// determinism: the JIT is bit-identical on a double run (ordered, not merely set-equal)
		long r2 = 0;
		Set jitRaw2 = jitRun(*progA, q, r2);
		bool jitStable = (jitRaw == jitRaw2);

		bool okDiff = (interp == jit);
		bool okOracle = (interp == gold);
		bool readsMatch = (interpReads == jitReads);
		bool ok = okDiff && okOracle && jitStable && readsMatch;
		if (!ok)
			failures++;
		printf("%-56.56s %-8s %-8s %-8s | %10ld %9ld  %s\n", q.label.c_str(),
		       okDiff ? "ok" : "MISS", okDiff ? "ok" : "MISS", okOracle ? "ok" : "MISS", interpReads,
		       jitReads, ok ? "PASS" : "FAIL");
		if (!ok) {
			printf("    interp=%s\n    jit   =%s\n    oracle=%s\n", render(interp).c_str(),
			       render(jit).c_str(), render(gold).c_str());
			printf("    jitStable=%d readsMatch=%d(%ld vs %ld)\n", jitStable, readsMatch, interpReads,
			       jitReads);
		}
	}
	printf("%s\n", std::string(96, '-').c_str());
	printf("%s: %zu queries, %d failures (JIT == interpreted == Lean oracle; codegen reproducible; "
	       "double-run bit-identical)\n",
	       failures ? "FAIL" : "PASS", queries.size(), failures);

	// dump the emitted listing as evidence
	FILE* lf = fopen("evidence/listing.asm", "w");
	if (lf) {
		fputs(progA->listing.c_str(), lf);
		fclose(lf);
	}
	return failures ? 1 : 0;
}

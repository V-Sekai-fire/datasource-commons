// SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>
// SPDX-License-Identifier: MIT
//
// bench.cpp — wall-clock of three engines on the same corpus: the generic interpreted rules-as-data
// engine, spike-5023's clang-LTO AOT engine, and this spike's asmjit JIT engine. The JIT pays its
// codegen cost once at startup (reported separately, since a JIT emits at run time), after which its
// per-query run-time is measured on the same footing as the other two. A long-running --pid mode
// lets bpftrace sample a real CPU profile of one engine. The deterministic engine-step meter (from
// the interpreter) accompanies the clock as the structural cross-check.
//   Usage: bench <iterations> [engine]      engine ∈ {all,interp,aot,jit}  (default all)
#include "aot5023.h"
#include "corpus.h"
#include "jit_emit.h"
#include "jit_rules.h"
#include "jitrt.h"

#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>

using Clock = std::chrono::steady_clock;
static double ms(Clock::duration d) { return std::chrono::duration<double, std::milli>(d).count(); }

// a JIT run-context bound to one query's store, reused across iterations (dict interned once)
struct JitQuery {
	rel::Store store;
	JitCtx c;
	PredFn fn = nullptr;
	int64_t a = -1, b = -1, pred = -1;
	void init(JitProgram& prog, const CorpusQuery& q) {
		buildStoreFor(q.ruleset, store);
		jitCtxInstallTable(c);
		c.store = &store;
		c.predNames = jit::predNameTable();
		a = q.pattern[0] ? c.intern(*q.pattern[0]) : -1;
		b = q.pattern[1] ? c.intern(*q.pattern[1]) : -1;
		fn = prog.entry(q.ruleset, q.predicate);
		pred = jit::predId(q.predicate);
	}
	size_t run() {
		c.frames.clear();
		int fuel = 100000;
		int64_t f = rt_push_frame(&c);
		if (fn)
			fn(&c, f, a, b, &fuel, rel::DEFAULT_DEPTH);
		else
			rt_edb(&c, f, pred, a, b);
		return c.frames[(size_t)f].size();
	}
};

int main(int argc, char** argv) {
	long iters = argc > 1 ? atol(argv[1]) : 200000;
	const char* only = argc > 2 ? argv[2] : "all";
	bool doI = !strcmp(only, "all") || !strcmp(only, "interp");
	bool doA = !strcmp(only, "all") || !strcmp(only, "aot");
	bool doJ = !strcmp(only, "all") || !strcmp(only, "jit");

	// JIT codegen (emit) cost — measured separately; a JIT pays this once at run time.
	auto c0 = Clock::now();
	auto prog = jitBuild();
	auto c1 = Clock::now();
	if (!prog) {
		fprintf(stderr, "jitBuild failed\n");
		return 2;
	}
	printf("JIT codegen (asmjit emit, all rule sets): %.3f ms for %zu bytes of machine code "
	       "(amortized once; excluded from run-time below)\n",
	       ms(c1 - c0), prog->codeSize);
	printf("iterations per query: %ld   engines: %s\n\n", iters, only);

	auto queries = corpusQueries();
	printf("%-54s %9s %9s %9s %8s %8s | steps/iter\n", "query", "interp", "aot5023", "jit",
	       "j/intp", "j/aot");
	printf("%s\n", std::string(112, '-').c_str());

	double tI = 0, tA = 0, tJ = 0;
	volatile size_t sink = 0;
	std::vector<JitQuery> jq(queries.size());
	for (size_t k = 0; k < queries.size(); k++)
		if (doJ)
			jq[k].init(*prog, queries[k]);

	for (size_t k = 0; k < queries.size(); k++) {
		auto const& q = queries[k];
		rel::Store si;
		buildStoreFor(q.ruleset, si);
		rel::Store sa;
		buildStoreFor(q.ruleset, sa);

		si.meter.reset();
		(void)rel::query(si, q.predicate, q.pattern, 100000);
		long stepsPerIter = si.meter.ruleScans + si.meter.ruleDeserializations +
		                    si.meter.termKindBranches + si.meter.unifyAttempts + si.meter.factReads;

		double di = 0, da = 0, dj = 0;
		if (doI) {
			auto t0 = Clock::now();
			for (long i = 0; i < iters; i++)
				sink += rel::query(si, q.predicate, q.pattern, 100000).size();
			di = ms(Clock::now() - t0);
		}
		if (doA) {
			auto t0 = Clock::now();
			for (long i = 0; i < iters; i++)
				sink += aot_query(q.label, sa).size();
			da = ms(Clock::now() - t0);
		}
		if (doJ) {
			auto t0 = Clock::now();
			for (long i = 0; i < iters; i++)
				sink += jq[k].run();
			dj = ms(Clock::now() - t0);
		}
		tI += di;
		tA += da;
		tJ += dj;
		printf("%-54.54s %9.1f %9.1f %9.1f %7.2fx %7.2fx | %ld\n", q.label.c_str(), di, da, dj,
		       dj > 0 ? di / dj : 0.0, dj > 0 ? da / dj : 0.0, stepsPerIter);
	}
	printf("%s\n", std::string(112, '-').c_str());
	printf("%-54s %9.1f %9.1f %9.1f %7.2fx %7.2fx\n", "TOTAL", tI, tA, tJ, tJ > 0 ? tI / tJ : 0.0,
	       tJ > 0 ? tA / tJ : 0.0);
	printf("(sink=%zu)\n", (size_t)sink);
	return 0;
}

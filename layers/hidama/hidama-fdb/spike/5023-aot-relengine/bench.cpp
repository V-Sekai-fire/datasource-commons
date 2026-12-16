// SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>
// SPDX-License-Identifier: MIT
//
// bench.cpp — wall-clock of the AOT-specialized engine vs the interpreted rules-as-data engine on
// the same corpus. The store is built once per query; each iteration re-runs the query (and the
// interpreter re-scans + re-deserializes the stored rules every time, which is the cost the AOT
// path removes). A deterministic engine-step count accompanies the time so the speedup is readable
// against structural work, not only the clock. Usage: bench <iterations>
#include "corpus.h"
#include "generated_aot.h"
#include <cstdio>
#include <cstdlib>
#include <chrono>

using Clock = std::chrono::steady_clock;
static double ms(Clock::duration d) {
	return std::chrono::duration<double, std::milli>(d).count();
}

int main(int argc, char** argv) {
	long iters = argc > 1 ? atol(argv[1]) : 200000;
	auto queries = corpusQueries();
	printf("iterations per query: %ld\n\n", iters);
	printf("%-56s %10s %10s %8s | engine-steps/iter (interp)\n", "query", "interp ms", "aot ms", "speedup");
	printf("%s\n", std::string(104, '-').c_str());
	double totInterp = 0, totAot = 0;
	volatile size_t sink = 0;
	for (auto const& q : queries) {
		rel::Store si;
		buildStoreFor(q.ruleset, si);
		rel::Store sa;
		buildStoreFor(q.ruleset, sa);

		// one metered interp run → structural steps per iteration
		si.meter.reset();
		(void)rel::query(si, q.predicate, q.pattern, 100000);
		long stepsPerIter = si.meter.ruleScans + si.meter.ruleDeserializations +
		                    si.meter.termKindBranches + si.meter.unifyAttempts + si.meter.factReads;

		auto t0 = Clock::now();
		for (long i = 0; i < iters; i++)
			sink += rel::query(si, q.predicate, q.pattern, 100000).size();
		auto t1 = Clock::now();
		for (long i = 0; i < iters; i++)
			sink += aot_query(q.label, sa).size();
		auto t2 = Clock::now();

		double di = ms(t1 - t0), da = ms(t2 - t1);
		totInterp += di;
		totAot += da;
		printf("%-56.56s %10.1f %10.1f %7.2fx | %ld\n", q.label.c_str(), di, da,
		       da > 0 ? di / da : 0.0, stepsPerIter);
	}
	printf("%s\n", std::string(104, '-').c_str());
	printf("TOTAL %50s %10.1f %10.1f %7.2fx\n", "", totInterp, totAot,
	       totAot > 0 ? totInterp / totAot : 0.0);
	printf("(sink=%zu)\n", (size_t)sink);
	return 0;
}

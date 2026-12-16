/*
 * RFD66606-5004 (U3) — float vs fixed-point determinism under a compiler-flag flip.
 *
 * Same source, compiled twice with different FP codegen flags. The float reduction's result
 * changes (reassociation + FMA contraction + vectorization reorder the roundings); the
 * integer / fixed-point reduction is bit-identical. This is the evidence behind the guest
 * determinism controls in docs/design/stored-procs-under-flow-engine.md: ban floats in guest
 * logic, trap F/D opcodes, pin the AOT toolchain with -ffp-contract=off / no fast-math.
 */
#include <stdio.h>
#include <stdint.h>
#include <string.h>

#define N 100000

int main(void) {
	/* FLOAT: a dot product of two sequences that are not exactly representable in binary64.
	 * Under -ffast-math the compiler may vectorize and reassociate this sum and fuse a*b into
	 * an FMA, all of which change the rounding sequence. */
	double fs = 0.0;
	for (int i = 1; i <= N; i++) {
		double a = (double)i * 0.1;
		double b = 1.0 / (double)i;
		fs += a * b;
	}
	uint64_t fbits;
	memcpy(&fbits, &fs, sizeof fbits);
	printf("float dot = %.17g  bits=%016llx\n", fs, (unsigned long long)fbits);

	/* FIXED-POINT: the same shape done in integer arithmetic (scaled). Integer ops have no
	 * rounding mode and are untouched by FP flags, so this is identical across both builds. */
	int64_t is = 0;
	for (int i = 1; i <= N; i++) {
		int64_t a = (int64_t)i * 100;        /* i * 0.1, scaled by 1000 */
		int64_t b = 1000000 / (int64_t)i;    /* 1/i,     scaled by 1e6  */
		is += a * b;                          /* scaled by 1e9          */
	}
	printf("fixed dot = %lld\n", (long long)is);
	return 0;
}

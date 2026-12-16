/*
 * RFD66606-5015 workload C — VECTOR/MATRIX kernel (LeanSlang-like), dot-heavy reduction.
 *
 * A dense matmul feeding a long reduction. REDUCTIONS ARE THE DETERMINISM HAZARD: floating-point
 * addition is not associative, so a tree/unordered reduction (what -ffast-math or an RVV
 * vfredusum does) gives different bits than a sequential/ordered one (vfredosum / a plain loop).
 *
 * Element type is double by default; -DUSE_F32 builds the float variant (the only width libriscv's
 * RVV actually implements, so it is what an rv64gcv build can even attempt to run).
 */
#include "guest_common.h"
#ifdef USE_F32
typedef float real;
#define RB(x) d2b((double)(x))
#else
typedef double real;
#define RB(x) d2b((double)(x))
#endif
#ifndef N
#define N 48
#endif
#ifndef REPS
#define REPS 40
#endif

static real A[N][N], B[N][N], C[N][N];

void _start(void) {
	/* deterministic fill (integer-seeded, exact small rationals) */
	for (int i = 0; i < N; i++)
		for (int j = 0; j < N; j++) {
			A[i][j] = (real)(((i * 7 + j * 3) % 13) - 6) * (real)0.125;
			B[i][j] = (real)(((i * 5 + j * 11) % 17) - 8) * (real)0.0625;
		}

	real checksum = (real)0.0;
	for (int r = 0; r < REPS; r++) {
		/* matmul C = A*B (inner dot product is the reduction) */
		for (int i = 0; i < N; i++)
			for (int j = 0; j < N; j++) {
				real acc = (real)0.0;
				for (int k = 0; k < N; k++)
					acc += A[i][k] * B[k][j];   /* the FP reduction (ordered here) */
				C[i][j] = acc;
			}
		/* a long flat dot-reduction over the whole result matrix */
		real red = (real)0.0;
		for (int i = 0; i < N; i++)
			for (int j = 0; j < N; j++)
				red += C[i][j] * (real)1.0000001;
		checksum += red;
		/* feed back so the next rep depends on this one */
		for (int i = 0; i < N; i++)
			for (int j = 0; j < N; j++)
				A[i][j] = C[i][j] * (real)0.01 + A[i][j] * (real)0.99;
		if ((r % 8) == 0) ecall_report(RB(checksum));
	}
	ecall_report(RB(checksum));
	ecall_report(RB(C[0][0] + C[N-1][N-1] * (real)1000.0));
	ecall_exit();
	__builtin_unreachable();
}

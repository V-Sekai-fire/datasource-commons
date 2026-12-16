/*
 * RFD66606-5015 — shared guest ABI for the featureset spike.
 *
 * Each guest reports a TRAJECTORY: it calls OP_REPORT(bits) many times (sampled state),
 * then OP_EXIT. The host FNV-1a-hashes the whole stream, so "bit-perfect" means the entire
 * trajectory is identical, not just a final scalar. This is the same ecall shape as 5009.
 */
#ifndef GUEST_COMMON_H
#define GUEST_COMMON_H
typedef unsigned long u64;
enum { OP_REPORT = 1, OP_EXIT = 93 };

static inline void ecall_report(u64 bits) {
	register u64 a0 asm("a0") = bits;
	register u64 a7 asm("a7") = OP_REPORT;
	asm volatile("ecall" : : "r"(a0), "r"(a7) : "memory");
}
static inline void ecall_exit(void) {
	register u64 a7 asm("a7") = OP_EXIT;
	asm volatile("ecall" : : "r"(a7) : "memory");
}
static inline u64 d2b(double d) { u64 b; __builtin_memcpy(&b, &d, 8); return b; }

/* Deterministic sqrt with NO libm and NO fsqrt dependence in the C source: Newton-Raphson on
 * the reciprocal square root, fixed iteration count. Identical source across every featureset,
 * so the only thing that varies build-to-build is how +,-,*,/ are realized (hw F/D vs soft). */
static inline double det_sqrt(double x) {
	if (x <= 0.0) return 0.0;
	/* initial guess via bit-trick on the exponent (integer-domain, deterministic) */
	u64 i = d2b(x);
	i = 0x5fe6eb50c7b537a9ULL - (i >> 1);           /* reciprocal-sqrt seed */
	double y; __builtin_memcpy(&y, &i, 8);
	double xhalf = 0.5 * x;
	for (int k = 0; k < 5; k++) y = y * (1.5 - xhalf * y * y); /* 5 Newton steps -> ~full f64 */
	return x * y;                                   /* sqrt(x) = x * rsqrt(x) */
}
#endif

/*
 * RFD66606-5009 — zone float-determinism guest.
 *
 * Representative double-precision game-zone math (what a Godot zone tick does: integrate a point
 * under gravity, rotate it, accumulate a scalar). It is the SAME C regardless of float ABI; the
 * spike builds it HARDWARE-float (rv64gc / lp64d, real F/D opcodes — the way the ecosystem builds
 * guests, RFD 2391) and the host runs it under the libriscv interpreter and the clang-.so JIT,
 * asserting a bit-identical result. If it matches, a hardware-float zone guest is lockstep-
 * deterministic within one pinned libriscv + clang-flags build, so it can be the hidama stored-proc
 * game-sim without hand-written fixed-point. (Soft-float, rv64imac/lp64, is the fallback that is
 * deterministic regardless of FP flags, at a speed cost — but needs a soft-float runtime, which the
 * on-drive sysroot does not ship.)
 *
 * No libm (transcendental rounding is itself nondeterministic, and freestanding has none): the
 * per-step sin/cos are precomputed constants. The `a*b - c*d` rotation is the classic FMA-
 * contraction divergence point, included deliberately as the determinism stressor.
 */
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

__attribute__((noreturn)) void _start(void) {
	double px = 1.0, py = 2.0, pz = 3.0;
	double vx = 0.1, vy = -0.2, vz = 0.05;
	const double dt = 1.0 / 60.0, g = -9.81;
	/* cos(1deg), sin(1deg) — precomputed to avoid libm */
	const double c = 0.9998476951563913, s = 0.017452406437283512;
	double angle = 0.0;

	for (int i = 0; i < 20000; i++) {
		vy += g * dt;
		px += vx * dt;
		py += vy * dt;
		pz += vz * dt;
		/* rotate (px,pz) — the a*b - c*d form is the classic FMA-contraction divergence point,
		 * exact and deterministic here because soft-float does two separate roundings always */
		double nx = px * c - pz * s;
		double nz = px * s + pz * c;
		px = nx;
		pz = nz;
		angle += 0.017453292519943295;
		/* a division and a cross-term, to exercise __divdf3 and more multiplies */
		double e = (py * pz - vx * vz) / (1.0 + (double)(i & 1023) * 1e-3);
		px += e * 1e-6;
	}

	double result = px + py * 1000.0 + pz * 1.0e6 + vy * 1.0e3 + angle;
	u64 bits;
	__builtin_memcpy(&bits, &result, 8);
	ecall_report(bits);
	ecall_exit();
	__builtin_unreachable();
}

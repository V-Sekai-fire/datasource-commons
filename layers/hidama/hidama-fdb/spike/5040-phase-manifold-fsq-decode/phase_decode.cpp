// phase_decode.cpp -- spike 5040: a deterministic decode of the
// loop x keyframes x basis phase manifold. FSQ replaces WalkTheDog's VQ, and
// the learned decoder (deconvs) is frozen to fixed-point integer. sinew-mocap/solve
// is kept as a reference for the FK+LBS ANNY body stage, not as the decoder.
//
// The unknown (GEOMETRY.md): WalkTheDog reconstructs pose from the phase
// manifold with a learned decoder, a Conv1d + ELU stack, so a deterministic
// decode is open. This spike shows that decoder, frozen to integer fixed-point,
// is bit-identical across compilers and optimisation levels -- the spike
// 5004/5009 bar -- while the same decode in float is not. It proves determinism
// of the fixed-point evaluation, not pose fidelity to trained WalkTheDog motion:
// no checkpoint is reused (see README, "proven and assumed"). The decoder's
// trained weights and the FSQ level count remain the open, fidelity question.
//
// Pipeline, per channel c of the 0x40 loop_keyframes_basis node:
//   phase  phi   = frac(tick / period_ticks + p)         (loop: f=1/period, p)
//   signal Psi_c = A0_c sin(2*pi*phi) + A1_c cos(2*pi*phi)   (A FSQ-quantised)
//   hidden h     = ELU(K * Psi + bias)                    (the frozen decoder,
//   joints theta = W2 * h                                  deconvs' conv+ELU shape)
//   body         = FK+LBS(theta)                          (body stage, ref sinew-mocap/solve)
// Everything below the FSQ line is integer fixed-point (Q30), so the result is
// a function of the data alone. ELU is the decoder's nonlinearity: its float
// twin uses exp(), which reassociates under -ffast-math and breaks bit-identity.
//
// SPDX-License-Identifier: Apache-2.0 OR MIT
#include <cstdint>
#include <cstdio>
#include <cmath>
#include <array>
#include <vector>

// ---------- fixed point (Q30) ----------
static const int Q = 30;
static const int64_t ONE = int64_t(1) << Q;
static inline int64_t fmul(int64_t a, int64_t b) { return (a * b) >> Q; } // operands bounded, int64 safe

// 2*pi, pi/2 in Q30 (hard constants; the only place a transcendental enters, and it is frozen data)
static const int64_t HALF_PI = 1686629713; // round(pi/2 * 2^30)

// Taylor sine on [0, pi/2], Q30 in/out. Deterministic: integer multiplies only.
static int64_t taylor_sin(int64_t x) {
	int64_t x2 = fmul(x, x);
	int64_t t = x;                 // x
	int64_t s = t;
	t = fmul(t, x2) / 6;    s -= t;     // - x^3/3!
	t = fmul(t, x2) / 20;   s += t;     // + x^5/5!   (t already /6, *1/20 -> /120)
	t = fmul(t, x2) / 42;   s -= t;     // - x^7/7!   (/120 * 1/42 -> /5040)
	return s;
}
// sin of a phase given as turns in Q30 ([0,ONE) == one full turn)
static int64_t isin_turns(int64_t turns) {
	turns &= (ONE - 1);
	int quad = int(turns >> (Q - 2));          // 0..3
	int64_t frac = turns & ((ONE >> 2) - 1);    // within-quadrant, Q30 of a quarter-turn
	int64_t a = fmul(frac << 2, HALF_PI);       // angle in [0, pi/2), Q30 radians
	int64_t sa = taylor_sin(a);
	int64_t ca = taylor_sin(HALF_PI - a);
	switch (quad) {
		case 0: return sa;
		case 1: return ca;
		case 2: return -sa;
		default: return -ca;
	}
}
static int64_t icos_turns(int64_t turns) { return isin_turns(turns + (ONE >> 2)); }

// integer e^x for x in [-2, 0], Q30: Taylor sum, integer multiplies and divides only.
static int64_t iexp_nonpos(int64_t x) {
	if (x < -2 * ONE) x = -2 * ONE; // bound the series input
	int64_t term = ONE, sum = ONE;  // x^0 / 0!
	for (int k = 1; k <= 6; ++k) {
		term = fmul(term, x) / k; // term = x^k / k!
		sum += term;
	}
	return sum;
}
// ELU (alpha = 1), Q30. The decoder's nonlinearity, standing in for deconvs' ELU.
// Its float twin (felu) uses exp(), which reassociates under -ffast-math.
static int64_t ielu(int64_t x) { return x >= 0 ? x : iexp_nonpos(x) - ONE; }

// ---------- FSQ: finite scalar quantization (robust, deterministic) ----------
// Each scalar amplitude is rounded to one of L fixed levels on [-ONE, ONE].
// No learned codebook, no collapse; the "codebook" is the implicit L-grid.
static int fsq_code(int64_t x, int L) {
	if (x < -ONE) x = -ONE;
	if (x > ONE) x = ONE;
	// level in [0, L-1]; integer round-half-up, no float
	int64_t num = (x + ONE) * (L - 1) + ONE; // +ONE == +0.5*(2*ONE) for rounding
	return int(num / (2 * ONE));
}
static int64_t fsq_deq(int code, int L) {
	return (int64_t(code) * 2 * ONE) / (L - 1) - ONE;
}

// ---------- a tiny ANNY-like chain rig (the solve body, in miniature) ----------
// 3 joints in a chain about Z; rest positions on the x axis. LBS weights bind
// each vertex to two joints. This is the LBS formula
// (v' = sum_j w_j (R_j (v - o_j) + o_j)); sinew-mocap/solve is the reference ANNY FK+LBS body model.
struct Vec2 { int64_t x, y; };
static const int NJOINT = 3;
static const int NVERT = 6;
static const int64_t REST_X[NJOINT] = {0, ONE, 2 * ONE};         // joint origins on x
static const int64_t VREST[NVERT][2] = {                         // rest vertices
	{0, 0}, {ONE / 2, ONE / 4}, {ONE, 0}, {3 * ONE / 2, -ONE / 4}, {2 * ONE, 0}, {5 * ONE / 2, ONE / 8}
};
static const int64_t WEIGHT[NVERT][NJOINT] = {                   // LBS weights (Q30, rows sum to ONE)
	{ONE, 0, 0}, {ONE / 2, ONE / 2, 0}, {0, ONE, 0},
	{0, ONE / 2, ONE / 2}, {0, 0, ONE}, {0, ONE / 4, 3 * ONE / 4}
};

// the frozen decoder (deconvs' Conv1d+ELU shape): channels -> hidden -> joints.
static const int NCHAN = 2;
static const int NHID = 3;
static const int64_t KMAP[NHID][NCHAN] = { // conv over channels (Q30)
	{ONE / 4, -ONE / 8}, {ONE / 8, ONE / 4}, {-ONE / 6, ONE / 6}
};
static const int64_t KBIAS[NHID] = {ONE / 16, -ONE / 16, 0};
static const int64_t W2MAP[NJOINT][NHID] = { // hidden -> joint angles (turns, Q30)
	{ONE / 16, 0, ONE / 32}, {0, ONE / 12, -ONE / 32}, {ONE / 24, ONE / 24, 0}
};

// ---------- the integer decode (deterministic) ----------
static uint64_t decode_fixed(int step, int64_t period, int64_t p,
                             const int64_t A0[NCHAN], const int64_t A1[NCHAN], int L) {
	// loop: phi = frac(step/period + p)
	int64_t phi = ((int64_t(step) * ONE) / period + p) & (ONE - 1);
	// keyframes: FSQ the amplitudes, then the phase signal
	int64_t psi[NCHAN];
	for (int c = 0; c < NCHAN; ++c) {
		int64_t a0 = fsq_deq(fsq_code(A0[c], L), L);
		int64_t a1 = fsq_deq(fsq_code(A1[c], L), L);
		psi[c] = fmul(a0, isin_turns(phi)) + fmul(a1, icos_turns(phi));
	}
	// frozen decoder: hidden = ELU(K * psi + bias), then joints = W2 * hidden
	int64_t hid[NHID];
	for (int i = 0; i < NHID; ++i) {
		int64_t t = KBIAS[i];
		for (int c = 0; c < NCHAN; ++c) t += fmul(KMAP[i][c], psi[c]);
		hid[i] = ielu(t);
	}
	int64_t theta[NJOINT];
	for (int j = 0; j < NJOINT; ++j) {
		int64_t t = 0;
		for (int i = 0; i < NHID; ++i) t += fmul(W2MAP[j][i], hid[i]);
		theta[j] = t;
	}
	// FK: accumulate chain angle and origin, per joint a world rotation+origin
	int64_t cum = 0;
	int64_t Rc[NJOINT], Rs[NJOINT], Ox[NJOINT], Oy[NJOINT];
	int64_t ox = 0, oy = 0, px = 0;
	for (int j = 0; j < NJOINT; ++j) {
		cum = (cum + theta[j]) & (ONE - 1);
		Rc[j] = icos_turns(cum); Rs[j] = isin_turns(cum);
		// origin walks along the previous link rotated frame (kept simple: rest x gap)
		int64_t gap = REST_X[j] - px; px = REST_X[j];
		ox += fmul(Rc[j], gap); oy += fmul(Rs[j], gap);
		Ox[j] = ox; Oy[j] = oy;
	}
	// LBS: v' = sum_j w_j (R_j (v - rest_origin_j) + O_j)
	uint64_t h = 1469598103934665603ull; // FNV-1a over the output ints
	for (int v = 0; v < NVERT; ++v) {
		int64_t ax = 0, ay = 0;
		for (int j = 0; j < NJOINT; ++j) {
			if (!WEIGHT[v][j]) continue;
			int64_t lx = VREST[v][0] - REST_X[j], ly = VREST[v][1];
			int64_t wx = fmul(Rc[j], lx) - fmul(Rs[j], ly) + Ox[j];
			int64_t wy = fmul(Rs[j], lx) + fmul(Rc[j], ly) + Oy[j];
			ax += fmul(WEIGHT[v][j], wx); ay += fmul(WEIGHT[v][j], wy);
		}
		int32_t ox32 = int32_t(ax), oy32 = int32_t(ay);
		for (int b = 0; b < 4; ++b) { h ^= uint8_t(ox32 >> (8 * b)); h *= 1099511628211ull; }
		for (int b = 0; b < 4; ++b) { h ^= uint8_t(oy32 >> (8 * b)); h *= 1099511628211ull; }
	}
	return h;
}

// ---------- the float control (the SAME decode in double) ----------
// Reassociation / contraction under -ffast-math makes this diverge across
// builds: the planted control that MUST fail the cross-build bit-identity.
static double FQ(int64_t q) { return double(q) / double(ONE); }
static double felu(double x) { return x >= 0 ? x : std::exp(x) - 1.0; }
static uint64_t decode_float(int step, int64_t period, int64_t p,
                             const int64_t A0[NCHAN], const int64_t A1[NCHAN], int L) {
	double TWO_PI = 6.283185307179586;
	double phi = std::fmod(double(step) / FQ(period) + FQ(p), 1.0);
	double psi[NCHAN];
	for (int c = 0; c < NCHAN; ++c) {
		double a0 = FQ(fsq_deq(fsq_code(A0[c], L), L));
		double a1 = FQ(fsq_deq(fsq_code(A1[c], L), L));
		psi[c] = a0 * std::sin(TWO_PI * phi) + a1 * std::cos(TWO_PI * phi);
	}
	double hid[NHID];
	for (int i = 0; i < NHID; ++i) { double t = FQ(KBIAS[i]); for (int c = 0; c < NCHAN; ++c) t += FQ(KMAP[i][c]) * psi[c]; hid[i] = felu(t); }
	double theta[NJOINT];
	for (int j = 0; j < NJOINT; ++j) { double t = 0; for (int i = 0; i < NHID; ++i) t += FQ(W2MAP[j][i]) * hid[i]; theta[j] = t; }
	double cum = 0, Rc[NJOINT], Rs[NJOINT], Ox[NJOINT], Oy[NJOINT], ox = 0, oy = 0, px = 0;
	for (int j = 0; j < NJOINT; ++j) {
		cum += theta[j];
		Rc[j] = std::cos(TWO_PI * cum); Rs[j] = std::sin(TWO_PI * cum);
		double gap = FQ(REST_X[j]) - px; px = FQ(REST_X[j]);
		ox += Rc[j] * gap; oy += Rs[j] * gap; Ox[j] = ox; Oy[j] = oy;
	}
	uint64_t h = 1469598103934665603ull;
	for (int v = 0; v < NVERT; ++v) {
		double ax = 0, ay = 0;
		for (int j = 0; j < NJOINT; ++j) {
			if (!WEIGHT[v][j]) continue;
			double lx = FQ(VREST[v][0]) - FQ(REST_X[j]), ly = FQ(VREST[v][1]);
			double wx = Rc[j] * lx - Rs[j] * ly + Ox[j];
			double wy = Rs[j] * lx + Rc[j] * ly + Oy[j];
			ax += FQ(WEIGHT[v][j]) * wx; ay += FQ(WEIGHT[v][j]) * wy;
		}
		double outx = ax, outy = ay; uint64_t bx, by;
		__builtin_memcpy(&bx, &outx, 8); __builtin_memcpy(&by, &outy, 8);
		for (int b = 0; b < 8; ++b) { h ^= uint8_t(bx >> (8 * b)); h *= 1099511628211ull; }
		for (int b = 0; b < 8; ++b) { h ^= uint8_t(by >> (8 * b)); h *= 1099511628211ull; }
	}
	return h;
}

int main() {
	// one 0x40 node: period 48 ticks, start phase p=0.1, two FSQ channels, L=8 levels
	int64_t period = 48, p = ONE / 10;
	int64_t A0[NCHAN] = {ONE * 3 / 4, -ONE / 2}, A1[NCHAN] = {ONE / 3, ONE * 5 / 8};
	int L = 8;
	// digest the decode over one full loop of steps (resume-stable: a function of step only)
	uint64_t hf = 1469598103934665603ull, hc = 1469598103934665603ull;
	for (int step = 0; step < 96; ++step) {
		uint64_t a = decode_fixed(step, period, p, A0, A1, L);
		uint64_t b = decode_float(step, period, p, A0, A1, L);
		hf ^= a; hf *= 1099511628211ull;
		hc ^= b; hc *= 1099511628211ull;
	}
	std::printf("FP  %016llx\n", (unsigned long long)hf);
	std::printf("FLT %016llx\n", (unsigned long long)hc);
	return 0;
}

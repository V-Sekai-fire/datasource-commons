// SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee
// SPDX-License-Identifier: MIT
// The Lean engine's hook into the Slang AVBD kernel: double state in, float deltas through the kernel, double out;
// the contact records stay float bytes and are updated in place.
// The host sizes every buffer; slangc's per-access check and clamp would only cost.
#define SLANG_BOUND_CHECK(index, count)
#include "avbd_solve.cpp"
#include <lean/lean.h>
#include "cube_layout.h"
#include <atomic>
#include <cmath>
#include <cstdlib>
#include <pthread.h>
#include <cstdio>
#include <ctime>
#if defined(__x86_64__)
#include <immintrin.h>
#endif

namespace {
using cube_layout::BODY;
// The kernel's body record (slang/AvbdSlang/Solve.lean KB): position change 0..2, rotation 3..8 (the 6D basis),
// step-start rotation 9..14, inertial change 15..17, inertial rotation 18..23, mass and moment over dt^2 24, 25,
// rotation change 26..28, velocity 29..31, spin 32..34, last vertical velocity 35, driven 36.
constexpr size_t CONTACT = 46, KBODY = 37;
/// A buffer that only grows, so steady ticks allocate nothing.
template <typename T> struct Grow {
	T *ptr = nullptr;
	size_t n = 0, cap = 0;
	void resize(size_t want) {
		if (want > cap) { cap = want * 2; ptr = static_cast<T *>(realloc(ptr, cap * sizeof(T))); }
		n = want;
	}
	T *data() { return ptr; }
	size_t size() const { return n; }
	T &operator[](size_t i) { return ptr[i]; }
};
Grow<float> body, params, cvc, kf, cheb, weld;
Grow<int32_t> offsets, list, sizes, cursor, colour;

int environmentNumber(const char *name, int fallback) {
	const char *text = getenv(name);
	if (!text || !*text) return fallback;
	int value = 0;
	while (*text >= '0' && *text <= '9') value = value * 10 + (*text++ - '0');
	return value;
}

// Spike: block-coloured Gauss-Seidel over AVBD_THREADS cores. The bodies split into AVBD_K contiguous index blocks;
// blocks are coloured greedily, in block order, over the pair contacts between them. Every block of one colour runs
// at the same time (no contact joins two of them), so the answer depends on K and never on the core count.
struct Sweep {
	int threads = 1, blocks = 1;
	static constexpr int MAX_THREADS = 64;
	pthread_t workers[MAX_THREADS];
	std::atomic<uint32_t> generation{0}, arrived{0};
	std::atomic<bool> stop{false};
	// The job every core runs: phase 1 (one colour's blocks) or 2 (a share of the duals).
	int phase = 0, sweep = 0, activeColour = 0, contactCount = 0;
	// Phase 9: a parallel-for, element ranges split evenly over the cores.
	void (*job)(void *, int, int, int) = nullptr;
	void *jobContext = nullptr;
	int jobCount = 0;
	Grow<int32_t> blockStart, blockColour;
	Grow<int32_t> threadSizes[MAX_THREADS];
	GlobalParams_0 shared{};

	static void pause() {
#if defined(__x86_64__)
		_mm_pause();
#endif
	}
	void runShare(int thread) {
		if (phase == 9) {
			const int lo = int(int64_t(jobCount) * thread / threads), hi = int(int64_t(jobCount) * (thread + 1) / threads);
			if (lo < hi) job(jobContext, lo, hi, thread);
			return;
		}
		Grow<int32_t> &mine = threadSizes[thread];
		GlobalParams_0 g = shared;
		g.sizes_0 = {mine.data(), mine.size()};
		for (int j = 0; j < 4; j++) mine[j] = sizes[j];
		mine[4] = phase;
		mine[7] = sweep;
		ComputeVaryingInput v{};
		v.endGroupID = {1, 1, 1};
		switch (phase) {
		case 1: {
			int nth = 0;
			for (int b = 0; b < blocks; b++) {
				if (blockColour[b] != activeColour) continue;
				if (nth++ % threads != thread) continue;
				mine[5] = blockStart[b];
				mine[6] = blockStart[b + 1];
				main_0(&v, nullptr, &g);
			}
			break;
		}
		case 2:
			mine[5] = int32_t(int64_t(contactCount) * thread / threads);
			mine[6] = int32_t(int64_t(contactCount) * (thread + 1) / threads);
			main_0(&v, nullptr, &g);
			break;
		}
	}
	void work(int thread) {
		uint32_t seen = 0;
		while (true) {
			uint32_t now;
			while ((now = generation.load(std::memory_order_acquire)) == seen) {
				if (stop.load(std::memory_order_relaxed)) return;
				pause();
			}
			seen = now;
			runShare(thread);
			arrived.fetch_add(1, std::memory_order_acq_rel);
		}
	}
	// Every core runs the current job; returns when all are done.
	void runAll() {
		arrived.store(0, std::memory_order_relaxed);
		generation.fetch_add(1, std::memory_order_acq_rel);
		runShare(0);
		while (arrived.load(std::memory_order_acquire) != uint32_t(threads - 1)) pause();
	}
	void start() {
		threads = environmentNumber("AVBD_THREADS", 1);
		blocks = environmentNumber("AVBD_K", 1);
		if (threads < 1) threads = 1;
		if (threads > MAX_THREADS) threads = MAX_THREADS;
		if (blocks < 1) blocks = 1;
		for (int t = 0; t < threads; t++) { threadSizes[t].resize(10); for (int j = 0; j < 10; j++) threadSizes[t][j] = 0; }
		for (int t = 1; t < threads; t++) {
			starts[t] = {this, t};
			pthread_create(&workers[t], nullptr, [](void *argument) -> void * {
				auto *start = static_cast<Start *>(argument);
				start->sweep->work(start->thread);
				return nullptr;
			}, &starts[t]);
		}
	}
	struct Start { Sweep *sweep; int thread; };
	Start starts[MAX_THREADS];
};
Sweep *sweepState = nullptr;
Sweep &sweepPool() {
	if (!sweepState) { sweepState = new Sweep; sweepState->start(); }
	return *sweepState;
}
// Spike profile (AVBD_PROFILE=1): seconds in the solve call, split into its serial and threaded parts.
double profileSolve = 0, profileSweeps = 0, profileCopy = 0;
long profileCalls = 0;
double seconds() { timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec * 1e-9; }
void profileReport() {
	if (profileCalls) fprintf(stderr, "profile solve %.4f ms/tick (copy in+out %.4f, sweeps %.4f)\n",
		profileSolve * 1e3 / profileCalls, profileCopy * 1e3 / profileCalls, profileSweeps * 1e3 / profileCalls);
}
}
extern "C" void avbd_profile_contacts(double secondsSpent);
extern "C" void avbd_parallel_for(int n, void (*fn)(void *, int, int, int), void *context);
extern "C" int avbd_core_count();
#define avbd_parallel_for_internal avbd_parallel_for
double profileContacts = 0;
extern "C" void avbd_profile_contacts(double secondsSpent) { profileContacts += secondsSpent; }
// Runs fn over [0, n) split across the core pool (AVBD_THREADS); fn sees disjoint ranges.
extern "C" void avbd_parallel_for(int n, void (*fn)(void *, int, int, int), void *context) {
	Sweep &pool = sweepPool();
	if (pool.threads <= 1 || n < 2 * pool.threads) {
		if (n > 0) fn(context, 0, n, 0);
		return;
	}
	pool.phase = 9;
	pool.job = fn;
	pool.jobContext = context;
	pool.jobCount = n;
	pool.runAll();
}
extern "C" int avbd_core_count() { return sweepPool().threads; }
static void profileContactsReport() {
	if (profileCalls) fprintf(stderr, "profile contacts %.4f ms/tick\n", profileContacts * 1e3 / profileCalls);
}


// Spike AVBD_GLOBAL: the primal sweep replaced by one global Newton step over every body at once (all
// contacts' Jacobians coupled in one 6n system, dense Cholesky in double). 1 = every row stiff as the kernel
// stamps it; 2 = a contact's rows stiff only while its normal force is active (the active set).
struct GlobalPrimal {
	Grow<double> H, g, y;
	Grow<uint8_t> mask, next;
	Grow<float> saved;
	int rounds = 0, flips = 0, unsettled = 0, steps = 0;
	// The rotation vector turning basis b onto basis a (6 floats each, columns c0, c1): log(A B^T).
	static void rotationVector(const float *a, const float *b, double *out) {
		double ac[3][3], bc[3][3];
		for (int k = 0; k < 3; k++) { ac[0][k] = a[k]; ac[1][k] = a[3 + k]; bc[0][k] = b[k]; bc[1][k] = b[3 + k]; }
		ac[2][0] = ac[0][1] * ac[1][2] - ac[0][2] * ac[1][1]; ac[2][1] = ac[0][2] * ac[1][0] - ac[0][0] * ac[1][2];
		ac[2][2] = ac[0][0] * ac[1][1] - ac[0][1] * ac[1][0];
		bc[2][0] = bc[0][1] * bc[1][2] - bc[0][2] * bc[1][1]; bc[2][1] = bc[0][2] * bc[1][0] - bc[0][0] * bc[1][2];
		bc[2][2] = bc[0][0] * bc[1][1] - bc[0][1] * bc[1][0];
		double v[3] = {0, 0, 0}, trace = 0;
		for (int k = 0; k < 3; k++) {
			const double *p = bc[k], *q = ac[k];
			v[0] += p[1] * q[2] - p[2] * q[1]; v[1] += p[2] * q[0] - p[0] * q[2]; v[2] += p[0] * q[1] - p[1] * q[0];
			trace += p[0] * q[0] + p[1] * q[1] + p[2] * q[2];
		}
		const double sine = 0.5 * std::sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]), cosine = 0.5 * (trace - 1.0);
		const double scale = sine < 1e-9 ? 0.5 : std::atan2(sine, cosine) / (2.0 * sine);
		for (int k = 0; k < 3; k++) out[k] = v[k] * scale;
	}
	// Basis q (6 floats) turned by the rotation vector d: Rodrigues on each column, then Gram-Schmidt.
	static void turn(float *q, const double *d) {
		const double angle = std::sqrt(d[0] * d[0] + d[1] * d[1] + d[2] * d[2]);
		if (angle < 1e-12) return;
		const double k[3] = {d[0] / angle, d[1] / angle, d[2] / angle}, c = std::cos(angle), sn = std::sin(angle);
		double col[2][3];
		for (int m = 0; m < 2; m++) {
			const float *x = q + 3 * m;
			const double kx = k[0] * x[0] + k[1] * x[1] + k[2] * x[2];
			const double cr[3] = {k[1] * x[2] - k[2] * x[1], k[2] * x[0] - k[0] * x[2], k[0] * x[1] - k[1] * x[0]};
			for (int j = 0; j < 3; j++) col[m][j] = x[j] * c + cr[j] * sn + k[j] * kx * (1.0 - c);
		}
		const double n0 = 1.0 / std::sqrt(col[0][0] * col[0][0] + col[0][1] * col[0][1] + col[0][2] * col[0][2]);
		for (int j = 0; j < 3; j++) col[0][j] *= n0;
		const double along = col[0][0] * col[1][0] + col[0][1] * col[1][1] + col[0][2] * col[1][2];
		for (int j = 0; j < 3; j++) col[1][j] -= col[0][j] * along;
		const double n1 = 1.0 / std::sqrt(col[1][0] * col[1][0] + col[1][1] * col[1][1] + col[1][2] * col[1][2]);
		for (int j = 0; j < 3; j++) { q[j] = float(col[0][j]); q[3 + j] = float(col[1][j] * n1); }
	}
	// The force each contact would carry at the current deltas (the kernel's evaluate), and whether its normal pushes.
	static double normalForce(const float *body, const float *r, size_t count, double alpha) {
		size_t ea = size_t(r[0]), eb = size_t(r[1]);
		double cv = r[17] * (1.0 - alpha);
		for (int k = 0; k < 3; k++) {
			if (ea < count) cv += r[2 + k] * body[ea * KBODY + k] + r[28 + k] * body[ea * KBODY + 26 + k];
			if (eb < count) cv -= r[2 + k] * body[eb * KBODY + k] + r[37 + k] * body[eb * KBODY + 26 + k];
		}
		return r[20] * cv + r[23];
	}
	// Mode 3: the active set to a fixpoint (Turbo's propagate-until-no-change), the global solve its propagator.
	void runFixpoint(float *body, const float *contact, size_t count, size_t contacts, const float *params, int maxRounds) {
		mask.resize(contacts + 1); next.resize(contacts + 1); saved.resize((count + 1) * KBODY);
		for (size_t c = 0; c < contacts; c++) mask[c] = normalForce(body, contact + c * CONTACT, count, params[0]) < 0.0;
		for (size_t i = 0; i < (count + 1) * KBODY; i++) saved[i] = body[i];
		steps++;
		for (int round = 0; round < maxRounds; round++) {
			for (size_t i = 0; i < (count + 1) * KBODY; i++) body[i] = saved[i];
			run(body, contact, count, contacts, params, 3);
			rounds++;
			int changed = 0;
			for (size_t c = 0; c < contacts; c++) {
				next[c] = normalForce(body, contact + c * CONTACT, count, params[0]) < 0.0;
				changed += next[c] != mask[c];
			}
			if (changed == 0) return;
			flips += changed;
			for (size_t c = 0; c < contacts; c++) mask[c] = next[c];
		}
		unsettled++;
	}
	void run(float *body, const float *contact, size_t count, size_t contacts, const float *params, int mode) {
		const size_t n = count * 6;
		H.resize(n * n); g.resize(n); y.resize(n);
		for (size_t i = 0; i < n * n; i++) H[i] = 0.0;
		for (size_t i = 0; i < n; i++) g[i] = 0.0;
		for (size_t i = 0; i < count; i++) {
			const float *b = body + i * KBODY;
			double dq[3];
			rotationVector(b + 3, b + 18, dq);
			for (int k = 0; k < 3; k++) {
				H[(i * 6 + k) * n + i * 6 + k] += b[24];
				H[(i * 6 + 3 + k) * n + i * 6 + 3 + k] += b[25];
				g[i * 6 + k] += (double(b[k]) - double(b[15 + k])) * b[24];
				g[i * 6 + 3 + k] += dq[k] * b[25];
			}
		}
		const double alpha = params[0];
		for (size_t c = 0; c < contacts; c++) {
			const float *r = contact + c * CONTACT;
			size_t ea = size_t(r[0]), eb = size_t(r[1]);
			double J[2][3][6]; // side, row, (linear, angular)
			bool live[2] = {ea < count, eb < count};
			double cv[3];
			for (int row = 0; row < 3; row++) {
				const float *nr = r + 2 + row * 3, *ja = r + 28 + row * 3, *jb = r + 37 + row * 3;
				cv[row] = r[17 + row] * (1.0 - alpha);
				for (int k = 0; k < 3; k++) {
					J[0][row][k] = nr[k]; J[0][row][3 + k] = ja[k];
					J[1][row][k] = -nr[k]; J[1][row][3 + k] = -jb[k];
				}
				for (int side = 0; side < 2; side++) {
					if (!live[side]) continue;
					const float *b = body + (side ? eb : ea) * KBODY;
					for (int k = 0; k < 3; k++) cv[row] += J[side][row][k] * b[k] + J[side][row][3 + k] * b[26 + k];
				}
			}
			const double pen[3] = {r[20], r[21], r[22]}, lam[3] = {r[23], r[24], r[25]};
			double fn = pen[0] * cv[0] + lam[0] < 0.0 ? pen[0] * cv[0] + lam[0] : 0.0;
			double f1 = pen[1] * cv[1] + lam[1], f2 = pen[2] * cv[2] + lam[2];
			double bound = std::fabs(fn) * r[27], scale = std::sqrt(f1 * f1 + f2 * f2);
			if (scale > bound && scale > 0) { f1 *= bound / scale; f2 *= bound / scale; }
			const double fr[3] = {fn, f1, f2};
			const bool active = mode == 3 ? mask[c] != 0 : (mode != 2 || fn < 0.0);
			for (int sa = 0; sa < 2; sa++) {
				if (!live[sa]) continue;
				size_t ia = (sa ? eb : ea) * 6;
				for (int row = 0; row < 3; row++)
					for (int p = 0; p < 6; p++) g[ia + p] += J[sa][row][p] * fr[row];
				if (!active) continue;
				for (int sb = 0; sb < 2; sb++) {
					if (!live[sb]) continue;
					size_t ib = (sb ? eb : ea) * 6;
					for (int row = 0; row < 3; row++)
						for (int p = 0; p < 6; p++)
							for (int q = 0; q < 6; q++) H[(ia + p) * n + ib + q] += pen[row] * J[sa][row][p] * J[sb][row][q];
				}
			}
		}
		// Cholesky in place (lower), then solve H x = -g.
		for (size_t j = 0; j < n; j++) {
			double *Hj = &H[j * n];
			double d = Hj[j];
			for (size_t k = 0; k < j; k++) d -= Hj[k] * Hj[k];
			d = std::sqrt(d > 1e-30 ? d : 1e-30);
			Hj[j] = d;
			for (size_t i = j + 1; i < n; i++) {
				double *Hi = &H[i * n];
				double s = Hi[j];
				for (size_t k = 0; k < j; k++) s -= Hi[k] * Hj[k];
				Hi[j] = s / d;
			}
		}
		for (size_t i = 0; i < n; i++) {
			double s = -g[i];
			for (size_t k = 0; k < i; k++) s -= H[i * n + k] * y[k];
			y[i] = s / H[i * n + i];
		}
		for (size_t i = n; i-- > 0;) {
			double s = y[i];
			for (size_t k = i + 1; k < n; k++) s -= H[k * n + i] * y[k];
			y[i] = s / H[i * n + i];
		}
		for (size_t i = 0; i < count; i++) {
			float *b = body + i * KBODY;
			for (int k = 0; k < 3; k++) b[k] = float(double(b[k]) + y[i * 6 + k]);
			turn(b + 3, &y[i * 6 + 3]);
			double dq[3];
			rotationVector(b + 3, b + 9, dq);
			for (int k = 0; k < 3; k++) b[26 + k] = float(dq[k]);
		}
	}
};

extern "C" lean_obj_res cube_avbd_solve(lean_obj_arg state, lean_obj_arg records, size_t count, size_t contacts,
		size_t iterations, b_lean_obj_arg paramArray, b_lean_obj_arg targetArray) {
	// Driven bodies: TARGET doubles per cube, [driven, position (absolute), rotation columns c0, c1]; empty when none.
	static const bool plantIgnoreTarget = getenv("AVBD_PLANT_IGNORE_TARGET") != nullptr;   // gate control
	const size_t targetCount = !plantIgnoreTarget && lean_sarray_size(targetArray) >= count * cube_layout::TARGET ? count : 0;
	const double *targets = lean_float_array_cptr(targetArray);
	const double profileStart = seconds();
	static bool profileArmed = false;
	if (!profileArmed) { profileArmed = true; atexit(profileReport); atexit(profileContactsReport); }
	lean_object *s = lean_is_exclusive(state) ? state : lean_copy_float_array(state);
	lean_object *r = lean_is_exclusive(records) ? records : lean_copy_byte_array(records);
	float *contact = reinterpret_cast<float *>(lean_sarray_cptr(r));
	double *d = lean_float_array_cptr(s);
	const double *tickParams = lean_float_array_cptr(paramArray); // dt, alpha, beta, penalty max, stick, quantum, bound, gravity
	// Spike: AVBD_SUBSTEPS=S runs S substeps of dt/S over the tick's one set of contacts (Macklin et al. 2019,
	// "Small Steps"); between substeps each contact's step-start value C0 becomes the value its last dual saw.
	static const int substeps = environmentNumber("AVBD_SUBSTEPS", 1) > 0 ? environmentNumber("AVBD_SUBSTEPS", 1) : 1;
	double substepParams[8];
	for (int j = 0; j < 8; j++) substepParams[j] = tickParams[j];
	substepParams[0] = tickParams[0] / substeps;
	const double *p = substepParams;
	for (int substep = 0; substep < substeps; substep++) {
	const double inverseH2 = 1.0 / (p[0] * p[0]);
	body.resize((count + 1) * KBODY);
	for (size_t i = 0; i <= count; i++) {
		const double *b = d + i * BODY;
		float *k = body.data() + i * KBODY;
		for (size_t j = 0; j < KBODY; j++) k[j] = 0;
		for (int j = 0; j < 6; j++) k[3 + j] = k[9 + j] = float(b[cube_layout::ROTATION + j]);
		for (int j = 0; j < 6; j++) k[29 + j] = float(b[cube_layout::VELOCITY + j]);
		k[35] = float(b[cube_layout::PREVIOUS_VELOCITY + 1]);
		k[24] = float(b[cube_layout::MASS] * inverseH2);
		k[25] = float(b[cube_layout::MOMENT] * inverseH2);
		const double *target = targets + i * cube_layout::TARGET;
		if (i < targetCount && target[0] != 0.0) {
			k[36] = 1.0f;
			for (int j = 0; j < 3; j++) k[15 + j] = float(target[1 + j] - b[cube_layout::CELL + j] - b[j]);
			for (int j = 0; j < 6; j++) k[18 + j] = float(target[4 + j]);
		}
	}
	cvc.resize(contacts * 3 + 1);
	kf.resize(contacts * 12 + 1);
	offsets.resize(count + 2);
	cursor.resize(count + 2);
	list.resize(contacts * 2 + 1);
	Sweep &sweep = sweepPool();
	sizes.resize(10);
	for (int j = 0; j < 10; j++) sizes[j] = 0;
	static const int iterationOverride = environmentNumber("AVBD_ITERATIONS", 0); // spike: 0 = the engine's
	sizes[0] = int32_t(count); sizes[1] = int32_t(contacts);
	// (the planted no-iterations defect, iterations 0, stays 0)
	sizes[2] = int32_t(iterationOverride > 0 && iterations > 0 ? size_t(iterationOverride) : iterations); sizes[3] = 0;
	sizes[4] = 4;
	static const int symmetric = environmentNumber("AVBD_SYMMETRIC", 0);
	sizes[9] = symmetric;
	colour.resize(count + 2);
	for (size_t i = 0; i < count + 2; i++) colour[i] = 0;
	cheb.resize((count + 1) * 6);
	const int blocks = sweep.blocks < int(count) ? sweep.blocks : int(count > 0 ? count : 1);
	int colours = 1;
	static const int globalMode = environmentNumber("AVBD_GLOBAL", 0);
	const bool split = blocks > 1 || sweep.threads > 1 || globalMode > 0;
	if (!(blocks > 1)) {
		sweep.blockStart.resize(2);
		sweep.blockStart[0] = 0;
		sweep.blockStart[1] = int(count);
		sweep.blockColour.resize(1);
		sweep.blockColour[0] = 0;
		sweep.blocks = 1;
	}
	if (blocks > 1) {
		auto blockOf = [&](size_t i) { return int(i * size_t(blocks) / count); };
		sweep.blockStart.resize(blocks + 1);
		for (int b = 0; b <= blocks; b++) sweep.blockStart[b] = int(count);
		for (size_t i = count; i-- > 0;) sweep.blockStart[blockOf(i)] = int(i);
		sweep.blockColour.resize(blocks);
		for (int b = 0; b < blocks; b++) sweep.blockColour[b] = 0;
		for (int b = 0; b < blocks; b++) {
			uint64_t taken = 0;
			for (size_t c = 0; c < contacts; c++) {
				size_t ea = size_t(contact[c * CONTACT]), eb = size_t(contact[c * CONTACT + 1]);
				if (ea >= count || eb >= count) continue;
				int ba = blockOf(ea), bb = blockOf(eb);
				if (ba == b && bb < b) taken |= uint64_t(1) << sweep.blockColour[bb];
				if (bb == b && ba < b) taken |= uint64_t(1) << sweep.blockColour[ba];
			}
			int c = 0;
			while (taken >> c & 1) c++;
			sweep.blockColour[b] = c;
			if (c + 1 > colours) colours = c + 1;
		}
		for (size_t i = 0; i < count; i++) colour[i] = sweep.blockColour[blockOf(i)];
		sweep.blocks = blocks;
	}
	params.resize(9);
	static const int rhoMilli = environmentNumber("AVBD_RHO", 0);
	params[8] = float(rhoMilli) / 1000.0f;
	params[0] = float(p[1]); params[1] = float(p[2]); params[2] = float(p[3]); params[3] = float(p[4]);
	params[4] = float(p[5] * p[5]); params[5] = float(p[6]); params[6] = float(p[0]); params[7] = float(p[7]);
	// Spike: AVBD_ALPHA_MILLI overrides the stabilisation share (MuJoCo oracle: the kept share sets the stack's sag).
	if (const int alphaMilli = environmentNumber("AVBD_ALPHA_MILLI", -1); alphaMilli >= 0) params[0] = float(alphaMilli) / 1000.0f;
	// Dormant weld buffer: 8 floats/body [parent(-1=none), step-start residual xyz, AL multiplier xyz, penalty].
	weld.resize((count + 1) * 8);
	for (size_t i = 0; i <= count; i++) { weld[i * 8] = -1.0f; }
	GlobalParams_0 g{{body.data(), body.size()}, {contact, contacts * CONTACT}, {offsets.data(), offsets.size()},
		{list.data(), list.size()}, {sizes.data(), sizes.size()}, {params.data(), params.size()}, {cursor.data(), cursor.size()},
		{cvc.data(), cvc.size()}, {kf.data(), kf.size()}, {colour.data(), colour.size()}, {cheb.data(), cheb.size()}, {weld.data(), weld.size()}};
	ComputeVaryingInput v{};
	v.endGroupID = {1, 1, 1};
	const double kernelStart = seconds();
	profileCopy += kernelStart - profileStart;
	struct BodyJob { GlobalParams_0 g; int phase; };
	auto bodyRange = [](void *context, int lo, int hi, int) {
		BodyJob *job = static_cast<BodyJob *>(context);
		int32_t local[10];
		for (int j = 0; j < 10; j++) local[j] = job->g.sizes_0[j];
		local[4] = job->phase;
		local[5] = lo;
		local[6] = hi;
		GlobalParams_0 mine = job->g;
		mine.sizes_0 = {local, 10};
		ComputeVaryingInput input{};
		input.endGroupID = {1, 1, 1};
		main_0(&input, nullptr, &mine);
	};
	if (!split) {
		main_0(&v, nullptr, &g);
	} else {
		sizes[4] = 0;
		main_0(&v, nullptr, &g);
		BodyJob start{g, 5};
		avbd_parallel_for_internal(int(count), bodyRange, &start);
		sweep.shared = g;
		sweep.contactCount = int(contacts);
		int it = 0;
		bool moved = true;
		while (it < sizes[2] && moved) {
			moved = false;
			sweep.sweep = it;
			if (globalMode > 0) {
				static GlobalPrimal global;
				if (globalMode == 3) {
					static bool reported = false;
					if (!reported) { reported = true; atexit([] { fprintf(stderr, "fixpoint: steps %d rounds %d flips %d unsettled %d\n", global.steps, global.rounds, global.flips, global.unsettled); }); }
					global.runFixpoint(body.data(), contact, count, contacts, params.data(), environmentNumber("AVBD_ROUNDS", 8));
				} else
				global.run(body.data(), contact, count, contacts, params.data(), globalMode);
				moved = true;
			} else {
			sweep.phase = 1;
			for (int t = 0; t < sweep.threads; t++) sweep.threadSizes[t][8] = 0;
			for (int c = 0; c < colours; c++) {
				sweep.activeColour = c;
				sweep.runAll();
			}
			for (int t = 0; t < sweep.threads; t++) moved = moved || sweep.threadSizes[t][8] != 0;
			}
			sweep.phase = 2;
			sweep.runAll();
			it++;
		}
		BodyJob finish{g, 3};
		avbd_parallel_for_internal(int(count), bodyRange, &finish);
		sizes[3] = it;
	}
	const double kernelEnd = seconds();
	profileSweeps += kernelEnd - kernelStart;
	// The kernel ran the step's start and end too: write back the pose, the velocities, and the step-start pose
	// and last velocity the next step reads.
	for (size_t i = 0; i < count; i++) {
		double *b = d + i * BODY;
		const float *k = body.data() + i * KBODY;
		for (int j = 0; j < 3; j++) {
			b[cube_layout::START + j] = b[j];
			b[cube_layout::PREVIOUS_VELOCITY + j] = b[cube_layout::VELOCITY + j];
		}
		for (int j = 0; j < 6; j++) b[cube_layout::START_ROTATION + j] = b[cube_layout::ROTATION + j];
		for (int j = 0; j < 3; j++) b[j] = b[j] + double(k[j]);
		// The kernel's float basis, made orthonormal again in double (Gram-Schmidt), so the state and the
		// emitted rotation stay in SO(3) to double precision.
		double c0[3], c1[3];
		for (int j = 0; j < 3; j++) { c0[j] = double(k[3 + j]); c1[j] = double(k[6 + j]); }
		const double n0 = 1.0 / std::sqrt(c0[0] * c0[0] + c0[1] * c0[1] + c0[2] * c0[2]);
		for (int j = 0; j < 3; j++) c0[j] *= n0;
		const double along = c0[0] * c1[0] + c0[1] * c1[1] + c0[2] * c1[2];
		for (int j = 0; j < 3; j++) c1[j] -= c0[j] * along;
		const double n1 = 1.0 / std::sqrt(c1[0] * c1[0] + c1[1] * c1[1] + c1[2] * c1[2]);
		for (int j = 0; j < 3; j++) { b[cube_layout::ROTATION + j] = c0[j]; b[cube_layout::ROTATION + 3 + j] = c1[j] * n1; }
		for (int j = 0; j < 6; j++) b[cube_layout::VELOCITY + j] = double(k[29 + j]);
		cube_layout::carry(b);
	}
	profileCopy += seconds() - kernelEnd;
	profileSolve += seconds() - profileStart;
	profileCalls++;
	if (substep + 1 < substeps)
		for (size_t c = 0; c < contacts; c++)
			for (int j = 0; j < 3; j++) contact[c * CONTACT + 17 + j] = cvc[c * 3 + j];
	}
	lean_object *pair = lean_alloc_ctor(0, 2, 0);
	lean_ctor_set(pair, 0, s);
	lean_ctor_set(pair, 1, r);
	return pair;
}

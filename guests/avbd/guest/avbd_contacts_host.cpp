// SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee
// SPDX-License-Identifier: MIT
// The Lean engine's hook into the Slang contact-build kernel. Lean queues candidate cube pairs; the kernel runs the
// cube-cube and floor narrowphase and returns the 46-float contact records as float bytes, which stay float between
// the kernels and are last step's records here.
#define SLANG_BOUND_CHECK(index, count)
#define _main_0 contacts__main_0
#define main_0 contacts_main_0
#define main_0_Group contacts_main_0_Group
#define main_0_Thread contacts_main_0_Thread
#define GlobalParams_0 ContactsGlobalParams_0
#define KernelContext_0 ContactsKernelContext_0
#include "avbd_contacts.cpp"
#include <lean/lean.h>
#include "cube_layout.h"
#include "fdbserver/netphys/NetphysKeys.h"
#include <cstdlib>
#include <cmath>
#include <cstring>
#include <utility>
#include <vector>
#include <ctime>
extern "C" void avbd_profile_contacts(double secondsSpent);
extern "C" void avbd_parallel_for(int n, void (*fn)(void *, int, int, int), void *context);
extern "C" int avbd_core_count();

namespace {
using cube_layout::BODY;
using cube_layout::CELL;
constexpr size_t CONTACT = 46, KREQUEST = 16;
template <typename T> struct Grow {
	T *ptr = nullptr;
	size_t n = 0, cap = 0;
	void resize(size_t want) {
		if (want > cap) { cap = want * 2; ptr = static_cast<T *>(realloc(ptr, cap * sizeof(T))); }
		n = want;
	}
};
Grow<float> request, rotation, params, speculate;

// Speculative contacts, the predictive BVH's swept bound (netphysd NetphysMerge.h sweptAabb) over one step: a pair's
// reach grows only by how fast it closes along its separation, plus how far spin can swing either cube's corners.
double spinReach(const double *b, double bound, double dt) {
	const double *w = b + cube_layout::SPIN;
	return std::sqrt(w[0] * w[0] + w[1] * w[1] + w[2] * w[2]) * bound * dt;
}
double sweepReach(const double *b, double dt) {
	const double *v = b + cube_layout::VELOCITY;
	return std::sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]) * dt;
}
double pairSpeculation(const double *pa, const double *pb, double dx, double dy, double dz, double bound, double dt) {
	const double len = std::sqrt(dx * dx + dy * dy + dz * dz);
	double closing = 0;
	if (len > 1e-9)
		closing = -((pb[cube_layout::VELOCITY] - pa[cube_layout::VELOCITY]) * dx
				+ (pb[cube_layout::VELOCITY + 1] - pa[cube_layout::VELOCITY + 1]) * dy
				+ (pb[cube_layout::VELOCITY + 2] - pa[cube_layout::VELOCITY + 2]) * dz) / len;
	return (closing > 0 ? closing * dt : 0) + spinReach(pa, bound, dt) + spinReach(pb, bound, dt);
}
// A cube over the floor (below it, -y): its downward speed, its spin, and the predictive BVH's acceleration term
// a dt^2 / 2 for gravity, which a pair of cubes shares and so cancels.
double floorSpeculation(const double *b, double bound, double dt, double gravity) {
	const double down = b[cube_layout::VELOCITY + 1];
	return (down < 0 ? -down * dt : 0) + 0.5 * std::fabs(gravity) * dt * dt + spinReach(b, bound, dt);
}
Grow<int32_t> range, sizes, oldFloorEmpty;
Grow<float> floorIn, pairIn, poly;
// How far a neighbour can shove each cube this step: the farthest any candidate partner moves (its sweep and spin).
// A cube at rest under a fast one gets no reach of its own, so without this its contacts beyond the margin are
// missing and the shove drives it into the floor or the next cube within one step.
Grow<double> shove;
Grow<int32_t> pairIds, newMan, manOut, manCur;
}

// Returns (records, floor ranges, manifolds). Lean's sweep queues candidate pairs (a < b, packed a * 65536 + b); the
// kernel runs their narrowphase, appends the floor contacts after them, and reports each cube's floor contacts
// (first, count) and each touching pair's manifold (b, first, count) bucketed by a, for the next step's match.
extern "C" lean_obj_res cube_build_contacts(b_lean_obj_arg state, b_lean_obj_arg oldRecords, b_lean_obj_arg oldFloor,
		b_lean_obj_arg oldManifolds, b_lean_obj_arg pairs, size_t count, size_t oldContacts, b_lean_obj_arg paramArray) {
	timespec profileStart;
	clock_gettime(CLOCK_MONOTONIC, &profileStart);
	const double *d = lean_float_array_cptr(state);
	const size_t npairs = lean_array_size(pairs);
	const size_t most = 4 * npairs + 4 * count;
	request.resize(most * KREQUEST + 1);
	range.resize(most * 2 + 1);
	pairIds.resize(npairs * 2 + 1);
	pairIn.resize(npairs * 4 + 4);
	newMan.resize(npairs * 4 + 4);
	manOut.resize(count + 2 + npairs * 3 + 3);
	manCur.resize(count + 2);
	const int cores = avbd_core_count();
	poly.resize(160 * size_t(cores));
	const double bound = lean_float_array_cptr(paramArray)[7], dt = lean_float_array_cptr(paramArray)[10];
	shove.resize(count + 1);
	for (size_t i = 0; i <= count; i++) shove.ptr[i] = 0;
	for (size_t r = 0; r < npairs; r++) {
		size_t packed = lean_unbox(lean_array_get_core(pairs, r));
		size_t a = packed >> 16, b = packed & 65535;
		const double moveA = sweepReach(d + a * BODY, dt) + spinReach(d + a * BODY, bound, dt);
		const double moveB = sweepReach(d + b * BODY, dt) + spinReach(d + b * BODY, bound, dt);
		if (moveB > shove.ptr[a]) shove.ptr[a] = moveB;
		if (moveA > shove.ptr[b]) shove.ptr[b] = moveA;
	}
	for (size_t r = 0; r < npairs; r++) {
		size_t packed = lean_unbox(lean_array_get_core(pairs, r));
		size_t a = packed >> 16, b = packed & 65535;
		pairIds.ptr[r * 2] = int32_t(a);
		pairIds.ptr[r * 2 + 1] = int32_t(b);
		double delta[3];
		for (int j = 0; j < 3; j++) {
			delta[j] = cube_layout::cellDelta(d + a * BODY, d + b * BODY, j);
			pairIn.ptr[r * 4 + j] = float(delta[j]);
		}
		pairIn.ptr[r * 4 + 3] = float(pairSpeculation(d + a * BODY, d + b * BODY, delta[0], delta[1], delta[2], bound, dt)
			+ (shove.ptr[a] > shove.ptr[b] ? shove.ptr[a] : shove.ptr[b]));
	}
	// Each body's rotation, the 6D basis's columns c0 and c1.
	rotation.resize((count + 1) * 6);
	for (size_t i = 0; i <= count; i++)
		for (int j = 0; j < 6; j++) rotation.ptr[i * 6 + j] = float(d[i * BODY + cube_layout::ROTATION + j]);
	// Per cube: its position less the floor's (a small difference, so float holds it) and its height over the floor's
	// top, which lies the floor's half thickness (params[9]) above its centre.
	const double *fl = d + count * BODY;
	const double floorHalf = lean_float_array_cptr(paramArray)[9];
	floorIn.resize(count * 4 + 1);
	for (size_t i = 0; i < count; i++) {
		for (int j = 0; j < 3; j++) floorIn.ptr[i * 4 + j] = float(cube_layout::cellDelta(fl, d + i * BODY, j));
		floorIn.ptr[i * 4 + 3] = float(cube_layout::cellDelta(fl, d + i * BODY, 1) - floorHalf);
	}
	const int32_t *oldF;
	if (lean_sarray_size(oldFloor) >= count * 2 * sizeof(int32_t)) {
		oldF = reinterpret_cast<const int32_t *>(lean_sarray_cptr(oldFloor));
	} else {
		oldFloorEmpty.resize(count * 2 + 1);
		for (size_t i = 0; i < count * 2; i++) oldFloorEmpty.ptr[i] = 0;
		oldF = oldFloorEmpty.ptr;
	}
	// Last step's manifold buckets (offsets per body, then entries) when they are of this many cubes; a reset
	// starts empty.
	const size_t oldInts = lean_sarray_size(oldManifolds) / sizeof(int32_t);
	const bool oldValid = oldInts >= count + 2 &&
		size_t(reinterpret_cast<const int32_t *>(lean_sarray_cptr(oldManifolds))[count + 1]) * 3 + count + 2 == oldInts;
	lean_object *floors = lean_alloc_sarray(1, count * 2 * sizeof(int32_t), count * 2 * sizeof(int32_t));
	float *old = reinterpret_cast<float *>(lean_sarray_cptr(oldRecords));
	lean_object *records = lean_alloc_sarray(1, 0, most * CONTACT * sizeof(float));
	float *out = reinterpret_cast<float *>(lean_sarray_cptr(records));
	sizes.resize(8);
	for (int j = 0; j < 8; j++) sizes.ptr[j] = 0;
	sizes.ptr[0] = int32_t(npairs);
	sizes.ptr[1] = int32_t(count);
	sizes.ptr[2] = oldValid ? 1 : 0;
	sizes.ptr[3] = 0;
	const double *p = lean_float_array_cptr(paramArray);
	params.resize(13);
	for (int j = 0; j < 13; j++) params.ptr[j] = float(p[j]);
	// Spike knobs for the MuJoCo oracle: AVBD_MARGIN_UM the detection margin, AVBD_REST_UM the rest depth.
	for (auto [name, slot] : {std::pair{"AVBD_MARGIN_UM", 0}, std::pair{"AVBD_REST_UM", 12}})
		if (const char *text = getenv(name); text && *text) {
			int micro = 0;
			while (*text >= '0' && *text <= '9') micro = micro * 10 + (*text++ - '0');
			params.ptr[slot] = float(micro) * 1e-6f;
		}
	if (const char *alpha = getenv("AVBD_ALPHA_MILLI"); alpha && *alpha) {
		int milli = 0;
		while (*alpha >= '0' && *alpha <= '9') milli = milli * 10 + (*alpha++ - '0');
		params.ptr[3] = float(milli) / 1000.0f;
	}
	// Each cube's speculative reach over the floor.
	speculate.resize(count + 1);
	for (size_t i = 0; i < count; i++)
		speculate.ptr[i] = float(floorSpeculation(d + i * BODY, p[7], p[10], p[11]) + shove.ptr[i]);
	ContactsGlobalParams_0 g{{request.ptr, request.n}, {range.ptr, range.n},
		{rotation.ptr, (count + 1) * 6}, {old, oldContacts * CONTACT}, {out, most * CONTACT},
		{sizes.ptr, sizes.n}, {params.ptr, params.n}, {reinterpret_cast<Vector<float, 4> *>(floorIn.ptr), count},
		{const_cast<int32_t *>(oldF), count * 2}, {reinterpret_cast<int32_t *>(lean_sarray_cptr(floors)), count * 2},
		{pairIds.ptr, pairIds.n}, {reinterpret_cast<Vector<float, 4> *>(pairIn.ptr), npairs + 1},
		{const_cast<int32_t *>(reinterpret_cast<const int32_t *>(lean_sarray_cptr(oldManifolds))), oldInts},
		{newMan.ptr, newMan.n}, {poly.ptr, poly.n}, {manOut.ptr, manOut.n}, {manCur.ptr, manCur.n},
		{speculate.ptr, speculate.n}};
	ComputeVaryingInput v{};
	v.endGroupID = {1, 1, 1};
	// The narrowphase appends in pair order on one core; the records are one per request, so they split over the
	// cores (avbd_parallel_for) and land in the same slots whatever the core count.
	if (cores <= 1) {
		sizes.ptr[4] = 1;
		contacts_main_0(&v, nullptr, &g);
	} else {
		// Pairs over the cores into fixed slots (4 per pair), each core with its own clipping scratch; then
		// compacted here in pair order, which is the order the one-core pass appends in.
		avbd_parallel_for(int(npairs), [](void *context, int lo, int hi, int worker) {
			ContactsGlobalParams_0 mine = *static_cast<ContactsGlobalParams_0 *>(context);
			int32_t local[8];
			for (int j = 0; j < 8; j++) local[j] = mine.sizes_0[j];
			local[4] = 3;
			local[5] = lo;
			local[6] = hi;
			mine.sizes_0 = {local, 8};
			mine.poly_0 = {mine.poly_0.data + 160 * worker, 160};
			ComputeVaryingInput input{};
			input.endGroupID = {1, 1, 1};
			contacts_main_0(&input, nullptr, &mine);
		}, &g);
		int32_t nreq = 0, nman = 0;
		for (size_t pi = 0; pi < npairs; pi++) {
			const int32_t added = newMan.ptr[pi * 4 + 3];
			if (added == 0) continue;
			const int32_t a = newMan.ptr[pi * 4], b = newMan.ptr[pi * 4 + 1];
			const int32_t from = int32_t(pi * 4);
			if (from != nreq) {
				memmove(request.ptr + size_t(nreq) * KREQUEST, request.ptr + size_t(from) * KREQUEST,
					size_t(added) * KREQUEST * sizeof(float));
				memmove(range.ptr + size_t(nreq) * 2, range.ptr + size_t(from) * 2, size_t(added) * 2 * sizeof(int32_t));
			}
			newMan.ptr[nman * 4] = a;
			newMan.ptr[nman * 4 + 1] = b;
			newMan.ptr[nman * 4 + 2] = nreq;
			newMan.ptr[nman * 4 + 3] = added;
			nman++;
			nreq += added;
		}
		sizes.ptr[0] = nreq;
		sizes.ptr[3] = nman;
		sizes.ptr[4] = 4;
		contacts_main_0(&v, nullptr, &g);
	}
	avbd_parallel_for(sizes.ptr[0], [](void *context, int lo, int hi, int) {
		ContactsGlobalParams_0 mine = *static_cast<ContactsGlobalParams_0 *>(context);
		int32_t local[8];
		for (int j = 0; j < 8; j++) local[j] = mine.sizes_0[j];
		local[4] = 2;
		local[5] = lo;
		local[6] = hi;
		mine.sizes_0 = {local, 8};
		ComputeVaryingInput input{};
		input.endGroupID = {1, 1, 1};
		contacts_main_0(&input, nullptr, &mine);
	}, &g);
	lean_to_sarray(records)->m_size = size_t(sizes.ptr[0]) * CONTACT * sizeof(float);
	// The kernel bucketed this step's manifolds by body a (a counting sort): offsets per body, then entries.
	const size_t manInts = count + 2 + size_t(sizes.ptr[3]) * 3;
	lean_object *manifolds = lean_alloc_sarray(1, manInts * sizeof(int32_t), manInts * sizeof(int32_t));
	memcpy(lean_sarray_cptr(manifolds), manOut.ptr, manInts * sizeof(int32_t));
	lean_object *rest = lean_alloc_ctor(0, 2, 0);
	lean_ctor_set(rest, 0, floors);
	lean_ctor_set(rest, 1, manifolds);
	timespec profileEnd;
	clock_gettime(CLOCK_MONOTONIC, &profileEnd);
	avbd_profile_contacts((profileEnd.tv_sec - profileStart.tv_sec) + (profileEnd.tv_nsec - profileStart.tv_nsec) * 1e-9);
	lean_object *triple = lean_alloc_ctor(0, 2, 0);
	lean_ctor_set(triple, 0, records);
	lean_ctor_set(triple, 1, rest);
	return triple;
}

// The first n doubles of a FloatArray, copied in one go (Lean's FloatArray has no extract), with room for capacity
// doubles so the requests pushed after them do not regrow it.
extern "C" lean_obj_res cube_float_prefix(b_lean_obj_arg s, size_t n, size_t capacity) {
	lean_object *r = lean_alloc_sarray(sizeof(double), n, capacity < n ? n : capacity);
	memcpy(lean_float_array_cptr(r), lean_float_array_cptr(s), n * sizeof(double));
	return r;
}

// The state digest (FNV-style mix over each body's 13 state doubles) and the packet's body records, written in
// one pass rather than a byte at a time.
static inline uint64_t cube_mix(uint64_t hash, uint64_t bits) {
	uint64_t h = (hash ^ bits) * 0x100000001b3ull;
	return h ^ (h >> 29);
}

extern "C" uint64_t cube_digest(b_lean_obj_arg state, size_t count, size_t stride) {
	const double *d = lean_float_array_cptr(state);
	uint64_t hash = 0x9e3779b97f4a7c15ull;
	for (size_t i = 0; i < count; i++)
	{
		// Position, rotation basis, velocity and spin: the whole moving state of the body.
		for (size_t k = 0; k < cube_layout::SPIN + 3; k++) {
			uint64_t bits;
			memcpy(&bits, d + i * stride + k, 8);
			hash = cube_mix(hash, bits);
		}
		// The cell, only when it is not the origin's, so scenes near the origin keep their digests.
		for (size_t k = 0; k < 3; k++)
			if (d[i * stride + CELL + k] != 0) {
				uint64_t bits;
				memcpy(&bits, d + i * stride + CELL + k, 8);
				hash = cube_mix(hash, bits ^ (k + 1));
			}
	}
	return hash;
}

// The ABI's unit quaternion {w, x, y, z} (w >= 0) of a rotation given as the 6D basis's columns c0 and c1 (Shepperd):
// netphysd's pose record carries a quaternion; the engine holds none.
static void basisToQuaternion(const double *c0, const double *c1, double *q) {
	const double c2[3] = {c0[1] * c1[2] - c0[2] * c1[1], c0[2] * c1[0] - c0[0] * c1[2], c0[0] * c1[1] - c0[1] * c1[0]};
	const double m00 = c0[0], m10 = c0[1], m20 = c0[2], m01 = c1[0], m11 = c1[1], m21 = c1[2];
	const double m02 = c2[0], m12 = c2[1], m22 = c2[2];
	const double trace = m00 + m11 + m22;
	double w, x, y, z;
	if (trace > 0) {
		const double s = 2.0 * std::sqrt(trace + 1.0);
		w = 0.25 * s; x = (m21 - m12) / s; y = (m02 - m20) / s; z = (m10 - m01) / s;
	} else if (m00 > m11 && m00 > m22) {
		const double s = 2.0 * std::sqrt(1.0 + m00 - m11 - m22);
		w = (m21 - m12) / s; x = 0.25 * s; y = (m01 + m10) / s; z = (m02 + m20) / s;
	} else if (m11 > m22) {
		const double s = 2.0 * std::sqrt(1.0 + m11 - m00 - m22);
		w = (m02 - m20) / s; x = (m01 + m10) / s; y = 0.25 * s; z = (m12 + m21) / s;
	} else {
		const double s = 2.0 * std::sqrt(1.0 + m22 - m00 - m11);
		w = (m10 - m01) / s; x = (m02 + m20) / s; y = (m12 + m21) / s; z = 0.25 * s;
	}
	const double scale = (w < 0 ? -1.0 : 1.0) / std::sqrt(w * w + x * x + y * y + z * z);
	q[0] = w * scale; q[1] = x * scale; q[2] = y * scale; q[3] = z * scale;
}

extern "C" lean_obj_res cube_emit_bodies(lean_obj_arg bytes, b_lean_obj_arg state, size_t count, size_t stride,
		b_lean_obj_arg flags) {
	size_t n = lean_sarray_size(bytes), m = n + 64 * count;
	lean_object *r = lean_alloc_sarray(1, m, m);
	uint8_t *t = lean_sarray_cptr(r);
	memcpy(t, lean_sarray_cptr(bytes), n);
	lean_dec(bytes);
	const double *d = lean_float_array_cptr(state);
	for (size_t i = 0; i < count; i++) {
		const double *b = d + i * stride;
		double rec[7] = {b[CELL] + b[0], b[CELL + 1] + b[1], b[CELL + 2] + b[2]};
		basisToQuaternion(b + cube_layout::ROTATION, b + cube_layout::ROTATION + 3, rec + 3);
		uint32_t tail[2] = {uint32_t(i + 1), lean_unbox_uint32(lean_array_get_core(flags, i))};
		memcpy(t + n + 64 * i, rec, 56);
		memcpy(t + n + 64 * i + 56, tail, 8);
	}
	return r;
}

// The oracle's view of the records: appended to the body state as doubles, and read back from it as floats.
extern "C" lean_obj_res cube_append_records(lean_obj_arg state, b_lean_obj_arg records) {
	size_t n = lean_sarray_size(state), m = lean_sarray_size(records) / sizeof(float);
	lean_object *r = lean_alloc_sarray(sizeof(double), n + m, n + m);
	double *t = lean_float_array_cptr(r);
	memcpy(t, lean_float_array_cptr(state), n * sizeof(double));
	lean_dec(state);
	const float *f = reinterpret_cast<const float *>(lean_sarray_cptr(records));
	for (size_t i = 0; i < m; i++) t[n + i] = double(f[i]);
	return r;
}

extern "C" lean_obj_res cube_records_of(b_lean_obj_arg state, size_t start, size_t n) {
	lean_object *r = lean_alloc_sarray(1, n * sizeof(float), n * sizeof(float));
	float *f = reinterpret_cast<float *>(lean_sarray_cptr(r));
	const double *d = lean_float_array_cptr(state) + start;
	for (size_t i = 0; i < n; i++) f[i] = float(d[i]);
	return r;
}

// Carries each body's whole metres past cube_layout::CARRY into its cell (reset and the Lean oracle's step).
extern "C" lean_obj_res cube_carry_cells(lean_obj_arg state, size_t bodies) {
	lean_object *s = lean_is_exclusive(state) ? state : lean_copy_float_array(state);
	double *d = lean_float_array_cptr(s);
	for (size_t i = 0; i < bodies; i++) cube_layout::carry(d + i * BODY);
	return s;
}

namespace {
Grow<int64_t> gridCell;
Grow<double> gridExtra;
Grow<int32_t> gridBucket, gridCursor, gridBodies, gridParent, pairA, pairB, pairTmpA, pairTmpB, pairCount;

int32_t findRoot(int32_t i) {
	while (gridParent.ptr[i] != i) i = gridParent.ptr[i] = gridParent.ptr[gridParent.ptr[i]];
	return i;
}

// The island union keeps the smaller root, so every island's representative is its smallest body (the wire's flags).
void unite(int32_t a, int32_t b) {
	int32_t ra = findRoot(a), rb = findRoot(b);
	if (ra < rb) gridParent.ptr[rb] = ra;
	else if (rb < ra) gridParent.ptr[ra] = rb;
}

// A grid cell is 2^19 um (0.52 m, wider than either reach) of the exact Int64-micrometre position, unclamped.
constexpr int GRID_SHIFT = 19;

// A cell's bucket: netphysd's positional Morton interleave (NetphysKeys.h morton3D) of the low 10 bits of each cell
// coordinate, so neighbouring cells take neighbouring buckets.
size_t cellBucket(const int64_t *c) {
	return netphys::keys::positional::morton3D(uint32_t(c[0]) & 1023u, uint32_t(c[1]) & 1023u, uint32_t(c[2]) & 1023u);
}
} // namespace

// The broadphase: a uniform grid of 2^19-um cells, filled by counting sort over Morton buckets, so each body meets
// only the bodies of its 27 neighbouring cells: linear in the bodies. Cell coordinates come from the exact
// Int64-micrometre position (the body's cell metres times a million plus its local micrometres), over the whole
// wire range. Returns the
// candidate contact pairs (packed a * 65536 + b, a < b, in (a, b) order) and each cube's
// island representative.
extern "C" lean_obj_res cube_broadphase(b_lean_obj_arg state, size_t count, double reach, double islandReach, double bound,
		double dt) {
	const double *d = lean_float_array_cptr(state);
	size_t buckets = 16;
	while (buckets < count * 2 && buckets < (size_t(1) << 30)) buckets *= 2;
	gridCell.resize(count * 3 + 3);
	gridBucket.resize(buckets + 1);
	gridCursor.resize(buckets + 1);
	gridBodies.resize(count + 1);
	gridParent.resize(count + 1);
	gridExtra.resize(count + 1);
	double maxExtra = 0;
	for (size_t i = 0; i < count; i++) {
		gridExtra.ptr[i] = sweepReach(d + i * BODY, dt) + spinReach(d + i * BODY, bound, dt);
		if (gridExtra.ptr[i] > maxExtra) maxExtra = gridExtra.ptr[i];
		const double *b = d + i * BODY;
		for (int axis = 0; axis < 3; axis++) {
			// 128-bit, since a cell at the Int64 limit plus its local part can step past it.
			// The local part is under 2^11 m, so its micrometres fit an int64 and floor is a truncation and a step.
			const double local = b[axis] * 1e6;
			int64_t localUm = int64_t(local);
			localUm -= double(localUm) > local;
			__int128 um = __int128(int64_t(b[CELL + axis])) * 1000000 + localUm;
			gridCell.ptr[i * 3 + axis] = int64_t(um >> GRID_SHIFT);
		}
		gridParent.ptr[i] = int32_t(i);
	}
	// Counting sort of the bodies by bucket, in body order within a bucket.
	for (size_t k = 0; k <= buckets; k++) gridBucket.ptr[k] = 0;
	for (size_t i = 0; i < count; i++) gridBucket.ptr[(cellBucket(gridCell.ptr + i * 3) & (buckets - 1)) + 1]++;
	for (size_t k = 0; k < buckets; k++) gridBucket.ptr[k + 1] += gridBucket.ptr[k];
	for (size_t k = 0; k <= buckets; k++) gridCursor.ptr[k] = gridBucket.ptr[k];
	for (size_t i = 0; i < count; i++) gridBodies.ptr[gridCursor.ptr[cellBucket(gridCell.ptr + i * 3) & (buckets - 1)]++] = int32_t(i);
	// The ring of cells to scan: wide enough for the fastest pair's reach (1 at rest), at most 8.
	const double cellSize = double(int64_t(1) << GRID_SHIFT) * 1e-6;
	int ring = int(std::ceil((reach + 2 * maxExtra) / cellSize));
	if (ring < 1) ring = 1;
	if (ring > 8) ring = 8;
	const int span = 2 * ring + 1, cells = span * span * span, centre = cells / 2;
	size_t npairs = 0;
	pairA.resize(count * 8 + 64);
	pairB.resize(count * 8 + 64);
	using netphys::keys::positional::part1by2;
	for (size_t a = 0; a < count; a++) {
		const int64_t *ca = gridCell.ptr + a * 3;
		// Each axis spread once per offset; a cell's Morton bucket is then three ors (morton3D's layout).
		uint32_t spread[3][17];
		for (int axis = 0; axis < 3; axis++)
			for (int o = 0; o < span; o++) spread[axis][o] = part1by2(uint32_t(ca[axis] + o - ring) & 1023u) << (2 - axis);
		// The half shell: the body's own cell and the neighbours after it, so each pair of cells meets once.
		for (int n = centre; n < cells; n++) {
			const int ox = n % span, oy = n / span % span, oz = n / (span * span);
			const int64_t c[3] = {ca[0] + ox - ring, ca[1] + oy - ring, ca[2] + oz - ring};
			const size_t k = (spread[0][ox] | spread[1][oy] | spread[2][oz]) & (buckets - 1);
			for (int32_t e = gridBucket.ptr[k]; e < gridBucket.ptr[k + 1]; e++) {
				size_t b = size_t(gridBodies.ptr[e]);
				const int64_t *cb = gridCell.ptr + b * 3;
				if ((n == centre && b <= a) || cb[0] != c[0] || cb[1] != c[1] || cb[2] != c[2]) continue;
				const size_t lo = a < b ? a : b, hi = a < b ? b : a;
				const double *pa = d + lo * BODY, *pb = d + hi * BODY;
				// The widest this pair's reach can be (both bodies' full sweeps); the closing speed decides below.
				const double reachBound = reach + gridExtra.ptr[a] + gridExtra.ptr[b];
				const double wide = reachBound > islandReach ? reachBound : islandReach;
				// Lazily, axis by axis: most candidates of a dense pile lie outside both reaches.
				const double dx = cube_layout::cellDelta(pa, pb, 0);
				if (!(std::fabs(dx) < wide)) continue;
				const double dy = cube_layout::cellDelta(pa, pb, 1);
				if (std::fabs(dy) > wide) continue;
				const double dz = cube_layout::cellDelta(pa, pb, 2);
				if (std::fabs(dz) > wide) continue;
				if (std::fabs(dx) < islandReach && std::fabs(dy) < islandReach && std::fabs(dz) < islandReach)
					unite(int32_t(lo), int32_t(hi));
				const double pairReach = reach + pairSpeculation(pa, pb, dx, dy, dz, bound, dt);
				if (std::fabs(dx) < pairReach && dx * dx + dy * dy + dz * dz <= pairReach * pairReach) {
					unite(int32_t(lo), int32_t(hi));
					if (npairs == pairA.n) {
						pairA.resize(npairs * 2 + 64);
						pairB.resize(npairs * 2 + 64);
					}
					pairA.ptr[npairs] = int32_t(lo);
					pairB.ptr[npairs] = int32_t(hi);
					npairs++;
				}
			}
		}
	}
	// Gauss-Seidel depends on the pair order and the grid cells move with the origin, so the pairs go to canonical
	// (a, b) order: a stable counting sort by b, then by a (a radix sort with digits b and a).
	pairTmpA.resize(pairA.n);
	pairTmpB.resize(pairB.n);
	pairCount.resize(count + 1);
	for (int pass = 0; pass < 2; pass++) {
		const int32_t *digit = pass == 0 ? pairB.ptr : pairA.ptr;
		for (size_t k = 0; k <= count; k++) pairCount.ptr[k] = 0;
		for (size_t e = 0; e < npairs; e++) pairCount.ptr[digit[e] + 1]++;
		for (size_t k = 0; k < count; k++) pairCount.ptr[k + 1] += pairCount.ptr[k];
		for (size_t e = 0; e < npairs; e++) {
			int32_t slot = pairCount.ptr[digit[e]]++;
			pairTmpA.ptr[slot] = pairA.ptr[e];
			pairTmpB.ptr[slot] = pairB.ptr[e];
		}
		std::swap(pairA, pairTmpA);
		std::swap(pairB, pairTmpB);
	}
	lean_object *pairs = lean_alloc_array(npairs, npairs);
	for (size_t e = 0; e < npairs; e++)
		lean_array_set_core(pairs, e, lean_box(size_t(pairA.ptr[e]) * 65536 + size_t(pairB.ptr[e])));
	lean_object *island = lean_alloc_array(count, count);
	for (size_t i = 0; i < count; i++) lean_array_set_core(island, i, lean_box(size_t(findRoot(int32_t(i)))));
	lean_object *result = lean_alloc_ctor(0, 2, 0);
	lean_ctor_set(result, 0, pairs);
	lean_ctor_set(result, 1, island);
	return result;
}

// netphysd sends a held cube's hand as hold samples (a grab, then pushes) and expects the guest to dead-reckon
// the hand between them, as mjc_world_guest.c does, with the same shared header. The tracks are guest memory,
// so netphysd's world checkpoint carries them.
#include "fdbserver/netphys/netphys_hand_track.h"
#include "fdbserver/netphys/netphys_rotation_codes.h"

static NetphysHandTrack g_hand_tracks[256];
static uint8_t g_hand_tracked[256];

static uint32_t read_u32_le(const uint8_t *p_bytes) {
	return uint32_t(p_bytes[0]) | uint32_t(p_bytes[1]) << 8 | uint32_t(p_bytes[2]) << 16 | uint32_t(p_bytes[3]) << 24;
}

// v turned about the unit axis k by the angle with this cosine and sine (Rodrigues).
static void rodrigues(const double *k, const double *v, double c, double s, double *out) {
	const double kv = k[0] * v[0] + k[1] * v[1] + k[2] * v[2];
	const double cross[3] = {k[1] * v[2] - k[2] * v[1], k[2] * v[0] - k[0] * v[2], k[0] * v[1] - k[1] * v[0]};
	for (int axis = 0; axis < 3; axis++) out[axis] = v[axis] * c + cross[axis] * s + k[axis] * kv * (1.0 - c);
}

// The packet's three rotation codes (netphys_rotation_codes.h) as the 6D basis's columns c0 and c1: the twist about
// +Y first, then the swing, the rotation vector (x, 0, z).
static void rotationCodesToBasis(const int16_t *codes, double *c0, double *c1) {
	const double swingX = codes[0] / NETPHYS_SWING_CODES_PER_RADIAN, swingZ = codes[1] / NETPHYS_SWING_CODES_PER_RADIAN;
	const double twist = codes[2] / NETPHYS_TWIST_CODES_PER_RADIAN;
	const double twisted0[3] = {std::cos(twist), 0.0, -std::sin(twist)}, twisted1[3] = {0.0, 1.0, 0.0};
	const double angle = std::sqrt(swingX * swingX + swingZ * swingZ);
	if (angle < 1e-12) {
		for (int axis = 0; axis < 3; axis++) { c0[axis] = twisted0[axis]; c1[axis] = twisted1[axis]; }
		return;
	}
	const double k[3] = {swingX / angle, 0.0, swingZ / angle};
	rodrigues(k, twisted0, std::cos(angle), std::sin(angle), c0);
	rodrigues(k, twisted1, std::cos(angle), std::sin(angle), c1);
}

// Applies the tick's ops to the hand tracks and returns TARGET doubles per cube: 1 when tracked, then the hand's
// position (metres) and rotation (the basis's columns c0, c1). Called once per tick, before the ops are applied.
extern "C" lean_obj_res cube_hold_targets(b_lean_obj_arg p_input, size_t p_count) {
	size_t count = p_count < 256 ? p_count : 256;
	for (size_t i = 0; i < count; i++)
		if (g_hand_tracked[i])
			netphys_hand_track_tick(&g_hand_tracks[i]);
	const uint8_t *input = lean_sarray_cptr(p_input);
	size_t size = lean_sarray_size(p_input);
	if (size >= 8 && read_u32_le(input) == 0x3149504Eu) {
		size_t ops = read_u32_le(input + 4);
		if (ops > (size - 8) / 64)
			ops = (size - 8) / 64;
		for (size_t k = 0; k < ops; k++) {
			const uint8_t *op = input + 8 + 64 * k;
			uint32_t code = read_u32_le(op), gid = read_u32_le(op + 4);
			if (code == 2) {
				memset(g_hand_tracked, 0, sizeof g_hand_tracked);
				break;
			}
			if (gid < 1 || gid > count)
				continue;
			size_t i = gid - 1;
			NetphysMotionSample sample;
			switch (code) {
			case 0:
			case 1:
				g_hand_tracked[i] = 0;
				break;
			case NETPHYS_WORLD_OP_HOLD_SAMPLE:
				switch (netphys_hold_sample_read(op + 8, &sample)) {
				case NETPHYS_HOLD_SAMPLE_GRAB:
					netphys_hand_track_grab(&g_hand_tracks[i], &sample);
					g_hand_tracked[i] = 1;
					break;
				case NETPHYS_HOLD_SAMPLE_PUSH:
					if (!g_hand_tracked[i]) {
						netphys_hand_track_grab(&g_hand_tracks[i], &sample);
						g_hand_tracked[i] = 1;
					}
					netphys_hand_track_correct(&g_hand_tracks[i], &sample);
					break;
				default:
					break;
				}
				break;
			default:
				break;
			}
		}
	}
	// TARGET per cube (tracked flag, position, rotation), then each hand's speed in m/s (holdPoses drives no faster).
	constexpr size_t TARGET = cube_layout::TARGET;
	lean_object *result = lean_alloc_sarray(sizeof(double), p_count * (TARGET + 1), p_count * (TARGET + 1));
	double *targets = lean_float_array_cptr(result);
	memset(targets, 0, p_count * (TARGET + 1) * sizeof(double));
	for (size_t i = 0; i < count; i++) {
		if (!g_hand_tracked[i])
			continue;
		NetphysMotionSample hand;
		netphys_hand_track_predict(&g_hand_tracks[i], &hand);
		targets[i * TARGET] = 1.0;
		for (int axis = 0; axis < 3; axis++)
			targets[i * TARGET + 1 + axis] = double(hand.positionMicrometres[axis]) / 1e6;
		rotationCodesToBasis(hand.rotationCodes, targets + i * TARGET + 4, targets + i * TARGET + 7);
		double squared = 0.0;
		for (int axis = 0; axis < 3; axis++) {
			const double metresPerSecond = netphys_velocity_um_per_tick_from_code(hand.velocityCodes[axis]) * 1e-6 * 64.0;
			squared += metresPerSecond * metresPerSecond;
		}
		targets[p_count * TARGET + i] = std::sqrt(squared);
	}
	return result;
}

// Island sleep: the solver runs on the awake bodies only. Gather builds that compact world (awake bodies in order, then
// the floor) and last step's records, floor ranges and manifolds in its indices; scatter writes the step back. Sleeping
// bodies keep their pose with zero velocity and have no contacts; an island that wakes starts its contacts cold.
namespace {
// A growable array on malloc: leanc links no libstdc++, so std::vector's length_error is unresolved.
template <typename T> struct Buf {
	T *ptr = nullptr;
	size_t n = 0, cap = 0;
	Buf() = default;
	Buf(size_t count, T value) { assign(count, value); }
	Buf(const Buf &o) { for (size_t i = 0; i < o.n; i++) push_back(o.ptr[i]); }
	Buf &operator=(Buf &&o) { std::swap(ptr, o.ptr); std::swap(n, o.n); std::swap(cap, o.cap); return *this; }
	~Buf() { free(ptr); }
	void reserve(size_t want) {
		if (want <= cap) return;
		cap = want < 16 ? 16 : want * 2;
		ptr = static_cast<T *>(realloc(ptr, cap * sizeof(T)));
	}
	void push_back(T value) { reserve(n + 1); ptr[n++] = value; }
	void append(const T *first, size_t count) { reserve(n + count); memcpy(ptr + n, first, count * sizeof(T)); n += count; }
	void assign(size_t count, T value) { n = 0; reserve(count); for (size_t i = 0; i < count; i++) ptr[i] = value; n = count; }
	void clear() { n = 0; }
	bool empty() const { return n == 0; }
	size_t size() const { return n; }
	T *data() { return ptr; }
	const T *data() const { return ptr; }
	T &operator[](size_t i) { return ptr[i]; }
	const T &operator[](size_t i) const { return ptr[i]; }
};

lean_object *pairOf(lean_object *a, lean_object *b) {
	lean_object *p = lean_alloc_ctor(0, 2, 0);
	lean_ctor_set(p, 0, a);
	lean_ctor_set(p, 1, b);
	return p;
}

lean_object *intBytes(const Buf<int32_t> &v) {
	lean_object *o = lean_alloc_sarray(1, v.size() * 4, v.size() * 4);
	if (!v.empty()) memcpy(lean_sarray_cptr(o), v.data(), v.size() * 4);
	return o;
}

// Map of every body (and the floor, last) from one numbering to the other; -1 for a sleeping body.
struct SleepMap {
	Buf<int32_t> toCompact, toGlobal;
	SleepMap(const uint8_t *awake, size_t count) : toCompact(count + 1, -1) {
		for (size_t i = 0; i < count; i++)
			if (awake[i]) { toCompact[i] = int32_t(toGlobal.size()); toGlobal.push_back(int32_t(i)); }
		toCompact[count] = int32_t(toGlobal.size());
		toGlobal.push_back(int32_t(count));
	}
	size_t compactCount() const { return toGlobal.size() - 1; }
};

// Records whose two ends both map, renumbered, plus the old-to-new record index (-1 dropped).
size_t remapRecords(const float *in, size_t n, const Buf<int32_t> &map, Buf<float> &out,
		Buf<int32_t> &recordMap) {
	recordMap.assign(n, -1);
	out.clear();
	size_t kept = 0;
	for (size_t c = 0; c < n; c++) {
		const float *r = in + c * CONTACT;
		const size_t a = size_t(r[0]), b = size_t(r[1]);
		if (a >= map.size() || b >= map.size() || map[a] < 0 || map[b] < 0) continue;
		recordMap[c] = int32_t(kept++);
		out.append(r, CONTACT);
		out[out.size() - CONTACT] = float(map[a]);
		out[out.size() - CONTACT + 1] = float(map[b]);
	}
	return kept;
}

// Manifold buckets (offsets per body over fromCount + 2, then (b, first, count)) renumbered to toCount bodies.
Buf<int32_t> remapManifolds(const int32_t *in, size_t ints, size_t fromCount, size_t toCount,
		const Buf<int32_t> &bodyMap, const Buf<int32_t> &recordMap) {
	Buf<int32_t> out(toCount + 2, 0);
	if (ints < fromCount + 2 || size_t(in[fromCount + 1]) * 3 + fromCount + 2 != ints) return Buf<int32_t>();

	Buf<int32_t> entries;
	for (size_t a = 0; a < fromCount; a++) {
		if (bodyMap[a] < 0) continue;
		for (int32_t m = in[a]; m < in[a + 1]; m++) {
			const int32_t *e = in + fromCount + 2 + size_t(m) * 3;
			const int32_t b = size_t(e[0]) < bodyMap.size() ? bodyMap[size_t(e[0])] : -1;
			const int32_t first = recordMap.empty() ? e[1] : (size_t(e[1]) < recordMap.size() ? recordMap[size_t(e[1])] : -1);
			if (b < 0 || first < 0) continue;
			out[size_t(bodyMap[a]) + 1]++;
			entries.push_back(b);
			entries.push_back(first);
			entries.push_back(e[2]);
		}
	}
	for (size_t i = 0; i <= toCount; i++) out[i + 1] += out[i];
	out.append(entries.data(), entries.size());
	return out;
}

Buf<int32_t> remapFloor(const int32_t *in, size_t ints, size_t fromCount, size_t toCount,
		const Buf<int32_t> &bodyMap, const Buf<int32_t> &recordMap) {
	Buf<int32_t> out(toCount * 2, 0);
	if (ints < fromCount * 2) return out;
	for (size_t i = 0; i < fromCount; i++) {
		if (bodyMap[i] < 0 || in[i * 2 + 1] == 0) continue;
		const int32_t first = recordMap.empty() ? in[i * 2] : (size_t(in[i * 2]) < recordMap.size() ? recordMap[size_t(in[i * 2])] : -1);
		if (first < 0) continue;
		out[size_t(bodyMap[i]) * 2] = first;
		out[size_t(bodyMap[i]) * 2 + 1] = in[i * 2 + 1];
	}
	return out;
}
} // namespace

extern "C" lean_obj_res cube_sleep_gather(b_lean_obj_arg state, b_lean_obj_arg records, b_lean_obj_arg floor,
		b_lean_obj_arg manifolds, b_lean_obj_arg awake, size_t count) {
	const SleepMap map(lean_sarray_cptr(awake), count);
	const size_t compactCount = map.compactCount();
	lean_object *cs = lean_alloc_sarray(sizeof(double), (compactCount + 1) * BODY, (compactCount + 1) * BODY);
	const double *d = lean_float_array_cptr(state);
	for (size_t c = 0; c <= compactCount; c++)
		memcpy(lean_float_array_cptr(cs) + c * BODY, d + size_t(map.toGlobal[c]) * BODY, BODY * sizeof(double));
	Buf<float> kept;
	Buf<int32_t> recordMap;
	const size_t n = lean_sarray_size(records) / (CONTACT * sizeof(float));
	const size_t k = remapRecords(reinterpret_cast<const float *>(lean_sarray_cptr(records)), n, map.toCompact, kept, recordMap);
	lean_object *rec = lean_alloc_sarray(1, k * CONTACT * 4, k * CONTACT * 4);
	if (k) memcpy(lean_sarray_cptr(rec), kept.data(), k * CONTACT * 4);
	const auto *fl = reinterpret_cast<const int32_t *>(lean_sarray_cptr(floor));
	const auto *mf = reinterpret_cast<const int32_t *>(lean_sarray_cptr(manifolds));
	lean_object *f = intBytes(remapFloor(fl, lean_sarray_size(floor) / 4, count, compactCount, map.toCompact, recordMap));
	lean_object *m = intBytes(remapManifolds(mf, lean_sarray_size(manifolds) / 4, count, compactCount, map.toCompact, recordMap));
	return pairOf(cs, pairOf(rec, pairOf(f, m)));
}

extern "C" lean_obj_res cube_sleep_scatter(lean_obj_arg state, b_lean_obj_arg compact, b_lean_obj_arg records,
		b_lean_obj_arg floor, b_lean_obj_arg manifolds, b_lean_obj_arg awake, size_t count) {
	const SleepMap map(lean_sarray_cptr(awake), count);
	const size_t compactCount = map.compactCount();
	lean_object *s = lean_is_exclusive(state) ? state : lean_copy_float_array(state);
	double *d = lean_float_array_cptr(s);
	const double *c = lean_float_array_cptr(compact);
	for (size_t i = 0; i <= compactCount; i++)
		memcpy(d + size_t(map.toGlobal[i]) * BODY, c + i * BODY, BODY * sizeof(double));
	// A sleeper is at rest: no velocity now or last step, so it wakes without a remembered fall.
	for (size_t i = 0; i < count; i++)
		if (map.toCompact[i] < 0) {
			for (size_t j = 0; j < 6; j++) d[i * BODY + cube_layout::VELOCITY + j] = 0.0;
			for (size_t j = 0; j < 3; j++) d[i * BODY + cube_layout::PREVIOUS_VELOCITY + j] = 0.0;
		}
	Buf<float> out;
	Buf<int32_t> recordMap;
	const size_t n = lean_sarray_size(records) / (CONTACT * sizeof(float));
	const Buf<int32_t> toGlobal(map.toGlobal);
	remapRecords(reinterpret_cast<const float *>(lean_sarray_cptr(records)), n, toGlobal, out, recordMap);
	lean_object *rec = lean_alloc_sarray(1, out.size() * 4, out.size() * 4);
	if (!out.empty()) memcpy(lean_sarray_cptr(rec), out.data(), out.size() * 4);
	const Buf<int32_t> none;
	const auto *fl = reinterpret_cast<const int32_t *>(lean_sarray_cptr(floor));
	const auto *mf = reinterpret_cast<const int32_t *>(lean_sarray_cptr(manifolds));
	lean_object *f = intBytes(remapFloor(fl, lean_sarray_size(floor) / 4, compactCount, count, toGlobal, none));
	lean_object *m = intBytes(remapManifolds(mf, lean_sarray_size(manifolds) / 4, compactCount, count, toGlobal, none));
	return pairOf(s, pairOf(rec, pairOf(f, m)));
}

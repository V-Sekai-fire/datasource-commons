// SPDX-License-Identifier: Apache-2.0
// unify_differential [--plant]: the KanrenSlang kernel's unify (runtime/kanren_search.cpp, command 4) against
// microKanren's own recursive unify, written here from the paper over the kernel's heap layout, on random terms.
// Both must extend the substitution with the same bindings in the same order and agree on success; a failed
// unification keeps the old substitution. --plant sets the kernel's planted defect (a pair's rest unified before
// its first), which must make them differ, or this check could not have caught it.
#include "../runtime/kanren_search.cpp"

#include <cstdio>
#include <cstring>

namespace {
enum { TV = 1,
	TI,
	TF,
	TB,
	TS,
	TN,
	TP };
const int VARS = 24, HEAP = 1 << 22;
int32_t H[HEAP], R[64], S[1 << 16], C[16], EV[16], K[16], KV[16], MP[16], OC[1 << 16], W[8], BD[VARS + 8], RS[1 << 16];
uint64_t rng = 0x9e3779b97f4a7c15ull;
uint32_t next() {
	rng ^= rng << 13;
	rng ^= rng >> 7;
	rng ^= rng << 17;
	return (uint32_t)rng;
}
int32_t alloc(int n) {
	const int32_t t = R[0];
	R[0] += n;
	return t;
}
int32_t term(int32_t p_tag, int32_t p_id, int32_t p_lo = 0, int32_t p_hi = 0) {
	const int32_t t = alloc(4);
	H[t] = p_tag;
	H[t + 1] = p_id;
	H[t + 2] = p_lo;
	H[t + 3] = p_hi;
	return t;
}
int32_t vars[VARS];
int32_t random_term(int p_depth) {
	switch (next() % (p_depth > 0 ? 7 : 5)) {
		case 0:
		case 1:
			return vars[next() % VARS]; // a variable, shared across the terms
		case 2:
			return term(TI, 0, (int32_t)(next() % 3), 0); // a small integer
		case 3:
			return term(next() % 2 ? TS : TB, (int32_t)(next() % 2)); // a symbol or a boolean
		case 4:
			return next() % 2 ? term(TN, 0) : term(TF, 0, 0, (int32_t)(next() % 2) << 30); // nil or a float
		default: {
			const int32_t car = random_term(p_depth - 1), cdr = random_term(p_depth - 1);
			return term(TP, 0, car, cdr);
		}
	}
}
// microKanren: walk, then unify with the walked variable side bound, a pair's first before its rest; a variable is
// never bound to a pair that contains it (the occurs check).
int32_t walk(int32_t p_t, int32_t p_s) {
	while (H[p_t] == TV) {
		int32_t b = p_s;
		while (b && H[b] != H[p_t + 1]) {
			b = H[b + 2];
		}
		if (!b) {
			return p_t;
		}
		p_t = H[b + 1];
	}
	return p_t;
}
int32_t ext(int32_t p_s, int32_t p_var, int32_t p_t) {
	const int32_t n = alloc(3);
	H[n] = p_var;
	H[n + 1] = p_t;
	H[n + 2] = p_s;
	return n;
}
bool occurs(int32_t p_var, int32_t p_t, int32_t p_s) {
	p_t = walk(p_t, p_s);
	if (H[p_t] == TV) {
		return H[p_t + 1] == p_var;
	}
	return H[p_t] == TP && (occurs(p_var, H[p_t + 2], p_s) || occurs(p_var, H[p_t + 3], p_s));
}
bool unify(int32_t p_u, int32_t p_v, int32_t *r_s) {
	const int32_t u = walk(p_u, *r_s), v = walk(p_v, *r_s);
	if (H[u] == TV && H[v] == TV && H[u + 1] == H[v + 1]) {
		return true;
	}
	if (H[u] == TV) {
		if (H[v] == TP && occurs(H[u + 1], v, *r_s)) {
			return false;
		}
		*r_s = ext(*r_s, H[u + 1], v);
		return true;
	}
	if (H[v] == TV) {
		if (H[u] == TP && occurs(H[v + 1], u, *r_s)) {
			return false;
		}
		*r_s = ext(*r_s, H[v + 1], u);
		return true;
	}
	if (H[u] != H[v]) {
		return false;
	}
	switch (H[u]) {
		case TI:
		case TF:
			return H[u + 2] == H[v + 2] && H[u + 3] == H[v + 3];
		case TB:
		case TS:
			return H[u + 1] == H[v + 1];
		case TP:
			return unify(H[u + 2], H[v + 2], r_s) && unify(H[u + 3], H[v + 3], r_s);
	}
	return true;
}
// The kernel's substitution (a rerooted version) and the reference's (an association list) are the same when
// every variable is bound to the same term, or unbound in both.
GlobalParams_0 *gp;
ComputeVaryingInput *gin;
bool same(int32_t p_kernel, int32_t p_ref) {
	R[7] = 5;
	R[8] = p_kernel;
	main_0(gin, nullptr, gp);
	for (int v = 0; v < VARS; v++) {
		int32_t b = p_ref;
		while (b && H[b] != v) {
			b = H[b + 2];
		}
		if (BD[v] != (b ? H[b + 1] : 0)) {
			return false;
		}
	}
	return true;
}
} // namespace

int main(int argc, char **argv) {
	const bool plant = argc == 2 && !strcmp(argv[1], "--plant");
	GlobalParams_0 g{};
	g.W_0 = { W, 8 };
	g.H_0 = { H, HEAP };
	g.R_0 = { R, 64 };
	g.S_0 = { S, sizeof S / 4 };
	g.C_0 = { C, 16 };
	g.EV_0 = { EV, 16 };
	g.K_0 = { K, 16 };
	g.KV_0 = { KV, 16 };
	g.MP_0 = { MP, 16 };
	g.OC_0 = { OC, sizeof OC / 4 };
	g.B_0 = { BD, VARS + 8 };
	g.RS_0 = { RS, sizeof RS / 4 };
	R[15] = HEAP;
	R[16] = sizeof S / 4;
	R[17] = R[18] = R[19] = R[20] = 16;
	R[21] = sizeof OC / 4;
	R[22] = VARS + 8;
	R[23] = sizeof RS / 4;
	R[14] = plant ? 2 : 0;
	ComputeVaryingInput in{};
	in.endGroupID = { 1, 1, 1 };
	gp = &g;
	gin = &in;
	R[7] = 1;
	R[8] = 64;
	main_0(&in, nullptr, &g);
	const int32_t base = R[0];
	const int32_t empty = H[R[12]]; // the empty version
	int failures = 0, cases = 0, unified = 0;
	for (int round = 0; round < 2000; round++) {
		R[7] = 5; // back to the empty version before the heap that held the others is reused
		R[8] = empty;
		main_0(&in, nullptr, &g);
		R[0] = base;
		for (int i = 0; i < VARS; i++) {
			vars[i] = term(TV, i);
		}
		int32_t s_kernel = empty, s_ref = 0;
		for (int step = 0; step < 6; step++, cases++) {
			const int32_t a = random_term(3), b = random_term(3);
			int32_t s = s_ref;
			const bool ok = unify(a, b, &s);
			if (ok) {
				s_ref = s; // microKanren keeps the old substitution on failure
			}
			R[7] = 4;
			R[8] = a;
			R[9] = b;
			R[10] = s_kernel;
			main_0(&in, nullptr, &g);
			if (R[11] == 1) {
				s_kernel = R[10];
			}
			unified += ok;
			if ((R[11] == 1) != ok || R[1] != 0 || !same(s_kernel, s_ref)) {
				failures++;
				s_kernel = empty;
				s_ref = 0;
			}
		}
	}
	printf("unify_differential%s: %d cases, %d unified, %d differ\n", plant ? " (planted)" : "", cases, unified, failures);
	return failures != 0;
}

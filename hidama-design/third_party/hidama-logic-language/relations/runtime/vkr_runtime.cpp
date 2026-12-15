/* SPDX-License-Identifier: Apache-2.0
 * vkr_runtime.cpp - the host of the microKanren search over the goal bytecode of vkr.h.
 *
 * The search itself (streams, delayed calls, tabling, the goal interpreter) is the KanrenSlang kernel, written in
 * Lean (slang/KanrenSlang/Search.lean), emitted as Slang and compiled to C++ by slangc (kanren_search.cpp, made by
 * slang/gen.sh). Its heap, registers and stacks are the int arrays below; see Search.lean for their layout and
 * commands. This file loads the program, runs the kernel's commands, prints the answers and plays KHR's event loop.
 *
 * A graph with an event/onTick is a resident guest, as FlowRV's NETPHYS_TICK guests are: event/onStart runs
 * once, then each tick the guest hands its log text to the host through the tick hypercall, receives the
 * tick's times (the host's, never a clock syscall, so a run is deterministic) and runs event/onTick on the
 * first answer's state. Every run, event/onStart's and each tick's, is for `answers` answers. KHR variables persist
 * between ticks in two alternating keep areas of the heap; the rest of the heap and the tables are reset every tick.
 *
 * No exceptions, RTTI or standard library at link time: the RISC-V build talks to FlowRV through write(64),
 * exit(93) and the tick hypercall. VKR_NATIVE builds the same code for the host, reading the program from a file.
 */
#include "kanren_search.cpp"
#include "vkr.h"
typedef unsigned int u32;
typedef unsigned long long u64;
typedef long long i64;
typedef unsigned long usize;

/* ---- host interface ---- */
#ifdef VKR_NATIVE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
static void out_bytes(const char *p_p, usize p_n) {
	fwrite(p_p, 1, p_n, stdout);
}
static void native_stats(void);
static void vkr_exit(int p_code) {
	fflush(stdout);
	native_stats();
	exit(p_code);
}
static unsigned char *vkr_program;
static usize vkr_program_bytes; /* the native build reads a program of any size */
#define VKR_PROGRAM_BYTES vkr_program_bytes
/* The native build plays the host: it prints each tick's text and feeds the next tick's times. */
#define TICKS_PER_SECOND 64u /* the 64 Hz tick rate; one model second = 64 ticks */
static long native_ticks, native_tick;
static long tick_call(const char *p_out, usize p_outlen, unsigned char *p_in, usize p_incap) {
	fwrite(p_out, 1, p_outlen, stdout);
	if (native_tick >= native_ticks || p_incap < 16) {
		return -1;
	}
	double t = native_tick / (double)TICKS_PER_SECOND;
	double dt = native_tick == 0 ? __builtin_nan("") : 1.0 / TICKS_PER_SECOND;
	__builtin_memcpy(p_in, &t, 8);
	__builtin_memcpy(p_in + 8, &dt, 8);
	native_tick++;
	return 16;
}
#else
static long sys3(long p_n, long p_a, long p_b, long p_c) {
	register long a0 __asm__("a0") = p_a;
	register long a1 __asm__("a1") = p_b;
	register long a2 __asm__("a2") = p_c;
	register long a7 __asm__("a7") = p_n;
	__asm__ volatile("ecall" : "+r"(a0) : "r"(a1), "r"(a2), "r"(a7) : "memory");
	return a0;
}
static void out_bytes(const char *p_p, usize p_n) {
	sys3(64, 1, (long)p_p, (long)p_n);
}
static void vkr_exit(int p_code) {
	sys3(93, p_code, 0, 0);
	for (;;) {
	}
}
static long tick_call(const char *p_out, usize p_outlen, unsigned char *p_in, usize p_incap) {
	register long a0 __asm__("a0") = (long)p_out;
	register long a1 __asm__("a1") = (long)p_outlen;
	register long a2 __asm__("a2") = (long)p_in;
	register long a3 __asm__("a3") = (long)p_incap;
	register long a7 __asm__("a7") = VKR_TICK;
	__asm__ volatile("ecall" : "+r"(a0) : "r"(a1), "r"(a2), "r"(a3), "r"(a7) : "memory");
	return a0;
}
/* The compiler writes the program into this section of a copy of the ELF. */
#define VKR_PROGRAM_BYTES (1 << 16)
__attribute__((section(".vkrprog"), aligned(8))) unsigned char vkr_program[VKR_PROGRAM_BYTES] = { 1 };
extern "C" void *memset(void *p_d, int p_c, usize p_n) {
	unsigned char *p = static_cast<unsigned char *>(p_d);
	while (p_n--) {
		*p++ = (unsigned char)p_c;
	}
	return p_d;
}
extern "C" void *memcpy(void *p_d, const void *p_s, usize p_n) {
	unsigned char *a = static_cast<unsigned char *>(p_d);
	const unsigned char *b = static_cast<const unsigned char *>(p_s);
	while (p_n--) {
		*a++ = *b++;
	}
	return p_d;
}
extern "C" int memcmp(const void *p_x, const void *p_y, usize p_n) {
	const unsigned char *a = static_cast<const unsigned char *>(p_x);
	const unsigned char *b = static_cast<const unsigned char *>(p_y);
	for (; p_n; p_n--, a++, b++) {
		if (*a != *b) {
			return *a - *b;
		}
	}
	return 0;
}
#endif

/* ---- output ---- */
static char obuf[4096];
static usize olen;
static void oflush(void) {
	if (olen) {
		out_bytes(obuf, olen);
	}
	olen = 0;
}
static void oc(char p_c) {
	if (olen == sizeof obuf) {
		oflush();
	}
	obuf[olen++] = p_c;
}
static void os(const char *p_s) {
	while (*p_s) {
		oc(*p_s++);
	}
}
static void oi(i64 p_v) {
	char t[24];
	int n = 0;
	u64 u = p_v < 0 ? (u64)(-(p_v + 1)) + 1 : (u64)p_v;
	if (p_v < 0) {
		oc('-');
	}
	do {
		t[n++] = (char)('0' + u % 10);
		u /= 10;
	} while (u);
	while (n) {
		oc(t[--n]);
	}
}
static void ohex(u64 p_v) {
	for (int i = 60; i >= 0; i -= 4) {
		oc("0123456789abcdef"[(p_v >> i) & 15]);
	}
}
static void die(const char *p_why) {
	os("!");
	os(p_why);
	os("\n");
	oflush();
	vkr_exit(2);
}

/* ---- the kernel's buffers (see Search.lean) ----
 * A guest fits in 128 MiB on FlowRV, as the OpenUSD guest (usd.elf) does: the other buffers are sized at 30 times or
 * more what the tests use at most (measured in round 8, CHANGELOG), the heap takes the rest of 112 MiB, and 16 MiB is
 * left to the code and the program. A full buffer stops the run with "memory", so a program that needs more is cut into pieces by its driver,
 * never given more. */
#define HEAP_WORDS (419u << 16) /* the rest of the budget: the other buffers sized from measured peaks (round 8) */
#define KEEP_WORDS (1u << 17) /* a tick's kept state, each side (round 8: 0 words used over 613 runs) */
#define RESERVED 65536u
#define HEAP_BASE (RESERVED + 2 * KEEP_WORDS)
enum { TV = 1,
	TI,
	TF,
	TB,
	TS,
	TN,
	TP };
#define NILT 16
#define BIND_WORDS (1u << 20)
#define EMPTY_VERSION 40
static int32_t H[HEAP_WORDS], R[64], S_[1 << 16], C_[1 << 16], EV[1 << 16], K_[1 << 18], KV[1024], MP[8192], OC[1 << 16];
static int32_t B_[BIND_WORDS], RS[1 << 16]; /* the bindings of the root version, and reroot's stack */
static int32_t CP_[6 << 14], TR_[1 << 17]; /* depth-first mode: choice points (6 words each) and the trail */
static_assert(sizeof H + sizeof R + sizeof S_ + sizeof C_ + sizeof EV + sizeof K_ + sizeof KV + sizeof MP + sizeof OC +
						sizeof B_ + sizeof RS + sizeof CP_ + sizeof TR_ <=
				112u << 20,
		"the runtime's buffers leave 16 MiB of a 128 MiB guest to its code and program");
static GlobalParams_0 G;
static const char *const why[] = { "", "memory", "budget", "bytecode", "stream", "tabled term" };
static void kernel(int p_cmd) {
	R[7] = p_cmd;
	ComputeVaryingInput in = {};
	in.endGroupID = { 1, 1, 1 };
	main_0(&in, nullptr, &G);
	if (R[1]) {
		die(why[R[1] < 6 ? R[1] : 0]);
	}
}
static int32_t halloc(u32 p_n) {
	const int32_t t = R[0];
	if ((u32)t + p_n > HEAP_WORDS) {
		die("memory");
	}
	R[0] = t + (int32_t)p_n;
	return t;
}

/* ---- program ---- */
static const u32 *W;
static u32 rel_count, answers, const_count;
static u32 tick_rel;
static u32 sym_base;
static const char *sym_text[16384];
static u32 sym_len[16384];

/* ---- reification and printing ---- */
/* The kernel's substitution is a rerooted persistent array: make a version the root, then read B. */
static void reroot(int32_t p_version) {
	R[8] = p_version;
	kernel(5);
}
static int32_t walk(int32_t p_t, int32_t p_s) { /* p_s must be the root (reroot it first) */
	(void)p_s;
	while (H[p_t] == TV) {
		const int32_t id = H[p_t + 1];
		if (id < 0 || (u32)id >= BIND_WORDS || !B_[id]) {
			return p_t;
		}
		p_t = B_[id];
	}
	return p_t;
}
static u64 bits(int32_t p_t) {
	return (u64)(u32)H[p_t + 2] | ((u64)(u32)H[p_t + 3] << 32);
}
static int32_t seen[4096];
static u32 nseen;
static void put(int32_t p_t, int32_t p_s) {
	p_t = walk(p_t, p_s);
	switch (H[p_t]) {
		case TV: {
			u32 i = 0;
			while (i < nseen && seen[i] != p_t) {
				i++;
			}
			if (i == nseen && nseen < 4096) {
				seen[nseen++] = p_t;
			}
			os("_.");
			oi(i);
			return;
		}
		case TI:
			oi((i64)bits(p_t));
			return;
		case TF:
			os("f:");
			ohex(bits(p_t));
			return;
		case TB:
			os(H[p_t + 1] ? "true" : "false");
			return;
		case TS:
			for (u32 i = 0; i < sym_len[H[p_t + 1]]; i++) {
				oc(sym_text[H[p_t + 1]][i]);
			}
			return;
		case TN:
			os("()");
			return;
		case TP: {
			oc('(');
			put(H[p_t + 2], p_s);
			int32_t r = walk(H[p_t + 3], p_s);
			while (H[r] == TP) {
				oc(' ');
				put(H[r + 2], p_s);
				r = walk(H[r + 3], p_s);
			}
			if (H[r] != TN) {
				os(" . ");
				put(r, p_s);
			}
			oc(')');
			return;
		}
	}
}
/* An answer: its log, oldest first (a state keeps it newest first). */
static int32_t logs[1 << 16];
static void print_answer(int32_t p_st) {
	u32 n = 0;
	for (int32_t l = H[p_st + 3]; l && n < (1u << 16); l = H[l + 3]) {
		logs[n++] = l;
	}
	nseen = 0;
	const int32_t s = H[p_st];
	reroot(s);
	while (n) {
		const int32_t l = logs[--n];
		const char *f = sym_text[H[l]];
		const u32 len = sym_len[H[l]], nt = (u32)H[l + 1];
		u32 k = 0;
		for (u32 i = 0; i < len; i++) {
			if (f[i] == '{' && i + 1 < len && f[i + 1] == '}' && k < nt) {
				put(H[H[l + 2] + k++], s);
				i++;
			} else {
				oc(f[i]);
			}
		}
		oc('\n');
	}
	os("--\n");
}

/* ---- resident: KHR's event loop ---- */
static u32 keep_top;
static int keep_side;
static int32_t kalloc(u32 p_n) {
	if (keep_top + p_n > KEEP_WORDS) {
		die("variables");
	}
	const int32_t k = (int32_t)(RESERVED + keep_side * KEEP_WORDS + keep_top);
	keep_top += p_n;
	return k;
}
static int32_t keep_term(int32_t p_t, int32_t p_s) {
	p_t = walk(p_t, p_s);
	if (H[p_t] == TV || H[p_t] == TN) {
		return NILT; /* an unbound variable persists as the default */
	}
	const int32_t k = kalloc(4);
	for (int i = 0; i < 4; i++) {
		H[k + i] = H[p_t + i];
	}
	if (H[p_t] == TP) {
		const int32_t car = keep_term(H[p_t + 2], p_s);
		const int32_t cdr = keep_term(H[p_t + 3], p_s);
		H[k + 2] = car;
		H[k + 3] = cdr;
	}
	return k;
}
/* The world after an answer: its variables, newest binding of each, copied into the other keep area. */
static int32_t keep_vars(int32_t p_vars, int32_t p_s) {
	reroot(p_s);
	keep_side ^= 1;
	keep_top = 0;
	int32_t out = 0;
	for (int32_t b = p_vars; b; b = H[b + 2]) {
		int32_t seen_b = out;
		while (seen_b && H[seen_b] != H[b]) {
			seen_b = H[seen_b + 2];
		}
		if (seen_b) {
			continue;
		}
		const int32_t val = keep_term(H[b + 1], p_s);
		const int32_t k = kalloc(3);
		H[k] = H[b];
		H[k + 1] = val;
		H[k + 2] = out;
		out = k;
	}
	return out;
}
/* One run of an entry: up to `answers` answers (0: all), each printed; returns the first, whose custom
 * variables carry over to the next tick. A run with no answer prints its end marker alone. */
static int32_t run_entry(u32 p_rel, int32_t p_args, int32_t p_st) {
	R[8] = (int32_t)p_rel;
	R[9] = p_args;
	R[10] = p_st;
	kernel(2);
	int32_t first = 0;
	u32 got = 0;
	while (answers == 0 || got < answers) {
		kernel(3);
		if (!R[11]) {
			break; /* no more answers, or the fixpoint */
		}
		print_answer(R[12]);
		if (!got++) {
			first = R[12];
		}
	}
	if (!got) {
		os("--\n");
	}
	return first;
}
static int32_t float_term(double p_v) {
	const int32_t t = halloc(4);
	u64 b;
	__builtin_memcpy(&b, &p_v, 8);
	H[t] = TF;
	H[t + 1] = 0;
	H[t + 2] = (int32_t)(u32)b;
	H[t + 3] = (int32_t)(u32)(b >> 32);
	return t;
}
static int resident(int32_t p_st0) {
	const int32_t mark = R[0];
	int32_t a = run_entry(0, 0, p_st0);
	int32_t world = a ? keep_vars(H[a + 2], H[a]) : 0;
	static unsigned char in[64];
	for (;;) {
		const long n = tick_call(obuf, olen, in, sizeof in);
		olen = 0;
		if (n < 16) {
			break;
		}
		reroot(EMPTY_VERSION); /* before the heap that held the versions is reused */
		R[0] = mark;
		R[3] = 0; /* the tables */
		double t, dt;
		__builtin_memcpy(&t, in, 8);
		__builtin_memcpy(&dt, in + 8, 8);
		const int32_t args = halloc(2);
		H[args] = float_term(dt);
		H[args + 1] = float_term(t); /* timeSinceLastTick, timeSinceStart */
		const int32_t st = halloc(4);
		H[st] = EMPTY_VERSION;
		H[st + 1] = 0;
		H[st + 2] = world;
		H[st + 3] = 0;
		a = run_entry(tick_rel, args, st);
		if (a) {
			world = keep_vars(H[a + 2], H[a]);
		}
	}
	oflush();
	return 0;
}

extern "C" int vkr_main(void) {
	W = (const u32 *)vkr_program;
	if (W[0] != VKR_MAGIC) {
		die("not a VKR program");
	}
	rel_count = W[1];
	answers = W[2];
	const_count = W[3];
	tick_rel = W[4];
	sym_base = VKR_HEADER + 3 * rel_count + 3 * const_count;
	const u32 nsym = W[sym_base];
	if (nsym > 16384) {
		die("symbols");
	}
	u32 p = sym_base + 1;
	for (u32 i = 0; i < nsym; i++) {
		sym_len[i] = W[p++];
		sym_text[i] = (const char *)&W[p];
		p += (sym_len[i] + 3) / 4;
	}
	G.W_0 = { (int32_t *)vkr_program, VKR_PROGRAM_BYTES / 4 };
	G.H_0 = { H, HEAP_WORDS };
	G.R_0 = { R, 64 };
	G.S_0 = { S_, sizeof S_ / 4 };
	G.C_0 = { C_, sizeof C_ / 4 };
	G.EV_0 = { EV, sizeof EV / 4 };
	G.K_0 = { K_, sizeof K_ / 4 };
	G.KV_0 = { KV, sizeof KV / 4 };
	G.MP_0 = { MP, sizeof MP / 4 };
	G.OC_0 = { OC, sizeof OC / 4 };
	G.B_0 = { B_, BIND_WORDS };
	G.RS_0 = { RS, sizeof RS / 4 };
	G.CP_0 = { CP_, sizeof CP_ / 4 };
	G.TR_0 = { TR_, sizeof TR_ / 4 };
	R[15] = HEAP_WORDS;
	R[16] = sizeof S_ / 4;
	R[17] = sizeof C_ / 4;
	R[18] = sizeof EV / 4;
	R[19] = sizeof K_ / 4;
	R[20] = sizeof MP / 4;
	R[21] = sizeof OC / 4;
	R[22] = BIND_WORDS;
	R[23] = sizeof RS / 4;
	R[32] = sizeof CP_ / 4;
	R[33] = sizeof TR_ / 4;
#ifdef VKR_PLANT_NO_SWAP /* planted for the gate (tests/run_tests.sh): mplus without its swap */
	R[14] = 1;
#endif
#ifdef VKR_PLANT_GC_UNRESOLVED /* planted: the depth-first collection copies variables without their bindings */
	R[14] |= 4;
#endif
#ifdef VKR_PLANT_NO_GC /* planted: the depth-first search never collects */
	R[14] |= 8;
#endif
#ifdef VKR_PLANT_ANSWER_NEW /* planted: a stored answer never matches, so every answer is new */
	R[14] |= 16;
#endif
	R[8] = HEAP_BASE;
	kernel(1);
	const int32_t st0 = R[12];
	if (tick_rel != VKR_NONE) {
		return resident(st0);
	}
	/* The kernel runs the program depth first while its search is one path (same answers, same order), freeing failed
	 * branches at once and compacting the heap at its calls; R11 = 2 hands it to the stream search, which skips the
	 * answers already printed. */
	bool depth_first = true;
	R[8] = 0;
	R[9] = 0;
	R[10] = st0;
	kernel(6);
	u32 got = 0;
	while (answers == 0 || got < answers) {
		if (got > 0) {
			kernel(depth_first ? 7 : 3);
		}
		if (depth_first && R[11] == 2) {
			depth_first = false;
			R[2] = 200000000;
			R[8] = 0;
			R[9] = 0;
			R[10] = st0;
			kernel(2);
			for (u32 i = 0; i <= got; i++) {
				kernel(3);
				if (!R[11]) {
					break;
				}
			}
		}
		if (!R[11]) {
			break; /* no more answers, or the fixpoint */
		}
		print_answer(R[12]);
		got++;
	}
	oflush();
	return 0;
}

#ifdef VKR_NATIVE
/* --stats: the steps the search took and the heap it used, on stderr, for the frontier harness. */
static bool stats;
static void native_stats(void) {
	if (stats) {
		fprintf(stderr, "vkr_stats steps %d heap_words %d\n", 200000000 - R[2], R[0] - (int32_t)HEAP_BASE);
	}
}
int main(int argc, char **argv) {
	if (argc >= 3 && !strcmp(argv[argc - 1], "--stats")) {
		stats = true;
		argc--;
	}
	if (argc == 4 && !strcmp(argv[2], "--ticks")) {
		native_ticks = atol(argv[3]);
	} else if (argc != 2) {
		fprintf(stderr, "usage: vkr_native <program.vkr> [--ticks N] [--stats]\n");
		return 2;
	}
	FILE *f = fopen(argv[1], "rb");
	if (!f) {
		perror(argv[1]);
		return 2;
	}
	fseek(f, 0, SEEK_END);
	const long size = ftell(f);
	fseek(f, 0, SEEK_SET);
	unsigned char *buf = (unsigned char *)calloc((size_t)size + 8, 1);
	usize n = fread(buf, 1, (size_t)size, f);
	fclose(f);
	vkr_program = buf;
	vkr_program_bytes = (n + 3) & ~(usize)3;
	const int code = vkr_main();
	native_stats();
	return code;
}
#else
// NOLINTNEXTLINE(readability-identifier-naming): the ELF entry point is _start.
extern "C" __attribute__((naked, noreturn, section(".text.start"))) void _start(void) {
	__asm__ volatile(".option push\n.option norelax\nla gp, __global_pointer$\n.option pop\n"
					 "call vkr_main\nli a7, 93\necall\n1: j 1b\n");
}
#endif

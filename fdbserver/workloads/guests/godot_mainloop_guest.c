// godot_mainloop_guest.c — the Godot main loop as a GuestRV guest whose whole state lives in the FDB
// Tuple layer, so a fresh interpreter on another node resumes it from FDB alone (live migration).
//
// The guest is STATELESS across ticks: each tick it reads its state from FDB, advances the deterministic
// kernel of Godot's main loop (a fixed-timestep integer-microsecond accumulator — the essence of
// MainTimerSync::advance in engine/main/main_timer_sync.cpp, driven by Main::iteration), writes the state
// back, and commits under an owner-key lease (the same fence netphysd islands migrate under). Nothing
// durable lives in VM memory, so the VM between ticks is disposable: a new VM reading the same Tuple keys
// continues bit-identically. The FlowRVStoreGodotMainLoop.toml migration case proves this — node A runs
// BUDGET frames and node B (a fresh workload, same cluster) resumes to 2*BUDGET.
//
// Build (freestanding RV64IMAC — the authoritative target for new guests; M is needed because -O2
// folds the accumulator's subtract-loop into a 64-bit remainder, which on bare rv64i would call the
// absent libgcc __umoddi3). The FlowRVStore interpreter decodes the full imac machine.
//   clang --target=riscv64 -march=rv64imac -mabi=lp64 -nostdlib -nostartfiles -static -fuse-ld=lld -O2 \
//     godot_mainloop_guest.c -o godot_mainloop_guest.elf
// Planted control (must FAIL node B's expectReport=2*BUDGET, proving the resume is load-bearing):
//   clang ... -DNO_RESUME godot_mainloop_guest.c -o godot_mainloop_noresume_guest.elf
//
// ECALL ABI (shared with FlowRVStore): a7=op, args a0..a3, result in a0.
//   op 30 byte-set(keyPtr,keyLen, valPtr,valLen)   stage a byte write (valLen==0 clears)
//   op 31 byte-get(keyPtr,keyLen, outPtr,outCap) -> len, or -1 if absent
//   op 32 guarded-commit(keyPtr,keyLen, writer, mode) -> 0 committed / 1 denied / 2 conflict
//        mode 0 claim (holder==0 or ==writer), 1 keep (holder==writer), 2 release
//   op 1  report(a0)                                op 93 exit
typedef unsigned long u64;
typedef long i64;
typedef unsigned char u8;

static i64 ecall(u64 op, u64 a0, u64 a1, u64 a2, u64 a3) {
	register u64 A0 asm("a0") = a0, A1 asm("a1") = a1, A2 asm("a2") = a2, A3 asm("a3") = a3, A7 asm("a7") = op;
	asm volatile("ecall" : "+r"(A0) : "r"(A1), "r"(A2), "r"(A3), "r"(A7) : "memory");
	return (i64)A0;
}

// The fixed-timestep kernel. Integer microseconds keeps the guest rv64i and bit-deterministic (the full
// double advance_core jitter/deficit logic is a later slice). 60 Hz frames feeding a 64 Hz physics clock,
// so the accumulator carries a non-trivial remainder across ticks — the migratable state that must survive.
#define FRAME_USEC 16667u // one display frame (~60 fps)
#define STEP_USEC 15625u // one physics step (64 Hz)
#define BUDGET 64u // frames this guest advances per run (per migrated node)
#define WRITER 1u // this node's lease id

// FDB Tuple encoding, byte-identical to FlowRVStore::encodeTuple and libfdb_c's TupleCodec: per element
// 0x02, the bytes with 0x00 escaped as 0x00 0xff, then a 0x00 terminator. Our element bytes contain no
// 0x00, so no escaping is exercised, but the terminator/prefix framing is the real on-wire key.
static u64 tuple3(u8* out, const char* a, const char* b, const char* c) {
	const char* parts[3] = { a, b, c };
	u64 n = 0;
	for (int p = 0; p < 3; p++) {
		out[n++] = 0x02;
		for (const char* s = parts[p]; *s; s++) {
			out[n++] = (u8)*s;
			if (*s == 0)
				out[n++] = 0xff;
		}
		out[n++] = 0x00;
	}
	return n;
}

static u64 ld64(const u8* b) {
	u64 v = 0;
	for (int i = 0; i < 8; i++)
		v |= (u64)b[i] << (8 * i);
	return v;
}
static void st64(u8* b, u64 v) {
	for (int i = 0; i < 8; i++)
		b[i] = (u8)(v >> (8 * i));
}

__attribute__((noreturn)) void _start(void) {
	u8 stateKey[32], ownerKey[32], val[16], got[16];
	u64 skLen = tuple3(stateKey, "godot", "mainloop", "state");
	u64 okLen = tuple3(ownerKey, "godot", "mainloop", "owner");

	u64 tick = 0, accum = 0;

	// Take the lease. A fresh node may claim an unheld owner (node A first time, or node B after A released).
	ecall(32, (u64)ownerKey, okLen, WRITER, 0);

#ifndef NO_RESUME
	// Resume from the Tuple layer: read whatever the previous node committed (absent -> len -1 -> stay 0,0).
	i64 n = ecall(31, (u64)stateKey, skLen, (u64)got, sizeof got);
	if (n == (i64)sizeof got) {
		tick = ld64(got);
		accum = ld64(got + 8);
	}
#endif

	// The main loop. Each frame advances the integer-us clock, commits the new state under the lease, and
	// re-reads it next frame — so the state round-trips through FDB every tick and migration can happen at
	// any boundary.
	for (u64 f = 0; f < BUDGET; f++) {
		accum += FRAME_USEC;
		while (accum >= STEP_USEC)
			accum -= STEP_USEC;
		tick++;

		st64(val, tick);
		st64(val + 8, accum);
		ecall(30, (u64)stateKey, skLen, (u64)val, sizeof val); // stage the state write
		ecall(32, (u64)ownerKey, okLen, WRITER, 1); // keep: flush the staged write + commit under the lease
	}

	ecall(32, (u64)ownerKey, okLen, WRITER, 2); // release the lease so the next node can take over
	ecall(1, (i64)tick, 0, 0, 0); // report the frame count reached (node A: BUDGET, node B: 2*BUDGET)
	ecall(93, 0, 0, 0, 0); // exit
	for (;;) {
	}
}

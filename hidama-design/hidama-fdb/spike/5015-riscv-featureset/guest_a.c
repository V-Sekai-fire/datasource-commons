/*
 * RFD66606-5015 workload A — AUTHORITATIVE TICK, integer / fixed-point only.
 *
 * Position in micrometres (int64), velocity/acceleration in int16, plus a hybrid-logical-clock
 * counter (physical<<16 | logical). An integrate-then-commit loop with NO floating point at all.
 * This is the authoritative-replica path: it must agree bit-for-bit across replicas, and integer
 * math is deterministic on every host and every featureset by construction (RFD66606-5002/5004).
 * Builds on rv64i (soft integer mul/div from libgcc), rv64imac (hardware M), rv64gc, rv64gcv.
 */
#include "guest_common.h"
#ifndef STEPS
#define STEPS 200000
#endif

void _start(void) {
	long px = 1000000, py = -2000000, pz = 500000;   /* micrometres */
	short vx = 37, vy = -11, vz = 5;                  /* µm per tick */
	short ax = 1, ay = -1, az = 2;
	u64 hlc = ((u64)1 << 16) | 0;                     /* physical<<16 | logical */
	long commit_acc = 0;

	for (int i = 0; i < STEPS; i++) {
		/* acceleration wobble (pure integer, bounded) */
		ax = (short)(((int)ax * 31 + (i & 7)) % 97 - 48);
		ay = (short)(((int)ay * 17 + (i & 3)) % 89 - 44);
		az = (short)(((int)az * 13 + (i & 1)) % 83 - 41);
		vx = (short)(vx + ax);
		vy = (short)(vy + ay);
		vz = (short)(vz + az);
		px += (long)vx;
		py += (long)vy;
		pz += (long)vz;
		/* HLC: logical bumps every tick, physical every 1024 ticks; monotone */
		u64 logical = (hlc & 0xffff) + 1;
		u64 physical = (hlc >> 16) + ((i & 1023) == 1023 ? 1 : 0);
		hlc = (physical << 16) | (logical & 0xffff);
		/* "commit" a versionstamped digest of the authoritative state */
		commit_acc += (px ^ (py << 1) ^ (pz << 2)) + (long)hlc;
		if ((i & 4095) == 0) {
			ecall_report((u64)px);
			ecall_report((u64)py ^ (u64)pz);
			ecall_report(hlc);
			ecall_report((u64)commit_acc);
		}
	}
	ecall_report((u64)px);
	ecall_report((u64)py);
	ecall_report((u64)pz);
	ecall_report(hlc);
	ecall_report((u64)commit_acc);
	ecall_exit();
	__builtin_unreachable();
}

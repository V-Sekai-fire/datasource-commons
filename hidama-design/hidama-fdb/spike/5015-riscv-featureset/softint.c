/*
 * RFD66606-5015 — tiny INTEGER soft-runtime so a freestanding rv64i guest (no M extension) links
 * without the on-drive lp64d libgcc (whose objects are tagged lp64d and refuse to link lp64).
 * Pure integer, deterministic by construction. NOT a float soft-runtime (none exists on this desk).
 */
typedef unsigned long long u64; typedef long long i64; typedef unsigned u32; typedef int i32;

u64 __udivmoddi4(u64 n, u64 d, u64* rem) {
	u64 q = 0, r = 0;
	for (int i = 63; i >= 0; i--) {
		r = (r << 1) | ((n >> i) & 1);
		if (r >= d) { r -= d; q |= (u64)1 << i; }
	}
	if (rem) *rem = r;
	return q;
}
u64 __udivdi3(u64 a, u64 b) { return __udivmoddi4(a, b, 0); }
u64 __umoddi3(u64 a, u64 b) { u64 r; __udivmoddi4(a, b, &r); return r; }
i64 __divdi3(i64 a, i64 b) {
	int neg = (a < 0) ^ (b < 0);
	u64 ua = a < 0 ? -(u64)a : a, ub = b < 0 ? -(u64)b : b;
	u64 q = __udivdi3(ua, ub); return neg ? -(i64)q : (i64)q;
}
i64 __moddi3(i64 a, i64 b) {
	u64 ua = a < 0 ? -(u64)a : a, ub = b < 0 ? -(u64)b : b, r;
	__udivmoddi4(ua, ub, &r); return a < 0 ? -(i64)r : (i64)r;
}
u64 __umuldi3(u64 a, u64 b) { u64 r = 0; while (b) { if (b & 1) r += a; a <<= 1; b >>= 1; } return r; }
i64 __muldi3(i64 a, i64 b) { return (i64)__umuldi3((u64)a, (u64)b); } /* shift-add, no hw mul */
i32 __mulsi3(i32 a, i32 b) { return (i32)__umuldi3((u64)(u32)a, (u64)(u32)b); }
i32 __divsi3(i32 a, i32 b) { return (i32)__divdi3(a, b); }
i32 __modsi3(i32 a, i32 b) { return (i32)__moddi3(a, b); }
u32 __udivsi3(u32 a, u32 b) { return (u32)__udivdi3(a, b); }
u32 __umodsi3(u32 a, u32 b) { return (u32)__umoddi3(a, b); }

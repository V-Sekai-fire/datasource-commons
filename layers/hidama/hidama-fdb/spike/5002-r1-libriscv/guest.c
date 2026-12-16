/*
 * hidama R1 spike — freestanding RV64 fixed-point guest.
 *
 * Exercises the stored-proc host-call ABI from docs/design/stored-procs-under-flow-engine.md:
 * op number in a7, scalar args in a0..a6, status returned in a0, out-value in a1.
 *
 * It is integer-only (no float, no libm, no libc) so it satisfies the design's
 * "ban floats in guest logic" determinism control, and every value it produces
 * depends on a host write-back — so a correct final result is only reachable if
 * the VM genuinely suspended at each ECALL, took the host's written-back value,
 * and resumed right after the ECALL.
 */
typedef unsigned long u64;

enum {
    OP_GET_SEED = 10, /* sync  : host injects the seed in a0                      */
    OP_GET      = 11, /* async : a0=key -> status in a0, value in a1             */
    OP_COMMIT   = 12, /* async : a0=value -> status in a0, versionstamp in a1    */
    OP_LOG      = 13, /* sync  : a0=value -> host records a compute checkpoint   */
    OP_EXIT     = 93, /* async : a0=final result -> host stops the machine       */
};

/* sync host-call: one scalar in, one scalar out of a0 */
static inline u64 ecall_sync(u64 n, u64 a0_in)
{
    register u64 a0 asm("a0") = a0_in;
    register u64 a7 asm("a7") = n;
    asm volatile("ecall" : "+r"(a0) : "r"(a7) : "memory");
    return a0;
}

/* async host-call: a0 in, status out of a0, value out of a1 */
static inline u64 ecall_async(u64 n, u64 a0_in, u64 *a1_out)
{
    register u64 a0 asm("a0") = a0_in;
    register u64 a1 asm("a1");
    register u64 a7 asm("a7") = n;
    asm volatile("ecall" : "+r"(a0), "=r"(a1) : "r"(a7) : "memory");
    *a1_out = a1;
    return a0;
}

__attribute__((noreturn)) void _start(void)
{
    /* seed arrives through a host-call (no ambient RNG / wall-clock) */
    u64 seed = ecall_sync(OP_GET_SEED, 0);
    u64 state = seed ? seed : 0x9E3779B97F4A7C15UL;
    u64 acc = 0;

    /* Enough iterations that the loop (including its ECALLs) is a hot block the
     * binary translator compiles — so the suspend/resume path is tested under JIT. */
    for (int i = 0; i < 1000; i++) {
        /* pure-integer xorshift64 PRNG — deterministic, fixed-point domain */
        state ^= state << 13;
        state ^= state >> 7;
        state ^= state << 17;

        u64 key = state & 0xFF;
        u64 val;
        u64 status = ecall_async(OP_GET, key, &val); /* suspends here */
        if (status == 0)
            acc += val;

        /* every 8th tick, checkpoint the running total through a sync host-call */
        if ((i & 7) == 0)
            ecall_sync(OP_LOG, acc);

        /* a durable event on odd values — its own short "transaction" */
        if (val & 1UL) {
            u64 versionstamp;
            ecall_async(OP_COMMIT, acc, &versionstamp); /* suspends here */
        }
    }

    u64 ignored;
    ecall_async(OP_EXIT, acc, &ignored);
    __builtin_unreachable();
}

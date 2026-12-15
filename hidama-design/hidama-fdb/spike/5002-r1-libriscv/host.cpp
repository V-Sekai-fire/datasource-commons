/*
 * hidama R1 spike — host harness.
 *
 * Proves the load-bearing assumption of docs/design/stored-procs-under-flow-engine.md
 * (R1): a step-metered, re-entrant RISC-V VM can suspend at an ECALL, hand control
 * back to the host for exactly one "storage" operation, have the result written back
 * into guest registers, and resume right after the ECALL with registers, PC and the
 * instruction counter preserved -- under the libriscv JIT (binary translation), not
 * only the interpreter.
 *
 * It also exercises the two determinism claims (U3):
 *   - interpreter == JIT: identical host-call stream and final state (the "within-sim
 *     differential oracle" the design CI-gates);
 *   - run-to-run reproducibility of the fixed-point guest;
 *   - an instruction budget is a sliceable, deterministic suspension proxy: running the
 *     same guest with a tiny per-slice budget reproduces the unsliced result exactly.
 *
 * Build: see build.sh. Pure integer guest; no float anywhere.
 */
#include <libriscv/machine.hpp>
#include <array>
#include <cassert>
#include <cstdint>
#include <cstdio>
#include <fstream>
#include <vector>

using namespace riscv;

// ---- host-call ABI (mirrors guest.c) --------------------------------------
enum { A0 = REG_ARG0, A1 = REG_ARG0 + 1 }; // a0 = x10, a1 = x11
enum {
    OP_GET_SEED = 10, // sync
    OP_GET      = 11, // async
    OP_COMMIT   = 12, // async
    OP_LOG      = 13, // sync
    OP_EXIT     = 93, // async (halt)
};

// deterministic "storage": the value a key maps to (Knuth multiplicative hash, 16-bit)
static uint64_t storage_get(uint64_t key) { return (key * 2654435761ULL + 12345ULL) & 0xFFFFULL; }

struct HostCall { uint64_t op, arg, result; };           // one line of the host-call stream
static bool operator==(const HostCall& a, const HostCall& b) {
    return a.op == b.op && a.arg == b.arg && a.result == b.result;
}

struct Host {
    uint64_t seed = 0;
    std::vector<HostCall> trace;   // the full host-call stream (sequence + args + results)
    std::vector<uint64_t> commits; // durable-event log
    bool     done = false;
    uint64_t result = 0;
    // pending async request, set by an async handler, serviced by the outer loop
    bool     pending = false;
    int      pending_op = 0;
    uint64_t pending_arg = 0;
    // suspension evidence
    uint64_t suspends = 0;       // # of ECALL suspensions serviced
    uint64_t first_suspend_pc = 0, first_suspend_ic = 0;
    uint64_t last_suspend_ic = 0;
};

struct RunResult {
    uint64_t result = 0;
    std::vector<HostCall> trace;
    std::vector<uint64_t> commits;
    uint64_t final_ic = 0;   // total retired instructions
    uint64_t suspends = 0;
    bool     jit_active = false;
    uint64_t first_suspend_pc = 0, first_suspend_ic = 0, last_suspend_ic = 0;
};

// ---- host-call handlers ---------------------------------------------------
// Sync: serviced inline, write a0, return -- no stop(), no host round trip.
static void sys_get_seed(Machine<RISCV64>& m) {
    auto* h = m.get_userdata<Host>();
    h->trace.push_back({OP_GET_SEED, 0, h->seed});
    m.cpu.reg(A0) = h->seed;
}
static void sys_log(Machine<RISCV64>& m) {
    auto* h = m.get_userdata<Host>();
    uint64_t a = m.cpu.reg(A0);
    h->trace.push_back({OP_LOG, a, a});
    m.cpu.reg(A0) = 0;
}
// Async: record the request, stop the guest, hand control back to the outer loop.
static void sys_get(Machine<RISCV64>& m) {
    auto* h = m.get_userdata<Host>();
    h->pending = true; h->pending_op = OP_GET; h->pending_arg = m.cpu.reg(A0);
    m.stop();
}
static void sys_commit(Machine<RISCV64>& m) {
    auto* h = m.get_userdata<Host>();
    h->pending = true; h->pending_op = OP_COMMIT; h->pending_arg = m.cpu.reg(A0);
    m.stop();
}
static void sys_exit(Machine<RISCV64>& m) {
    auto* h = m.get_userdata<Host>();
    h->result = m.cpu.reg(A0);
    h->trace.push_back({OP_EXIT, h->result, 0});
    h->done = true;
    m.stop();
}

// Service one pending async host-call: the single Flow wait() analog. Compute the
// result, write it back into guest registers, and assert the suspension preserved
// the guest's PC and instruction counter (nothing executed while we were out).
static void service_async(Machine<RISCV64>& m, Host& h) {
    const uint64_t pc_at_suspend = m.cpu.pc();
    const uint64_t ic_at_suspend = m.instruction_counter();
    if (h.suspends == 0) { h.first_suspend_pc = pc_at_suspend; h.first_suspend_ic = ic_at_suspend; }
    h.suspends++;
    h.last_suspend_ic = ic_at_suspend;

    if (h.pending_op == OP_GET) {
        uint64_t val = storage_get(h.pending_arg);
        h.trace.push_back({OP_GET, h.pending_arg, val});
        m.cpu.reg(A0) = 0;     // OK
        m.cpu.reg(A1) = val;   // write-back
    } else if (h.pending_op == OP_COMMIT) {
        uint64_t versionstamp = h.commits.size() + 1;
        h.commits.push_back(h.pending_arg);
        h.trace.push_back({OP_COMMIT, h.pending_arg, versionstamp});
        m.cpu.reg(A0) = 0;
        m.cpu.reg(A1) = versionstamp;
    }
    h.pending = false;

    // The write-back must not have advanced the guest.
    assert(m.cpu.pc() == pc_at_suspend);
    assert(m.instruction_counter() == ic_at_suspend);
}

// Run the guest to completion. `slice` bounds each simulate/resume call: a huge slice
// means "run to the next host-call", a small slice also interrupts pure compute
// (the metering regime), and the counter is carried across every resume.
static RunResult run_guest(const std::vector<uint8_t>& elf, uint64_t seed, bool jit, uint64_t slice) {
    Host h; h.seed = seed;

    MachineOptions<RISCV64> opt;
    opt.memory_max = 64UL << 20;
    opt.translate_enabled = jit;          // the JIT switch
    opt.translate_enable_embedded = jit;

    Machine<RISCV64> m{elf, opt};
    m.set_userdata(&h);
    m.setup_linux({"guest"}, {"LC_ALL=C"}); // sets up the stack; no Linux syscalls installed

    Machine<RISCV64>::install_syscall_handler(OP_GET_SEED, sys_get_seed);
    Machine<RISCV64>::install_syscall_handler(OP_GET,      sys_get);
    Machine<RISCV64>::install_syscall_handler(OP_COMMIT,   sys_commit);
    Machine<RISCV64>::install_syscall_handler(OP_LOG,      sys_log);
    Machine<RISCV64>::install_syscall_handler(OP_EXIT,     sys_exit);

    m.simulate(slice);                      // first slice (counter starts at 0)
    bool jit_sampled = false;
    RunResult r;
    while (!h.done) {
        if (!jit_sampled) { r.jit_active = m.is_binary_translation_enabled(); jit_sampled = true; }
        if (h.pending) service_async(m, h);
        if (h.done) break;
        m.resume(slice);                    // resume preserves the instruction counter
    }

    r.result = h.result;
    r.trace = std::move(h.trace);
    r.commits = std::move(h.commits);
    r.final_ic = m.instruction_counter();
    r.suspends = h.suspends;
    r.first_suspend_pc = h.first_suspend_pc;
    r.first_suspend_ic = h.first_suspend_ic;
    r.last_suspend_ic = h.last_suspend_ic;
    return r;
}

static bool same(const RunResult& a, const RunResult& b) {
    return a.result == b.result && a.trace == b.trace && a.commits == b.commits;
}

int main(int argc, char** argv) {
    if (argc < 2) { std::fprintf(stderr, "usage: %s guest.elf\n", argv[0]); return 2; }
    std::ifstream in(argv[1], std::ios::binary);
    if (!in) { std::fprintf(stderr, "cannot open %s\n", argv[1]); return 2; }
    const std::vector<uint8_t> elf((std::istreambuf_iterator<char>(in)), {});

    const uint64_t SEED = 0x1234ABCDu;
    const uint64_t HUGE = 1'000'000'000ULL; // >> guest's ~100K instructions; never budget-trips

    int failures = 0;
    auto check = [&](bool cond, const char* name) {
        std::printf("  [%s] %s\n", cond ? "PASS" : "FAIL", name);
        if (!cond) failures++;
    };

    std::printf("== hidama R1 spike: libriscv suspend/resume under JIT ==\n");

    RunResult itp  = run_guest(elf, SEED, /*jit=*/false, HUGE);
    RunResult jit  = run_guest(elf, SEED, /*jit=*/true,  HUGE);
    RunResult jit2 = run_guest(elf, SEED, /*jit=*/true,  HUGE);
    RunResult sliced = run_guest(elf, SEED, /*jit=*/true, 256); // tiny budget: interrupts compute too
    RunResult other  = run_guest(elf, SEED ^ 0xFFFF, /*jit=*/true, HUGE);

    std::printf("\nguest run: result=%llu  host-calls=%zu  suspends(ECALL)=%llu  commits=%zu  retired-instr=%llu\n",
                (unsigned long long)jit.result, jit.trace.size(),
                (unsigned long long)jit.suspends, jit.commits.size(),
                (unsigned long long)jit.final_ic);
    std::printf("first suspend: pc=0x%llx ic=%llu   last-suspend ic=%llu   (monotonic counter carried across all suspends)\n\n",
                (unsigned long long)jit.first_suspend_pc, (unsigned long long)jit.first_suspend_ic,
                (unsigned long long)jit.last_suspend_ic);

    check(jit.jit_active,                 "binary translation (JIT) was actually active");
    check(jit.suspends >= 1,              "guest suspended at >=1 ECALL and resumed to completion");
    check(same(itp, jit),                 "interpreter == JIT: identical host-call stream + final state");
    check(same(jit, jit2),                "JIT run is reproducible (same seed -> same trace+result)");
    check(same(jit, sliced),              "tiny instruction-budget slicing reproduces the unsliced result");
    check(!same(jit, other),              "a different injected seed yields a different host-call stream");
    check(!jit.commits.empty(),           "durable-event commit channel exercised");

    std::printf("\n%s (%d failures)\n", failures ? "SPIKE FAILED" : "SPIKE PASSED", failures);
    return failures ? 1 : 0;
}

/*
 * RFD66606-5015 host — run a guest ELF under the libriscv interpreter and the clang-.so JIT,
 * FNV-1a-hash the whole reported trajectory, and time simulate() (JIT compile excluded, so the
 * number is steady-state execution throughput). Prints one machine-parseable RESULT line.
 *
 * Determinism gate (same-host): interp hash == jit hash == jit2 hash.
 */
#include <libriscv/machine.hpp>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <vector>
using namespace riscv;

enum { A0 = REG_ARG0 };
enum { OP_REPORT = 1, OP_EXIT = 93 };

struct Host { uint64_t hash = 1469598103934665603ULL; uint64_t n = 0; bool done = false; };
static inline void fnv(Host* h, uint64_t w) { h->hash ^= w; h->hash *= 1099511628211ULL; h->n++; }

static void sys_report(Machine<RISCV64>& m) { fnv(m.get_userdata<Host>(), m.cpu.reg(A0)); }
static void sys_exit(Machine<RISCV64>& m) { m.get_userdata<Host>()->done = true; m.stop(); }

struct Run { uint64_t hash; uint64_t n; double ms; bool jit_active; };

static Run run(const std::vector<uint8_t>& elf, bool jit) {
	Host h;
	MachineOptions<RISCV64> opt;
	opt.memory_max = 256UL << 20;
	opt.translate_enabled = jit;
	opt.translate_enable_embedded = jit;
	Machine<RISCV64> m{ elf, opt };            // JIT translation (compile) happens here
	m.set_userdata(&h);
	m.setup_linux({ "g" }, { "LC_ALL=C" });
	Machine<RISCV64>::install_syscall_handler(OP_REPORT, sys_report);
	Machine<RISCV64>::install_syscall_handler(OP_EXIT, sys_exit);
	auto t0 = std::chrono::steady_clock::now();
	bool trapped = false;
	try { m.simulate(20'000'000'000ULL); }
	catch (const std::exception& e) { trapped = true; std::fprintf(stderr, "  [trap] %s\n", e.what()); }
	auto t1 = std::chrono::steady_clock::now();
	double ms = std::chrono::duration<double, std::milli>(t1 - t0).count();
	return Run{ h.hash, h.n, ms, m.is_binary_translation_enabled() && !trapped };
}

int main(int argc, char** argv) {
	if (argc < 2) { std::fprintf(stderr, "usage: %s guest.elf [label]\n", argv[0]); return 2; }
	const char* label = argc > 2 ? argv[2] : argv[1];
	std::ifstream in(argv[1], std::ios::binary);
	if (!in) { std::fprintf(stderr, "cannot open %s\n", argv[1]); return 2; }
	const std::vector<uint8_t> elf((std::istreambuf_iterator<char>(in)), {});

	Run itp = run(elf, false);
	Run jit = run(elf, true);
	Run jit2 = run(elf, true);

	bool det = (itp.hash == jit.hash) && (jit.hash == jit2.hash) && itp.n == jit.n && itp.n > 0;
	std::printf("RESULT label=%s samples=%llu interp_hash=%016llx jit_hash=%016llx jit2_hash=%016llx "
	            "jit_active=%d bitperfect_samehost=%d interp_ms=%.2f jit_ms=%.2f speedup=%.2f\n",
	            label, (unsigned long long)itp.n,
	            (unsigned long long)itp.hash, (unsigned long long)jit.hash, (unsigned long long)jit2.hash,
	            jit.jit_active ? 1 : 0, det ? 1 : 0, itp.ms, jit.ms,
	            jit.ms > 0 ? itp.ms / jit.ms : 0.0);
	return det ? 0 : 1;
}

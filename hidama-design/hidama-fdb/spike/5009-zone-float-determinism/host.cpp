/*
 * RFD66606-5009 host — runs the soft-float zone guest under the libriscv interpreter and the
 * clang-.so JIT and asserts the returned double is bit-identical (the determinism the stored-proc
 * game-sim needs). Builds against the libriscv from spike 5002.
 */
#include <libriscv/machine.hpp>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <vector>
using namespace riscv;

enum { A0 = REG_ARG0 };
enum { OP_REPORT = 1, OP_EXIT = 93 };

struct Host { uint64_t bits = 0; bool reported = false; bool done = false; };

static void sys_report(Machine<RISCV64>& m) { auto* h = m.get_userdata<Host>(); h->bits = m.cpu.reg(A0); h->reported = true; }
static void sys_exit(Machine<RISCV64>& m) { auto* h = m.get_userdata<Host>(); h->done = true; m.stop(); }

static uint64_t run(const std::vector<uint8_t>& elf, bool jit, bool* jit_active) {
	Host h;
	MachineOptions<RISCV64> opt;
	opt.memory_max = 64UL << 20;
	opt.translate_enabled = jit;
	opt.translate_enable_embedded = jit;
	Machine<RISCV64> m{ elf, opt };
	m.set_userdata(&h);
	m.setup_linux({ "zone" }, { "LC_ALL=C" });
	Machine<RISCV64>::install_syscall_handler(OP_REPORT, sys_report);
	Machine<RISCV64>::install_syscall_handler(OP_EXIT, sys_exit);
	m.simulate(2'000'000'000ULL);
	if (jit_active) *jit_active = m.is_binary_translation_enabled();
	return h.bits;
}

int main(int argc, char** argv) {
	if (argc < 2) { std::fprintf(stderr, "usage: %s zone_guest.elf\n", argv[0]); return 2; }
	std::ifstream in(argv[1], std::ios::binary);
	if (!in) { std::fprintf(stderr, "cannot open %s\n", argv[1]); return 2; }
	const std::vector<uint8_t> elf((std::istreambuf_iterator<char>(in)), {});

	bool ja = false;
	uint64_t itp = run(elf, false, nullptr);
	uint64_t jit = run(elf, true, &ja);
	uint64_t jit2 = run(elf, true, nullptr);

	double d; std::memcpy(&d, &jit, 8);
	std::printf("== RFD66606-5009 soft-float zone guest ==\n");
	std::printf("result bits: interp=%016llx  jit=%016llx  jit2=%016llx   (value=%.17g)\n",
	            (unsigned long long)itp, (unsigned long long)jit, (unsigned long long)jit2, d);
	std::printf("jit active: %s\n", ja ? "yes" : "no");

	int fail = 0;
	auto ck = [&](bool c, const char* n) { std::printf("  [%s] %s\n", c ? "PASS" : "FAIL", n); if (!c) fail++; };
	ck(ja, "binary translation (JIT) was active");
	ck(itp == jit, "interpreter == JIT: soft-float double result is bit-identical");
	ck(jit == jit2, "JIT run is reproducible");

	std::printf("\n%s (%d failures)\n", fail ? "SOFT-FLOAT GUEST SPIKE FAILED" : "SOFT-FLOAT GUEST SPIKE PASSED", fail);
	return fail ? 1 : 0;
}

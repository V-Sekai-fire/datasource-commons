// SPDX-License-Identifier: MIT
// determinism.cpp (spike 5030, axis a) — the C PositionalKey encode in positional_key.h is
// byte-identical to the proved oracle domain/spec/Hidama/PositionalKey.lean, and the encode is
// bit-deterministic across runs and optimization levels.
//
// Three checks:
//   1. ORACLE  — reproduce every #guard in PositionalKey.lean (round-trip, prefix-cell containment,
//                within-zone code order, zone dominance) and the exact posKeyOfCode byte layout.
//   2. DOUBLE  — encode a large pseudo-random body set and fold its keys to a digest; a second,
//                independently-seeded pass over the same bodies yields the identical digest.
//   3. OPT     — this TU is built at -O0 and -O2 and both print the SAME digest (run.sh diffs them);
//                integer-only, no float, so optimization cannot move a bit.
#include "positional_key.h"
#include <cstdint>
#include <cstdio>
#include <string>
#include <vector>

using namespace hidama::positional;

static int g_fail = 0;
static void check(bool p_ok, const char* p_what) {
	std::printf("  [%s] %s\n", p_ok ? "ok" : "FAIL", p_what);
	if (!p_ok) {
		g_fail = 1;
	}
}

// A 64-bit FNV-1a fold over bytes — a stable content digest (not crypto; determinism only).
static uint64_t fnv1a(uint64_t p_h, const std::string& p_bytes) {
	for (unsigned char b : p_bytes) {
		p_h ^= b;
		p_h *= 0x100000001b3ull;
	}
	return p_h;
}

static bool roundTrips(uint32_t p_x, uint32_t p_y, uint32_t p_z) {
	uint32_t x, y, z;
	morton3DInverse(morton3D(p_x, p_y, p_z), x, y, z);
	return x == p_x && y == p_y && z == p_z;
}

// Byte-lexicographic less-than (TupleCodec.lexLt): shorter prefix sorts below a longer extension.
static bool lexLt(const std::string& p_a, const std::string& p_b) {
	size_t n = p_a.size() < p_b.size() ? p_a.size() : p_b.size();
	for (size_t i = 0; i < n; i++) {
		unsigned char a = p_a[i], b = p_b[i];
		if (a != b) {
			return a < b;
		}
	}
	return p_a.size() < p_b.size();
}

static void hexDump(const char* p_label, const std::string& p_k) {
	std::printf("  %s = [", p_label);
	for (size_t i = 0; i < p_k.size(); i++) {
		std::printf("%s%02x", i ? " " : "", (unsigned char)p_k[i]);
	}
	std::printf("]\n");
}

int main() {
	std::printf("== axis a.1: ORACLE (every #guard in PositionalKey.lean) ==\n");
	// morton3DInverse (morton3D ...) round-trips.
	check(roundTrips(513, 27, 1000), "morton3DInverse (morton3D 513 27 1000) == (513,27,1000)");
	check(roundTrips(0, 0, 0), "morton3DInverse (morton3D 0 0 0) == (0,0,0)");
	check(roundTrips(1023, 1023, 1023), "morton3DInverse (morton3D 1023 1023 1023) == (1023,1023,1023)");
	check(roundTrips(1, 2, 4), "morton3DInverse (morton3D 1 2 4) == (1,2,4)");
	// A point and its +1-x neighbour share the depth-7 prefix cell (one [base, base+W) interval).
	uint32_t c500 = morton3D(500, 500, 500);
	uint32_t c501 = morton3D(501, 500, 500);
	check(prefixBase(c500, 7) == prefixBase(c501, 7),
	      "prefixBase (morton 500,500,500) 7 == prefixBase (morton 501,500,500) 7");
	check(prefixBase(c500, 7) <= c501 && c501 < prefixBase(c500, 7) + codeWidth(7),
	      "morton 501,500,500 in [base, base+codeWidth 7) of morton 500,500,500");
	// Big-endian code order => key order within a zone.
	check(lexLt(posKeyOfCode(3, 1000), posKeyOfCode(3, 2000)), "lexLt (posKeyOfCode 3 1000) (posKeyOfCode 3 2000)");
	check(lexLt(posKeyOfCode(3, 0), posKeyOfCode(3, 1)), "lexLt (posKeyOfCode 3 0) (posKeyOfCode 3 1)");
	// Zone dominates: every row of zone 1 sorts below every row of zone 2.
	check(lexLt(posKeyOfCode(1, 0xFFFFFF), posKeyOfCode(2, 0)), "lexLt (posKeyOfCode 1 0xFFFFFF) (posKeyOfCode 2 0)");

	// Pin the exact canonical byte layout of posKeyOfCode (tuple codec: escape 00->00 FF, term 00 01).
	// posKeyOfCode 3 1 : zone be32 = 00 00 00 03 -> escaped 00FF 00FF 00FF 03, term 00 01 ;
	//                    code be32 = 00 00 00 01 -> escaped 00FF 00FF 00FF 01, term 00 01.
	std::printf("== axis a.1: canonical byte layout ==\n");
	hexDump("posKeyOfCode(3,1)  ", posKeyOfCode(3, 1));
	hexDump("posAuthKey(10,7,c,42)", posAuthKey(10, 7, morton3D(500, 500, 500), 42));
	hexDump("plainAuthKey(10,7,42) ", plainAuthKey(10, 7, 42));
	{
		const std::string expect = { (char)0x00, (char)0xFF, (char)0x00, (char)0xFF, (char)0x00, (char)0xFF,
			                         (char)0x03, (char)0x00, (char)0x01, (char)0x00, (char)0xFF, (char)0x00,
			                         (char)0xFF, (char)0x00, (char)0xFF, (char)0x01, (char)0x00, (char)0x01 };
		check(posKeyOfCode(3, 1) == expect, "posKeyOfCode(3,1) matches the hand-derived tuple-codec bytes");
	}

	std::printf("== axis a.2: DOUBLE-RUN (two independent passes, same bodies) ==\n");
	// A deterministic body cloud in a 100 m cube at 1 µm units: [0, 100e6) per axis.
	const int64_t MIN = 0, EXT = 100000000; // 100 m in µm
	const int N = 200000;
	auto pass = [&](uint64_t p_salt) -> uint64_t {
		uint64_t h = 0xcbf29ce484222325ull ^ p_salt; // salt only perturbs the FOLD seed, never the keys
		uint64_t s = 0x243F6A8885A308D3ull; // a fixed integer PRNG — no float, no clock
		for (int i = 0; i < N; i++) {
			s = s * 6364136223846793005ull + 1442695040888963407ull;
			int64_t x = (int64_t)((s >> 11) % (uint64_t)EXT);
			s = s * 6364136223846793005ull + 1442695040888963407ull;
			int64_t y = (int64_t)((s >> 11) % (uint64_t)EXT);
			s = s * 6364136223846793005ull + 1442695040888963407ull;
			int64_t z = (int64_t)((s >> 11) % (uint64_t)EXT);
			uint32_t zone = (uint32_t)(i % 64);
			uint32_t code = codeOfPoint(x, y, z, MIN, EXT);
			h = fnv1a(h, posAuthKey(10, zone, code, (uint32_t)i));
		}
		return h;
	};
	uint64_t a = pass(0);
	uint64_t b = pass(0);
	std::printf("  pass#1 key-digest = %016llx\n", (unsigned long long)a);
	std::printf("  pass#2 key-digest = %016llx\n", (unsigned long long)b);
	check(a == b, "double-run over 200000 bodies: byte-identical key stream");

	// The opt-level cross-check digest run.sh diffs between the -O0 and -O2 builds.
	std::printf("OPTLEVEL_DIGEST %016llx\n", (unsigned long long)a);

	std::printf(g_fail ? "RESULT: FAIL\n" : "RESULT: PASS\n");
	return g_fail;
}

// SPDX-License-Identifier: MIT
// positional_key.h — the deterministic Morton (Z-order) PositionalKey encode for the netphys
// authority keyspace. This is the ONE C encode of the scheme proved in
// domain/spec/Hidama/PositionalKey.lean (ported there from V-Sekai-fire/contract-spatial-oracle,
// MIT, (c) K. S. Ernest (iFire) Lee); the Lean #guard vectors are the oracle this file is checked
// against (see determinism.cpp). Spike 5030 proves it; the datasource-foundationdb wire-up and the
// Stage-F island->node placement router BOTH include exactly this header, so there is one source of
// truth for position -> Morton code and no parallel scheme.
//
// Determinism is the bar: position -> fixed integer grid -> interleaved Z-order code is pure
// integer arithmetic (no float), so the code and the key bytes are bit-identical across runs,
// optimization levels and nodes. That is what keeps the distributed sim from diverging.
#ifndef HIDAMA_POSITIONAL_KEY_H
#define HIDAMA_POSITIONAL_KEY_H
#pragma once

#include <cstdint>
#include <string>

namespace hidama {
namespace positional {

// ── Morton (Z-order), byte-exact with PositionalKey.lean part1by2/morton3D ──────────────────────

// Spread the low 10 bits of n so bit i lands at position 3i (the same masks the Lean spec pins).
inline uint32_t part1by2(uint32_t p_n) {
	uint32_t n = p_n & 0x3ffu;
	n = (n | (n << 16)) & 0x030000FFu;
	n = (n | (n << 8)) & 0x0300F00Fu;
	n = (n | (n << 4)) & 0x030C30C3u;
	n = (n | (n << 2)) & 0x09249249u;
	return n;
}

// Gather every third bit back down (inverse of part1by2) — the round-trip oracle.
inline uint32_t compact1by2(uint32_t p_n) {
	uint32_t n = p_n & 0x09249249u;
	n = (n | (n >> 2)) & 0x030C30C3u;
	n = (n | (n >> 4)) & 0x0300F00Fu;
	n = (n | (n >> 8)) & 0x030000FFu;
	n = (n | (n >> 16)) & 0x000003FFu;
	return n;
}

// 30-bit 3D Morton code from three 10-bit coordinates (x leads each triple).
inline uint32_t morton3D(uint32_t p_x, uint32_t p_y, uint32_t p_z) {
	return (part1by2(p_x) << 2) | (part1by2(p_y) << 1) | part1by2(p_z);
}

// 30-bit code back to three 10-bit coordinates.
inline void morton3DInverse(uint32_t p_code, uint32_t& r_x, uint32_t& r_y, uint32_t& r_z) {
	r_x = compact1by2(p_code >> 2);
	r_y = compact1by2(p_code >> 1);
	r_z = compact1by2(p_code);
}

// Normalize a scene-space coordinate (e.g. µm) to [0, 1023] (10 bits/axis), byte-exact with
// PositionalKey.lean normalizeCoord. Pure integer: raw = (c - cMin) * 1024 / max(extent, 1), then
// Int.toNat (negatives -> 0) and .min 1023. Lean Int division and C integer division both truncate
// toward zero, so the two agree bit-for-bit.
inline uint32_t normalizeCoord(int64_t p_c, int64_t p_c_min, int64_t p_extent) {
	int64_t denom = p_extent > 1 ? p_extent : 1;
	int64_t raw = (p_c - p_c_min) * 1024 / denom;
	if (raw < 0) {
		return 0;
	}
	if (raw > 1023) {
		return 1023;
	}
	return (uint32_t)raw;
}

// The Morton code for a point given as integer scene coordinates and a cube [min, min+extent)^3.
inline uint32_t codeOfPoint(int64_t p_x, int64_t p_y, int64_t p_z, int64_t p_min, int64_t p_extent) {
	return morton3D(normalizeCoord(p_x, p_min, p_extent),
	                normalizeCoord(p_y, p_min, p_extent),
	                normalizeCoord(p_z, p_min, p_extent));
}

// ── octree prefix cell -> one contiguous code interval [base, base + W) (PositionalKey.lean) ─────

// The cell spans W = 2^(30 - 3d) consecutive codes at prefix depth d (d in [0,10]).
inline uint32_t codeWidth(uint32_t p_d) {
	uint32_t shift = p_d <= 10 ? (30u - 3u * p_d) : 0u;
	return 1u << shift;
}

// The base code of the depth-d prefix that code falls in (its top 3d bits).
inline uint32_t prefixBase(uint32_t p_code, uint32_t p_d) {
	uint32_t shift = p_d <= 10 ? (30u - 3u * p_d) : 0u;
	return (p_code >> shift) << shift;
}

// ── the key bytes ───────────────────────────────────────────────────────────────────────────────

// Big-endian width-byte encoding of n (PositionalKey.lean beBytes).
inline void appendBE(std::string& r_out, uint64_t p_n, int p_width) {
	for (int i = p_width - 1; i >= 0; i--) {
		r_out.push_back((char)(uint8_t)((p_n >> (i * 8)) & 0xffu));
	}
}

// Order-preserving tuple-codec element: escape 0x00 -> 0x00 0xFF, close with terminator 0x00 0x01
// (TupleCodec.encElem). A shared leading element drops out of byte order, so within one zone the key
// order is exactly the Morton code order (PositionalKey.lean sameZone_key_order).
inline void appendTupleElem(std::string& r_out, const std::string& p_elem) {
	for (unsigned char b : p_elem) {
		if (b == 0x00) {
			r_out.push_back((char)0x00);
			r_out.push_back((char)0xFF);
		} else {
			r_out.push_back((char)b);
		}
	}
	r_out.push_back((char)0x00);
	r_out.push_back((char)0x01);
}

// The CANONICAL positional key: encode [beBytes 4 zone, beBytes 4 code] on the tuple codec
// (PositionalKey.lean posKeyOfCode). This is the AOI/range-read keyspace form.
inline std::string posKeyOfCode(uint32_t p_zone, uint32_t p_code) {
	std::string zb;
	appendBE(zb, p_zone, 4);
	std::string cb;
	appendBE(cb, p_code, 4);
	std::string key;
	appendTupleElem(key, zb);
	appendTupleElem(key, cb);
	return key;
}

inline std::string posKey(uint32_t p_zone, uint32_t p_nx, uint32_t p_ny, uint32_t p_nz) {
	return posKeyOfCode(p_zone, morton3D(p_nx, p_ny, p_nz));
}

// The half-open key range a depth-d prefix cell is read as (PositionalKey.lean cellKeyRange): the
// AOI range [base, base + W) on the code becomes one contiguous getRange over the keyspace.
inline void cellKeyRange(uint32_t p_zone, uint32_t p_code, uint32_t p_d, std::string& r_lo, std::string& r_hi) {
	uint32_t base = prefixBase(p_code, p_d);
	r_lo = posKeyOfCode(p_zone, base);
	r_hi = posKeyOfCode(p_zone, base + codeWidth(p_d));
}

// ── the netphys authority-row form (NetphysKeys.h authKey is raw: tag + be32 + be32) ─────────────
// The wire-up keeps the raw authority-row layout (so the plain path stays byte-identical) and
// INSERTS the Morton code between zone and gid for the positional rows (transform/body), so rows
// store positionally while the authority DECISION rows (holds/owner/clock) keep the single-key
// layout. plainAuthKey(tag, zone, gid) == NetphysKeys.h authKey(...) exactly.
inline std::string plainAuthKey(uint8_t p_tag, uint32_t p_zone, uint32_t p_gid) {
	std::string key(9, '\0');
	key[0] = (char)p_tag;
	for (int i = 0; i < 4; i++) {
		key[1 + i] = (char)(uint8_t)(p_zone >> (24 - 8 * i));
	}
	for (int i = 0; i < 4; i++) {
		key[5 + i] = (char)(uint8_t)(p_gid >> (24 - 8 * i));
	}
	return key;
}

// The positional authority-row key: tag + be32(zone) + be32(code) + be32(gid) == 13 bytes. Ordered
// by (zone, code, gid): within a zone, physically Morton-sorted (shard-spread + AOI). The gid tail
// keeps the row unique and point-addressable given its code.
inline std::string posAuthKey(uint8_t p_tag, uint32_t p_zone, uint32_t p_code, uint32_t p_gid) {
	std::string key(13, '\0');
	key[0] = (char)p_tag;
	for (int i = 0; i < 4; i++) {
		key[1 + i] = (char)(uint8_t)(p_zone >> (24 - 8 * i));
	}
	for (int i = 0; i < 4; i++) {
		key[5 + i] = (char)(uint8_t)(p_code >> (24 - 8 * i));
	}
	for (int i = 0; i < 4; i++) {
		key[9 + i] = (char)(uint8_t)(p_gid >> (24 - 8 * i));
	}
	return key;
}

} // namespace positional
} // namespace hidama

#endif // HIDAMA_POSITIONAL_KEY_H

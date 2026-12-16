// Offline port-correctness checks for the EntityPacket codec + the Makima predictor.
// Run: node net/selftest.mjs   (no browser, no server, no FDB).
import assert from "node:assert/strict";
import * as EP from "./entity-packet.mjs";
import { dispUm, predictPosUm } from "./predict.mjs";
import * as PR from "./predict.mjs";
import * as ROT from "./rot.mjs";
import { SandboxState } from "./reconcile.mjs";
import { ownerUrlOf } from "./config.mjs";

let pass = 0;
const ok = (c, m) => { assert.ok(c, m); console.log("  ok:", m); pass++; };

// 1. class/owner + command sub_index — the #guard vectors in EntityPacket.lean
{
	const a = EP.splitClassOwner(0x80000009);
	ok(a && a.cls === EP.Class.command && a.owner === 9, "splitClassOwner 0x80000009 -> (command, 9)");
	ok(EP.splitClassOwner(0x09000001) === null, "splitClassOwner 0x09000001 -> null (unlisted class)");
	const c = EP.splitCommandSubIndex(0x004e0065);
	ok(c && c.type === 101 && c.used === 78, "splitCommandSubIndex 0x004E0065 -> (101, 78)");
	ok(EP.splitCommandSubIndex(0x004f0065) === null, "splitCommandSubIndex 0x004F0065 -> null (used > 78)");
}

// 2. codec round-trip (decode(encode p) == p) + reserved tail zeroed
{
	const p = {
		gid: 42, posUm: [1234567890123n, -9999n, 1n],
		vel: [100, -200, 32767], accel: [-1, 2, -1000],
		hlc: (123456n << 16n) | 7n, classOwner: (EP.Class.node << 24) | 0x010203,
		subIndex: 9, rot: [10, -20, 30],
		payload: new Uint8Array(EP.PAYLOAD_LEN).fill(0xab),
	};
	const b = EP.encode(p);
	ok(b.length === EP.SIZE, "encode -> 100 bytes");
	const q = EP.decode(b);
	ok(
		q.gid === p.gid && q.posUm[0] === p.posUm[0] && q.posUm[1] === p.posUm[1] && q.posUm[2] === p.posUm[2] &&
		q.vel[2] === 32767 && q.accel[2] === -1000 && q.hlc === p.hlc &&
		q.classOwner === (p.classOwner >>> 0) && q.subIndex === 9 && q.rot[1] === -20 &&
		q.payload.every((value) => value === 0xab) && q.payload.length === EP.PAYLOAD_LEN,
		"decode(encode(p)) == p (a node's payload intact; net/prop-payload-gate.mjs holds a prop's)",
	);
	ok(b[98] === 0 && b[99] === 0, "reserved tail bytes zeroed");
}

// 2b. swing-twist rot codes pivot on the canonical Mat3: codesToBasis is a proper rotation (det +1,
// orthonormal), and codes→basis→codes round-trips — mirroring HidamaRot.lean isRotation / roundTrips.
{
	// The #guard sample codes from domain/rot/HidamaRot.lean, away from the π-swing / ±π-twist edges.
	const samples = [
		[0, 0, 0], [1000, 0, 0], [0, 1000, 0], [0, 0, 1000], [5000, -5000, 10000],
		[-3000, 7000, -20000], [8000, 8000, 6000], [-6000, 6000, -6000], [2000, -9000, 16000], [10000, -1000, 25000],
	];
	const absI = (a, b) => Math.abs(a - b);
	// HidamaRot.isRotation: M·Mᵀ == I and det M == +1.
	const det3 = (m) => m[0][0] * (m[1][1] * m[2][2] - m[1][2] * m[2][1]) - m[0][1] * (m[1][0] * m[2][2] - m[1][2] * m[2][0]) + m[0][2] * (m[1][0] * m[2][1] - m[1][1] * m[2][0]);
	const isRotation = (m) => {
		let maxOff = 0;
		for (let i = 0; i < 3; i++) for (let j = 0; j < 3; j++) {
			const dot = m[i][0] * m[j][0] + m[i][1] * m[j][1] + m[i][2] * m[j][2];
			maxOff = Math.max(maxOff, Math.abs(dot - (i === j ? 1 : 0)));
		}
		return maxOff < 1e-6 && Math.abs(det3(m) - 1) < 1e-6;
	};
	let trips = 0, rots = 0;
	for (const c of samples) {
		const m = ROT.codesToBasis(c[0], c[1], c[2]);
		if (isRotation(m)) rots++;
		const d = ROT.basisToCodes(m);
		if (absI(d[0], c[0]) <= 2 && absI(d[1], c[1]) <= 2 && absI(d[2], c[2]) <= 2) trips++;
	}
	ok(rots === samples.length, "codesToBasis is a proper rotation (orthonormal, det +1) for every sample");
	ok(trips === samples.length, "rot codes round-trip codes→basis→codes within 2 LSB (HidamaRot roundTrips)");
	// angular velocity is a rotation-vector rate, not euler: deterministic, odd fixed-point.
	ok(EP.quantAngVel(1) === 1024 && EP.quantAngVel(-1) === -1024 && EP.quantAngVel(0) === 0,
		"quantAngVel(±1 rad/s) == ±1024 (odd), quantAngVel(0) == 0");
}

// 3. request/reply framing (big-endian)
{
	const r = EP.encodeRequest(EP.Op.GRAB, 7, 101, 202);
	ok(r.length === 13 && r[0] === 0 && r[4] === 7 && r[8] === 101 && r[12] === 202,
		"encodeRequest GRAB zone=7 gid=101 player=202 (big-endian)");
	const rep = new Uint8Array([EP.Outcome.CONFLICT, 0, 0, 0, 101]);
	const d = EP.decodeReply(rep);
	ok(d.outcome === EP.Outcome.CONFLICT && d.gid === 101, "decodeReply -> (CONFLICT, 101)");
}

// 4. predictor: zero displacement, and the constant-velocity cap (dispUm const-max == vmax*lag)
{
	for (const lag of [1, 2, 6, 30, 255]) for (const vmax of [500000, 1000000]) {
		ok(dispUm(0, 0, 0, 0, lag, vmax) === 0n, `dispUm zero (lag=${lag}) == 0`);
		ok(dispUm(32767, 32767, 32767, 32767, lag, vmax) === BigInt(vmax) * BigInt(lag),
			`dispUm const-max (lag=${lag}, vmax=${vmax}) == vmax*lag`);
	}
}

// 4b. orientation prediction: a verbatim port of Godot Animation::spherical_makima_interpolate_in_time
// (and makima_interpolate_in_time / makima_tangent / akima_extrapolate) — the real modified-Akima
// spherical interpolator, NOT Catmull, NOT per-axis linear, NOT euler.
{
	const angOf = (q) => 2 * Math.atan2(Math.hypot(q.x, q.y, q.z), Math.abs(q.w)); // angle about one axis
	const qAxis = (axis, a) => { const h = a / 2, s = Math.sin(h); return { x: axis[0] * s, y: axis[1] * s, z: axis[2] * s, w: Math.cos(h) }; };
	const close = (a, b, tol) => Math.abs(a - b) <= tol;
	const ax = [0, 1, 0];

	// Ported scalar makima_interpolate_in_time matches the canonical formula (values hand-derived from
	// animation.cpp L2534-2561). Linear ramp -> midpoint 1.5; a non-linear sample -> 2.4666…
	ok(close(ROT.makimaInterpolateInTime(1, 2, 0, 3, -1, 4, 0.5, 1, -1, 2, -2, 3), 1.5, 1e-12),
		"makimaInterpolateInTime linear ramp (weight .5) == 1.5");
	ok(close(ROT.makimaInterpolateInTime(1, 4, 0, 3, -2, 10, 0.5, 1, -1, 2, -2, 3), 2.466666666666667, 1e-12),
		"makimaInterpolateInTime non-linear sample == 2.4666… (matches the canonical formula)");
	// makima_tangent is the modified-Akima weighting (NOT a Catmull central tangent)…
	ok(close(ROT.makimaTangent(0, 1, 2, 100), 1.0099667774086378, 1e-12) && ROT.makimaTangent(0, 1, 2, 100) !== 1.5,
		"makimaTangent is modified-Akima (weighted), not Catmull central (0,1,2,100 -> 1.00997, not 1.5)");
	// …and it is ratio-identical to predict.mjs tang() (its integer weights are 2× these), exact here.
	ok(Number(PR.tang(0n, 10n, 10n, 0n)) === ROT.makimaTangent(0, 10, 10, 0) && ROT.makimaTangent(0, 10, 10, 0) === 10,
		"makimaTangent ratio-identical to predict.mjs tang() (same modified-Akima)");

	// lag = 0 returns the L orientation exactly.
	const hist = [0.4, 0.5, 0.6, 0.7].map((a) => qAxis(ax, a));
	ok(close(angOf(ROT.predictOrientation(...hist, 0)), 0.7, 1e-4), "predictOrientation lag=0 returns the L orientation");

	// Static history -> prediction holds.
	const qS = qAxis([1, 0, 0], 0.4);
	ok(close(angOf(ROT.predictOrientation(qS, qS, qS, qS, 10)), 0.4, 1e-4), "predictOrientation static history holds");

	// Constant ω about Y: keyframes 0, .2, .4, .6 rad. Extrapolating `lag` ticks past L continues to
	// (0.6 + lag*0.2) rad — a constant-ω sequence makes the Akima tangents constant, so this is exact.
	const step = 0.2;
	for (const lag of [1, 2, 3]) {
		const q = ROT.predictOrientation(...[0, 1, 2, 3].map((k) => qAxis(ax, k * step)), lag);
		ok(close(angOf(q), (3 + lag) * step, 3e-3),
			`predictOrientation const-ω extrapolates to ${((3 + lag) * step).toFixed(1)} rad (lag=${lag})`);
	}

	// End to end through the wire codes.
	const codes = (a) => ROT.quatToCodes(qAxis(ax, a));
	const ghost = ROT.predictRotCodes(...[0, 1, 2, 3].map((k) => codes(k * step)), 1);
	ok(close(angOf(ROT.codesToQuat(ghost[0], ghost[1], ghost[2])), 4 * step, 6e-3),
		"predictRotCodes (codes -> spherical makima -> codes) extrapolates one tick of constant ω");
}

// 5. odd-symmetry over the spec's exact predictVectors LCG: dispUm(-v..) == -dispUm(v..)
{
	const MASK = (1n << 64n) - 1n;
	let x = 0x9e3779b97f4a7c15n;
	const lags = [1, 2, 6, 30, 255, 7, 100];
	const vmaxs = [500000, 166667, 1000000, 333333];
	let checked = 0;
	for (let i = 0; i < 200; i++) {
		const v = [];
		for (let j = 0; j < 4; j++) {
			x = (x * 6364136223846793005n + 1442695040888963407n) & MASK;
			const raw = Number((x >> 33n) % 65535n) - 32767;
			const pick = (x >> 20n) % 16n;
			v.push(pick === 0n ? 32767 : pick === 1n ? -32767 : pick === 2n ? 0 : raw);
		}
		const lag = lags[i % lags.length];
		const vmax = vmaxs[Math.floor(i / 7) % vmaxs.length];
		const d = dispUm(v[0], v[1], v[2], v[3], lag, vmax);
		const dn = dispUm(-v[0], -v[1], -v[2], -v[3], lag, vmax);
		assert.ok(dn === -d, `odd-symmetry failed at i=${i}: ${dn} != ${-d}`);
		checked++;
	}
	ok(checked === 200, `odd-symmetry holds over ${checked} predictVectors inputs`);
}

// 6. predictPosUm saturates to Int64
ok(
	predictPosUm(9223372036854775807n, 32767, 32767, 32767, 32767, 255, 1000000) === 9223372036854775807n,
	"predictPosUm saturates to I64_MAX",
);

// 7. Stage F: the union feed dedupes by (subIndex == island zone, gid), never gid alone, and routing
//    derives the /owner discovery url from the cert-hash endpoint.
{
	const mk = (zone, gid, owner) => ({
		gid, posUm: [0n, 0n, 0n], vel: [0, 0, 0], accel: [0, 0, 0], hlc: 0n,
		classOwner: (EP.Class.prop << 24) | (owner & 0xffffff), subIndex: zone, rot: [0, 0, 0], angVel: [0, 0, 0],
		payload: new Uint8Array(0),
	});
	const feed = new SandboxState();
	feed.ingest(mk(7777, 1, 101)); // island A, gid 1, held by player 101
	feed.ingest(mk(7778, 1, 202)); // island B, SAME gid 1, held by player 202
	ok(feed.tracks.size === 2, "two islands' gid-1 cubes are distinct tracks (subIndex, gid)");
	ok(feed.get(7777, 1).ownerId === 101 && feed.get(7778, 1).ownerId === 202, "each island's gid-1 keeps its own owner");
	ok(feed.heldByOther(7778, 1, 101) && !feed.heldByOther(7777, 1, 101), "heldByOther is per (zone, gid)");
	feed.ingest(mk(7777, 1, 303)); // a newer sample for A's gid 1 updates in place (dedupe, not a 3rd track)
	ok(feed.tracks.size === 2 && feed.get(7777, 1).ownerId === 303, "re-ingest dedupes in place");

	const cfg = { discoveryUrl: "https://host:7444/cert-hash" };
	ok(ownerUrlOf(cfg, 7778) === "https://host:7444/owner?zone=7778", "ownerUrlOf derives /owner from /cert-hash");
}

console.log(`\nALL ${pass} CHECKS PASSED`);

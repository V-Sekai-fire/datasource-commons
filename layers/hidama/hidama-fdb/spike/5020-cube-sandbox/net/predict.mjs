// Integer Makima dead-reckoning — a JS/BigInt port of EntityPacket/Predict.lean (dispUm).
// Both ends must compute the SAME prediction, so every division is written down: all but the last
// truncate toward zero (BigInt `/`, matching Lean Int.tdiv / C `/`); the last rounds half away from
// zero (rdiv). Intermediates reach lag^4 * PQ * vmax, well past 2^53 — BigInt is mandatory.

export const PQ = 65536n;
export const RAW_MAX = 32767n;

const absI = (x) => (x < 0n ? -x : x);
const B = (x) => BigInt(x);

// Modified-Akima tangent through four scaled velocity samples (Godot makima_interpolate_in_time).
// Exported so the rotation predictor (net/rot.mjs) uses the IDENTICAL Akima weighting in log space.
export function tang(p0, p1, p2, p3) {
	const w1 = 2n * absI(p3 - p2) + absI(p3 + p2);
	const w2 = 2n * absI(p1 - p0) + absI(p1 + p0);
	const s = w1 + w2;
	return s === 0n ? (p1 + p2) / 2n : (w1 * p1 + w2 * p2) / s;
}

// Round half away from zero; d > 0.
function rdiv(n, d) {
	return n >= 0n ? (2n * n + d) / (2n * d) : -((-2n * n + d) / (2n * d));
}

// Closed-form sums over k = 1..lag of the cubic Hermite numerators.
function coeffs(lag) {
	const s1 = (lag * (lag + 1n)) / 2n;
	const s2 = (lag * (lag + 1n) * (2n * lag + 1n)) / 6n;
	const s3 = s1 * s1;
	return [
		2n * s3 - 3n * lag * s2 + lag * lag * lag * lag,
		s3 - 2n * lag * s2 + lag * lag * s1,
		-2n * s3 + 3n * lag * s2,
		s3 - lag * s2,
	];
}

function dispWith(rd, vpp, vp, vf, vt, lag, vmax) {
	if (lag <= 0n) return 0n;
	const aFrom = (vt - vf) * PQ;
	const aPre = lag * (vf - vp) * PQ;
	const aPP = lag * (vp - vpp) * PQ;
	const aPost = 2n * aFrom - aPre;
	const aPost2 = 2n * aPost - aFrom;
	const tf = tang(aPP, aPre, aFrom, aPost);
	const tt = tang(aPre, aFrom, aPost, aPost2);
	const [ca, cb, cc, cd] = coeffs(lag);
	const n = ca * vf * PQ + cb * tf + cc * vt * PQ + cd * tt;
	const d = rd(n * vmax, RAW_MAX * PQ * lag * lag * lag);
	const cap = vmax * lag;
	return d > cap ? cap : d < -cap ? -cap : d;
}

/**
 * Predicted displacement in micrometres of one axis, clamped to +-(vmax*lag).
 * Samples are the velocity codes at L-2, L-1, L and L+lag; lag ticks ahead; vmax µm/tick full-scale.
 * Accepts Number or BigInt; returns BigInt.
 */
export function dispUm(vpp, vp, vf, vt, lag, vmax) {
	return dispWith(rdiv, B(vpp), B(vp), B(vf), B(vt), B(lag), B(vmax));
}

const I64_MAX = 9223372036854775807n;
const I64_MIN = -9223372036854775808n;

/** Position at L+lag, saturated to Int64. `base` is the acked posUm (BigInt). */
export function predictPosUm(base, vpp, vp, vf, vt, lag, vmax) {
	const p = B(base) + dispUm(vpp, vp, vf, vt, lag, vmax);
	return p > I64_MAX ? I64_MAX : p < I64_MIN ? I64_MIN : p;
}

// Orientation does NOT use this scalar predictor: rotation is not linear in angular velocity, and a
// per-axis scalar makima would be geometrically wrong. The orientation predictor is a port of Godot's
// Animation::spherical_makima_interpolate_in_time (modified-Akima on the quaternion sphere) and lives
// in net/rot.mjs. tang() above is exported so that port documents its ratio-identity; dispUm is for
// linear position only.

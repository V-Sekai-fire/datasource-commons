// The packet's swing-twist Int16 `rot` codes ↔ an orthonormal 3×3 rotation (Mat3) — a JS port of
// domain/rot/HidamaRot.lean (RotationStar / sinew-mocap lineage; no euler / Tait-Bryan anywhere).
// hidama stores `rot` verbatim as three Int16 codes: swing rotation-vector X, swing rotation-vector
// Z, and twist about +Y. The CANONICAL decode target is the Mat3 (a matrix is the full orthonormal
// rotation; quaternion and euler are narrowing views). The quaternion is DERIVED from the Mat3 only
// where the spherical makima and Babylon rendering need it. Pipeline: codes <-> Mat3 (canonical) ;
// Mat3 -> quaternion (Shepperd) and quaternion -> Mat3 (set_quaternion) transiently.

export const PI = 3.141592653589793;
export const SWING_LSB_PER_RAD = 32767 / PI;
export const TWIST_LSB_PER_RAD = 65536 / (2 * PI);

const clampI16 = (n) => (n > 32767 ? 32767 : n < -32768 ? -32768 : n);
// Float.round: nearest, ties away from zero — matches HidamaRot.swingCode.
const fround = (x) => (x >= 0 ? Math.round(x) : -Math.round(-x));

/** A swing rotation-vector component (radians) → Int16 code. */
export const swingCode = (v) => clampI16(fround(v * SWING_LSB_PER_RAD));
/** A twist angle (radians) → Int16 code, wrapped so π and -π share a code. */
export const twistCode = (theta) => {
	const k = fround(theta * TWIST_LSB_PER_RAD);
	return ((k + 32768) % 65536 + 65536) % 65536 - 32768;
};

// ── Mat3 (row-major [row][col]) and quaternion helpers (x, y, z, w) ───────────────────────────────
const quatFromAxisAngle = (ax, ay, az, ang) => {
	const h = ang / 2, s = Math.sin(h);
	return { x: ax * s, y: ay * s, z: az * s, w: Math.cos(h) };
};
const quatMul = (a, b) => ({
	x: a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
	y: a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
	z: a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
	w: a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
});
const quatNorm = (q) => {
	const n = Math.hypot(q.x, q.y, q.z, q.w) || 1;
	return { x: q.x / n, y: q.y / n, z: q.z / n, w: q.w / n };
};
const matMul = (A, B) => A.map((r, i) => [0, 1, 2].map((j) => r[0] * B[0][j] + r[1] * B[1][j] + r[2] * B[2][j]));
// HidamaRot.rodM3: the Rodrigues rotation matrix for angle θ about unit axis u (columns = u-rotated ex,ey,ez).
function rodM3(ux, uy, uz, theta) {
	const c = Math.cos(theta), s = Math.sin(theta), t = 1 - c;
	return [
		[c + ux * ux * t, ux * uy * t - uz * s, ux * uz * t + uy * s],
		[uy * ux * t + uz * s, c + uy * uy * t, uy * uz * t - ux * s],
		[uz * ux * t - uy * s, uz * uy * t + ux * s, c + uz * uz * t],
	];
}
// Basis::set_quaternion (basis.cpp): unit quaternion → Mat3.
function setQuaternion(q) {
	const d = q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w, s = 2 / d;
	const xs = q.x * s, ys = q.y * s, zs = q.z * s;
	const wx = q.w * xs, wy = q.w * ys, wz = q.w * zs;
	const xx = q.x * xs, xy = q.x * ys, xz = q.x * zs;
	const yy = q.y * ys, yz = q.y * zs, zz = q.z * zs;
	return [[1 - (yy + zz), xy - wz, xz + wy], [xy + wz, 1 - (xx + zz), yz - wx], [xz - wy, yz + wx, 1 - (xx + yy)]];
}
// Basis::get_quaternion (basis.cpp): Mat3 → quaternion (Shepperd). Input assumed a proper rotation.
function matToQuat(m) {
	const trace = m[0][0] + m[1][1] + m[2][2], t = [0, 0, 0, 0];
	if (trace > 0) {
		let r = Math.sqrt(trace + 1); t[3] = r * 0.5; r = 0.5 / r;
		t[0] = (m[2][1] - m[1][2]) * r; t[1] = (m[0][2] - m[2][0]) * r; t[2] = (m[1][0] - m[0][1]) * r;
	} else {
		const i = m[0][0] < m[1][1] ? (m[1][1] < m[2][2] ? 2 : 1) : (m[0][0] < m[2][2] ? 2 : 0), j = (i + 1) % 3, k = (i + 2) % 3;
		let r = Math.sqrt(m[i][i] - m[j][j] - m[k][k] + 1); t[i] = r * 0.5; r = 0.5 / r;
		t[3] = (m[k][j] - m[j][k]) * r; t[j] = (m[j][i] + m[i][j]) * r; t[k] = (m[k][i] + m[i][k]) * r;
	}
	return { x: t[0], y: t[1], z: t[2], w: t[3] };
}

/** Decode the three wire codes to the canonical Mat3: swing · twist (twist about +Y first). Port of
 *  HidamaRot.codesToBasis — rodM3(swingAxis, |rotVec|) · rodM3(+Y, θ). */
export function codesToBasis(sx, sz, tw) {
	const rx = sx / SWING_LSB_PER_RAD, rz = sz / SWING_LSB_PER_RAD, theta = tw / TWIST_LSB_PER_RAD;
	const ang = Math.sqrt(rx * rx + rz * rz); // swing angle = |rotation vector|
	const ax = ang < 1e-9 ? 1 : rx / ang, az = ang < 1e-9 ? 0 : rz / ang; // unit swing axis in the XZ plane
	return matMul(rodM3(ax, 0, az, ang), rodM3(0, 1, 0, theta));
}

/** Encode a Mat3 to the three wire codes. Port of HidamaRot.basisToCodes — swing-twist decompose about
 *  +Y, read the swing rotation-vector off the swing matrix's skew part, twist angle → code. */
export function basisToCodes(m) {
	// Swing-twist about +Y, done on the quaternion derived from the matrix, then taken back to a matrix.
	const q = quatNorm(matToQuat(m));
	const tl = Math.hypot(q.y, q.w);
	const theta = tl < 1e-9 ? 0 : 2 * Math.atan2(q.y, q.w);
	const twistInv = tl < 1e-9 ? { x: 0, y: 0, z: 0, w: 1 } : { x: 0, y: -q.y / tl, z: 0, w: q.w / tl };
	let sq = quatMul(q, twistInv);
	if (sq.w < 0) sq = { x: -sq.x, y: -sq.y, z: -sq.z, w: -sq.w };
	const sm = setQuaternion(sq); // the swing matrix
	const tr = Math.min(1, Math.max(-1, (sm[0][0] + sm[1][1] + sm[2][2] - 1) / 2));
	const ang = Math.acos(tr); // M3.rotAngle(swing, Id)
	const axRaw = [sm[2][1] - sm[1][2], sm[0][2] - sm[2][0], sm[1][0] - sm[0][1]]; // skew part
	const n = Math.hypot(axRaw[0], axRaw[1], axRaw[2]);
	const rv = n < 1e-9 ? [0, 0, 0] : [axRaw[0] / n * ang, axRaw[1] / n * ang, axRaw[2] / n * ang];
	return [swingCode(rv[0]), swingCode(rv[2]), twistCode(theta)];
}

// Derived views (pivot on the canonical Mat3; NOT a codes↔quaternion shortcut) for render/makima.
export const codesToQuat = (sx, sz, tw) => matToQuat(codesToBasis(sx, sz, tw));
export const quatToCodes = (q) => basisToCodes(setQuaternion(quatNorm(q)));

// ── spherical modified-Akima makima on the quaternion sphere S³ (orientation dead-reckoning) ──────
// A faithful, verbatim port of Godot's Animation::spherical_makima_interpolate_in_time and the scalar
// Animation::makima_interpolate_in_time / makima_tangent / akima_extrapolate it calls (canonical:
// github.com/godotengine/godot scene/resources/animation.cpp), plus the Quaternion helpers log / exp
// / slerp / inverse / dot / get_nearest_log (core/math/quaternion.cpp) and Basis(q).get_rotation_
// quaternion (core/math/basis.cpp set_quaternion + get_quaternion). This is the real modified-Akima
// spherical interpolator — NOT Godot's Catmull spherical_cubic_interpolate, NOT dispUm's velocity-
// integration variant, NOT a per-axis linear makima, NEVER euler. dispUm stays for linear position.

const CMP_EPSILON = 1e-5; // Godot CMP_EPSILON
const TAU = 2 * Math.PI;
const qDot = (a, b) => a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w;
const qNeg = (q) => ({ x: -q.x, y: -q.y, z: -q.z, w: -q.w });
const qInverse = (q) => ({ x: -q.x, y: -q.y, z: -q.z, w: q.w }); // conjugate (unit quaternion)
const sign = (x) => x < 0; // std::signbit: true when negative (incl. -0)

// Quaternion::get_axis / get_angle (quaternion.cpp).
function getAxis(q) {
	if (Math.abs(q.w) > 1 - CMP_EPSILON) return { x: q.x, y: q.y, z: q.z };
	const r = 1 / Math.sqrt(1 - q.w * q.w);
	return { x: q.x * r, y: q.y * r, z: q.z * r };
}
const getAngle = (q) => 2 * Math.acos(q.w);

// Quaternion::log (quaternion.cpp): pure-vector (axis·angle, 0), with the near-identity 2·xyz form.
function qLog(q) {
	if (Math.abs(q.w) > 1 - CMP_EPSILON) return { x: q.x * 2, y: q.y * 2, z: q.z * 2, w: 0 };
	const ax = getAxis(q), ang = getAngle(q);
	return { x: ax.x * ang, y: ax.y * ang, z: ax.z * ang, w: 0 };
}
// Quaternion::exp (quaternion.cpp): pure rotation-vector → unit quaternion.
function qExp(q) {
	const theta = Math.hypot(q.x, q.y, q.z);
	if (theta < CMP_EPSILON) return { x: 0, y: 0, z: 0, w: 1 };
	return quatFromAxisAngle(q.x / theta, q.y / theta, q.z / theta, theta);
}
// Quaternion::get_nearest_log (quaternion.cpp): shift log() by whole 4π phases nearest the neighbor.
function getNearestLog(q, lnNeighbor) {
	const PHASE = 2 * TAU, INV_PHASE = 1 / PHASE;
	const neighbor = { x: lnNeighbor.x, y: lnNeighbor.y, z: lnNeighbor.z };
	let axis = { x: q.x, y: q.y, z: q.z };
	const alen = Math.hypot(axis.x, axis.y, axis.z);
	const angle = 2 * Math.atan2(alen, q.w);
	if (alen < CMP_EPSILON) { const n = Math.hypot(neighbor.x, neighbor.y, neighbor.z) || 1; axis = { x: neighbor.x / n, y: neighbor.y / n, z: neighbor.z / n }; }
	else axis = { x: axis.x / alen, y: axis.y / alen, z: axis.z / alen };
	const phases = Math.round((neighbor.x * axis.x + neighbor.y * axis.y + neighbor.z * axis.z - angle) * INV_PHASE);
	const m = angle + phases * PHASE;
	return { x: axis.x * m, y: axis.y * m, z: axis.z * m, w: 0 };
}
// Quaternion::slerp (quaternion.cpp), verbatim; weight may exceed [0,1] to extrapolate.
function qSlerp(from, to, weight) {
	let cosom = qDot(from, to), to1 = to;
	if (cosom < 0) { cosom = -cosom; to1 = qNeg(to); }
	let s0, s1;
	if (1 - cosom > CMP_EPSILON) {
		const om = Math.acos(cosom), sinom = Math.sin(om);
		s0 = Math.sin((1 - weight) * om) / sinom; s1 = Math.sin(weight * om) / sinom;
	} else { s0 = 1 - weight; s1 = weight; }
	return { x: s0 * from.x + s1 * to1.x, y: s0 * from.y + s1 * to1.y, z: s0 * from.z + s1 * to1.z, w: s0 * from.w + s1 * to1.w };
}
// Quaternion::operator* (quaternion.cpp): the rotation `b`, then `a`.
function qMultiply(a, b) {
	return {
		x: a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
		y: a.w * b.y + a.y * b.w + a.z * b.x - a.x * b.z,
		z: a.w * b.z + a.z * b.w + a.x * b.y - a.y * b.x,
		w: a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
	};
}
export { qMultiply as multiplyQuaternions, qInverse as inverseQuaternion, qSlerp as slerpQuaternions, setQuaternion as quaternionToBasis };
// Basis(q).get_rotation_quaternion() — round-trips a unit quaternion through its rotation matrix
// (set_quaternion + get_quaternion, both above), canonicalizing the sign as Godot's flip-phase does.
const getRotationQuaternion = (q) => matToQuat(setQuaternion(q));

// Animation::akima_extrapolate / makima_tangent / makima_interpolate_in_time (animation.cpp), verbatim.
const akimaExtrapolate = (edge, edgeNext) => 2 * edge - edgeNext;
export function makimaTangent(p0, p1, p2, p3) {
	const w1 = Math.abs(p3 - p2) + Math.abs(p3 + p2) * 0.5;
	const w2 = Math.abs(p1 - p0) + Math.abs(p1 + p0) * 0.5;
	if (w1 + w2 === 0) return (p1 + p2) * 0.5;
	return (w1 * p1 + w2 * p2) / (w1 + w2);
}
export function makimaInterpolateInTime(from, to, pre, post, prePre, postPost, weight, toT, preT, postT, prePreT, postPostT) {
	const isToCoincident = toT === 0;
	const isPreCoincident = preT === 0;
	const isPostCoincident = postT - toT === 0;
	const isPrePreCoincident = preT - prePreT === 0;
	const isPostPostCoincident = postPostT - postT === 0;
	let mFrom = isToCoincident ? 0 : (to - from) / toT;
	let mPre = isPreCoincident ? 0 : (from - pre) / -preT;
	let mPost = isPostCoincident ? 0 : (post - to) / (postT - toT);
	if (isPreCoincident) mPre = isPostCoincident ? mFrom : akimaExtrapolate(mFrom, mPost);
	if (isPostCoincident) mPost = isPreCoincident ? mFrom : akimaExtrapolate(mFrom, mPre);
	const mPrePre = isPrePreCoincident ? akimaExtrapolate(mPre, mFrom) : (pre - prePre) / (preT - prePreT);
	const mPostPost = isPostPostCoincident ? akimaExtrapolate(mPost, mFrom) : (postPost - post) / (postPostT - postT);
	const tFrom = makimaTangent(mPrePre, mPre, mFrom, mPost);
	const tTo = makimaTangent(mPre, mFrom, mPost, mPostPost);
	const s2 = weight * weight, s3 = s2 * weight;
	return (2 * s3 - 3 * s2 + 1) * from + (s3 - 2 * s2 + weight) * toT * tFrom + (-2 * s3 + 3 * s2) * to + (s3 - s2) * toT * tTo;
}

/** Animation::spherical_makima_interpolate_in_time (animation.cpp), ported verbatim (from = p_from). */
export function sphericalMakimaInterpolateInTime(pFrom, pTo, pPre, pPost, pPrePre, pPostPost, weight, toT, preT, postT, prePreT, postPostT) {
	let fromQ = getRotationQuaternion(pFrom), preQ = getRotationQuaternion(pPre), toQ = getRotationQuaternion(pTo);
	let postQ = getRotationQuaternion(pPost), prePreQ = getRotationQuaternion(pPrePre), postPostQ = getRotationQuaternion(pPostPost);
	// Flip to shortest path, inner → outer.
	const flip1 = sign(qDot(fromQ, preQ)); preQ = flip1 ? qNeg(preQ) : preQ;
	const flip0 = flip1 ? qDot(preQ, prePreQ) <= 0 : sign(qDot(preQ, prePreQ)); prePreQ = flip0 ? qNeg(prePreQ) : prePreQ;
	const flip2 = sign(qDot(fromQ, toQ)); toQ = flip2 ? qNeg(toQ) : toQ;
	const flip3 = flip2 ? qDot(toQ, postQ) <= 0 : sign(qDot(toQ, postQ)); postQ = flip3 ? qNeg(postQ) : postQ;
	const flip4 = flip3 ? qDot(postQ, postPostQ) <= 0 : sign(qDot(postQ, postPostQ)); postPostQ = flip4 ? qNeg(postPostQ) : postPostQ;
	const blendQ = quatNorm(qSlerp(fromQ, toQ, weight));
	const inv = qInverse(blendQ);
	const lnFrom = qLog(quatMul(inv, fromQ));
	const lnTo = qLog(quatMul(inv, toQ));
	const lnPre = qLog(quatMul(inv, preQ));
	const lnPost = qLog(quatMul(inv, postQ));
	const lnPrePre = getNearestLog(quatMul(inv, prePreQ), lnPre);
	const lnPostPost = getNearestLog(quatMul(inv, postPostQ), lnPost);
	const ln = { w: 0 };
	for (const c of ["x", "y", "z"]) {
		ln[c] = makimaInterpolateInTime(lnFrom[c], lnTo[c], lnPre[c], lnPost[c], lnPrePre[c], lnPostPost[c], weight, toT, preT, postT, prePreT, postPostT);
	}
	return quatMul(blendQ, qExp(ln));
}

/**
 * Predicted orientation `lag` ticks past the newest sample L, by the spherical modified-Akima makima
 * above. s0..s3 are the orientations reconstructed from the swing-twist `rot` code history at ticks
 * L-3, L-2, L-1, L. The active segment is L-1(from) → L(to); post and post_post are clamped to L
 * (coincident time, Godot's track-end handling via akima_extrapolate). Unit tick spacing puts L+lag
 * at weight = 1 + lag; lag = 0 returns L exactly. Float, so nothing on the page calls it: it is the
 * reference net/rotation-gate.mjs measures the integer kernel (net/entity_predict_rot.mjs) against.
 */
export function predictOrientation(s0, s1, s2, s3, lag) {
	return sphericalMakimaInterpolateInTime(s2, s3, s1, s3, s0, s3, 1 + lag, 1, -1, 1, -2, 1);
}

/** Ghost orientation at L+lag as wire codes. Pivots on the canonical Mat3: codes → Mat3
 *  (codesToBasis) → derived quaternion → spherical makima → Mat3 (set_quaternion) → codes
 *  (basisToCodes). Each argument is an [sx, sz, tw] code triple. */
export function predictRotCodes(c0, c1, c2, c3, lag) {
	const M = (c) => matToQuat(codesToBasis(c[0], c[1], c[2])); // codes -> Mat3 -> derived quaternion
	const q = predictOrientation(M(c0), M(c1), M(c2), M(c3), lag);
	return basisToCodes(setQuaternion(q)); // makima quaternion -> Mat3 -> codes
}

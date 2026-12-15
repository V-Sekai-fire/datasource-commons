// Gates for a held cube's loop over bad internet: page, lossy uplink, the authority's hold as netphysd runs
// it, lossy downlink, viewer. Every run is seeded, so a failure names the seed that replays it. The page
// never takes reordered frames for a world reset (F1). Each F2-F4 test holds netphysd's wire to a bound
// until the change it names lands.
// Run: node net/bad-internet-gate.mjs

import assert from "node:assert/strict";
import { suite } from "./check.mjs";
import { Class, V_MAX_UM_PER_TICK } from "./entity-packet.mjs";
import {
	CUBE_A_HALF_UM_PER_TICK2, DEFAULT_DELTA_FAIL_TICKS, aHalfOf, ghostBound, latencyTicksFloor, perNeighborLatencyTicks,
} from "./ghost-bound.mjs";
import { HeldCubePrediction, KEYFRAME_TICKS, POSITION_EPSILON_UM, TICK_HZ } from "./held-cube-prediction.mjs";
import { RAW_MAX, dispUm } from "./predict.mjs";
import { SandboxState } from "./reconcile.mjs";
import { PREDICTION_HORIZON_TICKS, SampleClock } from "./sample-clock.mjs";

const { test, run } = suite("bad internet");

const TICK_MS = 1000 / TICK_HZ;
const ZONE = 7777;
const GID = 4;
const HOLDER = 101;
const RESET_SHOWS_WITHIN_MS = 250;
const UM_PER_CODE = V_MAX_UM_PER_TICK / Number(RAW_MAX);
const EPSILON_UM = Number(POSITION_EPSILON_UM);
const ONE_M_PER_S = 1000000 / TICK_HZ;
const FUZZ_SEEDS = 20;
const FUZZ_TICKS = 640;
const FLUSH_SPREAD_MS = 3;

const ticksOf = (ms) => Math.ceil(ms / TICK_MS);
const range = (from, to) => Array.from({ length: Math.max(0, to - from) }, (_, index) => from + index);
const distance = (a, b) => Math.hypot(...[0, 1, 2].map((axis) => Number(a[axis]) - Number(b[axis])));

// Mulberry32, so a seed replays a run exactly.
function seededRandom(seed) {
	let state = seed >>> 0;
	return () => {
		state = (state + 0x6d2b79f5) >>> 0;
		let mixed = Math.imul(state ^ (state >>> 15), state | 1);
		mixed ^= mixed + Math.imul(mixed ^ (mixed >>> 7), mixed | 61);
		return ((mixed ^ (mixed >>> 14)) >>> 0) / 4294967296;
	};
}

// netphys_velocity_code_from_um_per_tick: a step in µm per tick as a velocity code, rounded half away
// from zero and clamped to full scale.
function velocityCode(umPerTick) {
	const scaled = BigInt(Math.round(Number(umPerTick))) * RAW_MAX;
	const full = BigInt(V_MAX_UM_PER_TICK);
	const code = scaled >= 0n ? (2n * scaled + full) / (2n * full) : -((-2n * scaled + full) / (2n * full));
	return Number(code > RAW_MAX ? RAW_MAX : code < -RAW_MAX ? -RAW_MAX : code);
}

const HELD_ROTATION = [120, -40, 900];
const poseOf = (positionUm, velocityUmPerTick) => ({
	posUm: positionUm.map((value) => BigInt(Math.round(value))),
	velCodes: velocityUmPerTick.map(velocityCode),
	rotCodes: HELD_ROTATION,
});

// A 0.3 m circle at half a turn a second: 0.94 m/s, turning at 2.96 m/s², under gravity's 9.81.
const SWING_RADIUS_UM = 300000;
const SWING_SPEED_UM_PER_TICK = (2 * Math.PI * SWING_RADIUS_UM * 0.5) / TICK_HZ;
function swing(tick) {
	const angle = (2 * Math.PI * 0.5 * tick) / TICK_HZ;
	return poseOf([SWING_RADIUS_UM * Math.cos(angle), 1200000, SWING_RADIUS_UM * Math.sin(angle)],
		[-SWING_SPEED_UM_PER_TICK * Math.sin(angle), 0, SWING_SPEED_UM_PER_TICK * Math.cos(angle)]);
}

// Along x at `before` µm per tick until `atTick`, and at `after` from then on: one velocity step.
const velocityStep = (before, after, atTick) => (tick) =>
	poseOf([before * Math.min(tick, atTick) + after * Math.max(0, tick - atTick), 1200000, 0], [tick < atTick ? before : after, 0, 0]);

// From rest to `speed` along x over `rampTicks` from `atTick`, easing in and out, as a hand starts a swing.
function velocityRamp(speed, atTick, rampTicks) {
	const speedAt = (tick) => {
		const progress = Math.min(1, Math.max(0, (tick - atTick) / rampTicks));
		return speed * progress * progress * (3 - 2 * progress);
	};
	const positionUm = [0];
	for (let tick = 1; tick < 1024; tick++) positionUm[tick] = positionUm[tick - 1] + (speedAt(tick - 1) + speedAt(tick)) / 2;
	return (tick) => poseOf([positionUm[tick], 1200000, 0], [speedAt(tick), 0, 0]);
}

const HANDS = [
	{ name: "swing", hand: swing, speedUmPerTick: Math.ceil(SWING_SPEED_UM_PER_TICK) },
	{ name: "rest to 1 m/s", hand: velocityStep(0, ONE_M_PER_S, 40), speedUmPerTick: ONE_M_PER_S },
];

// A stall keeps what is sent in its window on a side queue that flushes at once, as a handover forwards
// a cell's buffer, so the datagrams sent after the window overtake the held run and it lands as a burst.
class Path {
	constructor(random, conditions) {
		Object.assign(this, { jitterMs: 0, lossRate: 0, duplicateRate: 0, stallRate: 0, stallLengthMs: 0, stallFlushMs: 0, inOrder: false }, conditions);
		this.random = random;
		this.inFlight = [];
		this.stallEndsAtMs = -Infinity;
		this.flushAtMs = 0;
		this.lastArrivalMs = -Infinity;
	}

	send(datagram, nowMs) {
		if (nowMs >= this.stallEndsAtMs && this.random() < this.stallRate) {
			this.stallEndsAtMs = nowMs + this.stallLengthMs;
			this.flushAtMs = this.stallEndsAtMs + this.stallFlushMs * (0.5 + this.random() / 2);
		}
		if (this.random() < this.lossRate) return;
		const copies = this.random() < this.duplicateRate ? 2 : 1;
		for (let copy = 0; copy < copies; copy++) {
			let atMs = nowMs < this.stallEndsAtMs
				? this.flushAtMs + this.random() * FLUSH_SPREAD_MS
				: nowMs + this.baseDelayMs + this.random() * this.jitterMs;
			if (this.inOrder) atMs = this.lastArrivalMs = Math.max(atMs, this.lastArrivalMs);
			this.inFlight.push({ datagram, atMs });
		}
	}

	arrivals(nowMs) {
		const landed = this.inFlight.filter((entry) => entry.atMs <= nowMs).sort((a, b) => a.atMs - b.atMs);
		this.inFlight = this.inFlight.filter((entry) => entry.atMs > nowMs);
		return landed;
	}

	heal() { Object.assign(this, { jitterMs: 0, lossRate: 0, duplicateRate: 0, stallRate: 0, stallEndsAtMs: -Infinity }); }
}

// The most two delays on a path differ: the furthest one datagram can be overtaken.
const reorderWindowMs = ({ jitterMs = 0, stallLengthMs = 0, stallFlushMs = 0 }) =>
	jitterMs + (stallLengthMs ? stallLengthMs + stallFlushMs + FLUSH_SPREAD_MS : 0);

const CLEAN = { baseDelayMs: 20 };
// A stalled run lands within FLUSH_SPREAD_MS, and frames that left before a push land within the jitter
// after its frame, so no run of reordered frames spans 250 ms.
const BAD = { baseDelayMs: 20, jitterMs: 40, lossRate: 0.05, duplicateRate: 0.05, stallRate: 0.015, stallLengthMs: 150, stallFlushMs: 160 };
// Jitter alone, up to 200 ms: the widest a run of reordered frames spreads here.
const JITTERY = { baseDelayMs: 20, jitterMs: 200, lossRate: 0.05, duplicateRate: 0.05 };

// `islandTick` is for the gates. The frame carries it on the wire, as `tick`, only when `stamped`: netphysd
// does not stamp its frames yet.
const frameOf = ({ tick, posUm, vel, hlc, owner = HOLDER, rot = HELD_ROTATION, stamped = false }) => ({
	gid: GID, subIndex: ZONE, classOwner: (Class.prop << 24) | owner, hlc, posUm, vel, accel: [0, 0, 0],
	rot: [...rot], angVel: [0, 0, 0], payload: new Uint8Array(0), islandTick: tick, ...(stamped && { tick: BigInt(tick) }),
});

// As netphysd: a push lands in the tick it arrives and its commit bumps the cube's clock, and
// NetphysSnapshot.h motionSample sends the one-tick step as velocity.
class Authority {
	constructor(grabPose) {
		this.hand = new HeldCubePrediction();
		this.hand.grabCommitted(0, grabPose.posUm, grabPose.rotCodes);
		this.clock = 1n; // the GRAB's commit
		this.previousPosUm = grabPose.posUm;
	}

	land(tick, push) {
		this.hand.correct(tick, push.posUm, push.velCodes, push.rotCodes);
		this.clock += 1n;
	}

	frame(tick) {
		const posUm = this.hand.predictedPosUm(tick);
		const vel = posUm.map((value, axis) => velocityCode(value - this.previousPosUm[axis]));
		this.previousPosUm = posUm;
		return frameOf({ tick, posUm, vel, hlc: this.clock, rot: this.hand.rotCodes });
	}
}

class Viewer {
	constructor() {
		this.feed = new SandboxState();
		this.sampleClock = new SampleClock();
		this.taken = [];
		this.newest = undefined;
		this.olderRun = undefined;
		this.longestOlderRun = { frames: 0, spanMs: 0 };
	}

	receive(frame, atMs) {
		const replaced = this.newest && { clock: this.feed.get(ZONE, GID).hlc, tick: this.newest.islandTick, posUm: this.newest.posUm };
		this.olderRun = replaced && frame.hlc < replaced.clock ? { frames: (this.olderRun?.frames ?? 0) + 1, sinceMs: this.olderRun?.sinceMs ?? atMs } : undefined;
		if (this.olderRun) {
			this.longestOlderRun.frames = Math.max(this.longestOlderRun.frames, this.olderRun.frames);
			this.longestOlderRun.spanMs = Math.max(this.longestOlderRun.spanMs, atMs - this.olderRun.sinceMs);
		}
		if (!this.feed.ingest(frame, atMs)) return;
		this.sampleClock.record(ZONE, GID, atMs);
		this.taken.push({ frame, replaced });
		this.newest = frame;
	}

	clockStepsBack() { return this.taken.filter(({ frame, replaced }) => replaced && frame.hlc < replaced.clock); }

	tickStepsBack() { return this.taken.filter(({ frame, replaced }) => replaced && frame.islandTick < replaced.tick); }

	shown(nowMs) {
		const track = this.feed.get(ZONE, GID);
		const lag = this.sampleClock.lagTicks(ZONE, GID, nowMs, TICK_MS, PREDICTION_HORIZON_TICKS);
		const { posM, atRest } = track.predict(lag);
		return { posUm: posM.map((metres) => Math.round(metres * 1e6)), ticksAhead: atRest ? 0 : lag, velHist: track.velHist };
	}
}

// `handVelocityFrames` sends the hand track's velocity in place of the step, as F4's fix would.
function hold({ seed = 1, hand, ticks, uplink, downlink, healAtTick = Infinity, drop = new Set(), handVelocityFrames = false }) {
	const random = seededRandom(seed);
	const up = new Path(random, uplink);
	const down = new Path(random, downlink);
	const grabPose = hand(0);
	const page = new HeldCubePrediction();
	page.grabCommitted(0, grabPose.posUm, grabPose.rotCodes);
	const authority = new Authority(grabPose);
	const viewer = new Viewer();
	const pushes = [], landings = [], authorityPosUm = [], shown = [];
	for (let tick = 0; tick < ticks; tick++) {
		const nowMs = tick * TICK_MS;
		if (tick === healAtTick) { up.heal(); down.heal(); }
		const truth = hand(tick);
		if (page.pushDue(tick, truth.posUm, truth.rotCodes)) {
			const keyframe = !page.grabPushOwed && tick - page.correctedTick >= KEYFRAME_TICKS;
			page.correct(tick, truth.posUm, truth.velCodes, truth.rotCodes);
			const push = { ...truth, sentTick: tick, index: pushes.length, keyframe, pageSamples: page.velocitySamples };
			pushes.push(push);
			if (!drop.has(push.index)) up.send(push, nowMs);
		}
		for (const { datagram: push } of up.arrivals(nowMs)) {
			authority.land(tick, push);
			landings.push({ tick, push, samples: authority.hand.velocitySamples });
		}
		const frame = authority.frame(tick);
		if (handVelocityFrames) frame.vel = [...authority.hand.velocitySamples[2]];
		authorityPosUm[tick] = frame.posUm;
		down.send(frame, nowMs);
		for (const { datagram, atMs } of down.arrivals(nowMs)) viewer.receive(datagram, atMs);
		if (viewer.newest) shown[tick] = viewer.shown(nowMs);
	}
	return { pushes, landings, authorityPosUm, shown, viewer };
}

// A cube thrown from 1.2 m at 2 m/s across and 4 m/s up, free under gravity: the clock never moves.
function flight({ seed, ticks, downlink, stamped = false }) {
	const random = seededRandom(seed);
	const down = new Path(random, downlink);
	const viewer = new Viewer();
	const gravityUmPerTick2 = 9810000 / (TICK_HZ * TICK_HZ);
	const across = 2 * ONE_M_PER_S, up = 4 * ONE_M_PER_S;
	const positionAt = (tick) => [across * tick, 1200000 + up * tick - (gravityUmPerTick2 * tick * tick) / 2, 0].map((value) => BigInt(Math.round(value)));
	let previous = positionAt(0);
	for (let tick = 0; tick < ticks; tick++) {
		const posUm = positionAt(tick);
		down.send(frameOf({ tick, posUm, vel: posUm.map((value, axis) => velocityCode(value - previous[axis])), hlc: 5n, owner: 0, stamped }), tick * TICK_MS);
		previous = posUm;
		for (const { datagram, atMs } of down.arrivals(tick * TICK_MS)) viewer.receive(datagram, atMs);
	}
	const speedUmPerTick = Math.ceil(Math.hypot(across, Math.max(up, gravityUmPerTick2 * ticks - up))) + 1;
	return { viewer, speedUmPerTick };
}

// dispUm's tangents lie between 0 and lag·(vL - vL-1), and its Hermite weights on them sum to
// lag²(lag²-1)/6, so the tangent term is at most (lag²-1)/6 times the last velocity change.
const tangentBoundUm = (samples, axis, lag) => (Math.max(0, lag * lag - 1) / 6) * Math.abs(samples[2][axis] - samples[1][axis]) * UM_PER_CODE;
const displacementUm = (samples, axis, lag) => Number(dispUm(samples[0][axis], samples[1][axis], samples[2][axis], samples[2][axis], lag, V_MAX_UM_PER_TICK));

test("the ported ghost bound keeps the Lean vectors", () => {
	assert.equal(ghostBound(175, 1750, 20), 703500n);
	assert.equal(ghostBound(500000, 0, 20), 10000000n); // g11_ghostUm: vMaxPhysical at 20 Hz, δ = 20
	assert.equal(perNeighborLatencyTicks(0, 20), latencyTicksFloor(20)); // per_neighbor_localhost
	assert.equal(perNeighborLatencyTicks(100, 64), 8);
	assert.equal(aHalfOf(9810000, 64), 1198);
	assert.equal(CUBE_A_HALF_UM_PER_TICK2, 1198);
	assert.equal(DEFAULT_DELTA_FAIL_TICKS, 6);
});

test("eight frames that left before a push and land after its frame, all at once, are not a world reset", () => {
	const viewer = new Viewer();
	const frameAt = (tick, hlc) => frameOf({ tick, hlc, posUm: [BigInt(tick) * 15625n, 1200000n, 0n], vel: [1024, 0, 0] });
	for (let tick = 0; tick < 12; tick++) viewer.receive(frameAt(tick, 10n), tick * TICK_MS + 20);
	// A stall holds frames 12 to 19, and the frame of a push that lands in tick 20 overtakes them.
	const pushTick = 20;
	viewer.receive(frameAt(pushTick, 11n), pushTick * TICK_MS + 20);
	for (let tick = 12; tick < pushTick; tick++) viewer.receive(frameAt(tick, 10n), pushTick * TICK_MS + 21 + (tick - 12) * 0.1);
	const track = viewer.feed.get(ZONE, GID);
	assert.equal(track.hlc, 11n, `the track took frame ${viewer.newest.islandTick} with clock ${track.hlc} as a world reset`);
	assert.equal(track.posUm[0], BigInt(pushTick) * 15625n);
});

test("a world reset still shows: frames with a restarted clock are taken once they have run for 250 ms", () => {
	const viewer = new Viewer();
	const resetTick = 100;
	let shownAtTick;
	for (let tick = 0; tick < resetTick + 64 && shownAtTick === undefined; tick++) {
		const hlc = tick < resetTick ? 37n : 0n;
		viewer.receive(frameOf({ tick, hlc, posUm: [BigInt(tick) * 1000n, 250000n, 0n], vel: [64, 0, 0] }), tick * TICK_MS + 20);
		if (hlc === 0n && viewer.feed.get(ZONE, GID).hlc === 0n) shownAtTick = tick;
	}
	assert.ok(shownAtTick !== undefined, "the reset never showed");
	const lateMs = (shownAtTick - resetTick) * TICK_MS;
	assert.ok(lateMs <= RESET_SHOWS_WITHIN_MS, `the reset showed ${lateMs} ms after its first frame`);
});

test("over loss, copies, jitter and stalls, a held cube's track never steps back to an older clock", () => {
	const failures = [];
	const longest = { frames: 0, spanMs: 0 };
	for (const [conditionsName, conditions] of [["stalls", BAD], ["200 ms jitter", JITTERY]]) {
		for (let seed = 1; seed <= FUZZ_SEEDS; seed++) {
			for (const { name, hand } of HANDS) {
				const { viewer } = hold({ seed, hand, ticks: FUZZ_TICKS, uplink: conditions, downlink: conditions });
				longest.frames = Math.max(longest.frames, viewer.longestOlderRun.frames);
				longest.spanMs = Math.max(longest.spanMs, viewer.longestOlderRun.spanMs);
				const stepsBack = viewer.clockStepsBack();
				if (stepsBack.length) {
					const [first] = stepsBack;
					failures.push(`${name}, ${conditionsName}, seed ${seed}: ${stepsBack.length} false resets, the first to frame ${first.frame.islandTick} (clock ${first.replaced.clock} to ${first.frame.hlc})`);
				}
			}
		}
	}
	console.log(`    measured: runs of older clocks up to ${longest.frames} frames, spread over at most ${Math.round(longest.spanMs)} ms`);
	assert.equal(failures.length, 0, `${failures.length} runs: ${failures.slice(0, 3).join("; ")}`);
});

// A push corrects the position and the newest velocity sample; the two older samples keep the velocity
// from before the dropped push until the next two or three pushes land.
test("a dropped divergence push leaves the hold wrong until the pushes after it fill its velocity samples, then within 1 mm", () => {
	const delayTicks = ticksOf(CLEAN.baseDelayMs);
	const ticks = 200;
	const hands = [
		["rest to 1 m/s", velocityStep(0, ONE_M_PER_S, 40)],
		["1 m/s to rest", velocityStep(ONE_M_PER_S, 0, 40)],
		["rest to 1 m/s in 125 ms", velocityRamp(ONE_M_PER_S, 40, 8)],
		["swing", swing],
	];
	let drops = 0, longestTicks = 0, worstUm = 0;
	for (const [name, hand] of hands) {
		const divergencePushes = hold({ hand, ticks, uplink: CLEAN, downlink: CLEAN }).pushes
			.filter((push) => push.sentTick >= 40 && push.sentTick < 120 && !push.keyframe);
		for (const dropped of divergencePushes) {
			const { pushes, authorityPosUm } = hold({ hand, ticks, uplink: CLEAN, downlink: CLEAN, drop: new Set([dropped.index]) });
			// The first push after which the page's model and one without the dropped push agree repairs the hold.
			const known = new HeldCubePrediction();
			known.grabCommitted(0, hand(0).posUm, hand(0).rotCodes);
			const repair = pushes.find((push) => {
				if (push.index !== dropped.index) known.correct(push.sentTick, push.posUm, push.velCodes, push.rotCodes);
				return push.index > dropped.index && JSON.stringify(known.velocitySamples) === JSON.stringify(push.pageSamples);
			});
			assert.ok(repair, `${name}: nothing repaired the push dropped at tick ${dropped.sentTick}`);
			const errorUm = (tick) => distance(authorityPosUm[tick], hand(tick - delayTicks).posUm);
			const wrongFrom = dropped.sentTick + delayTicks, repairedTick = repair.sentTick + delayTicks;
			const afterUm = Math.max(...range(repairedTick, ticks).map(errorUm));
			assert.ok(afterUm <= EPSILON_UM, `${name}: ${afterUm} µm after the push that repairs the one dropped at tick ${dropped.sentTick} landed`);
			assert.ok(repairedTick - wrongFrom <= 2 * KEYFRAME_TICKS + 2, `${name}: the push dropped at tick ${dropped.sentTick} was repaired only at tick ${repairedTick}`);
			drops++;
			longestTicks = Math.max(longestTicks, repairedTick - wrongFrom);
			worstUm = Math.max(worstUm, ...range(wrongFrom, repairedTick).map(errorUm));
		}
	}
	assert.ok(drops > 0, "no divergence push to drop");
	console.log(`    measured: ${drops} drops, wrong for at most ${longestTicks} ticks (${Math.round(longestTicks * TICK_MS)} ms) and ${Math.round(worstUm)} µm`);
});

test("once the bad internet ends, the hold is within 1 mm of the hand and the viewer within the ghost bound", () => {
	const ticks = 640;
	const healAtTick = 384;
	const delayTicks = ticksOf(BAD.baseDelayMs);
	// In-flight datagrams land within the reorder window; three pushes then put the samples in step.
	const settledTick = healAtTick + ticksOf(reorderWindowMs(BAD)) + 3 * KEYFRAME_TICKS + delayTicks;
	let worstHoldUm = 0, worstViewerUm = 0;
	for (let seed = 1; seed <= FUZZ_SEEDS / 2; seed++) {
		for (const { name, hand, speedUmPerTick } of HANDS) {
			const { authorityPosUm, shown } = hold({ seed, hand, ticks, uplink: BAD, downlink: BAD, healAtTick });
			const boundUm = Number(ghostBound(speedUmPerTick, CUBE_A_HALF_UM_PER_TICK2, DEFAULT_DELTA_FAIL_TICKS));
			for (const tick of range(settledTick, ticks)) {
				const holdUm = distance(authorityPosUm[tick], hand(tick - delayTicks).posUm);
				const viewerUm = distance(shown[tick].posUm, authorityPosUm[tick]);
				assert.ok(holdUm <= EPSILON_UM, `${name} seed ${seed}: the hold is ${holdUm} µm off the hand at tick ${tick}`);
				assert.ok(viewerUm <= boundUm, `${name} seed ${seed}: the viewer is ${viewerUm} µm off at tick ${tick}, over ${boundUm}`);
				worstHoldUm = Math.max(worstHoldUm, holdUm);
				worstViewerUm = Math.max(worstViewerUm, viewerUm);
			}
		}
	}
	console.log(`    measured: hold ${Math.round(worstHoldUm)} µm, viewer ${Math.round(worstViewerUm)} µm from tick ${settledTick}`);
});

test("F2, until STATE frames carry the island tick: a reordered or copied frame steps a thrown cube back at most the reorder window", () => {
	const windowTicks = ticksOf(reorderWindowMs(BAD));
	let stepsBack = 0, worstTicks = 0, worstUm = 0;
	for (let seed = 1; seed <= 3 * FUZZ_SEEDS; seed++) {
		const { viewer, speedUmPerTick } = flight({ seed, ticks: 64, downlink: BAD });
		for (const { frame, replaced } of viewer.tickStepsBack()) {
			const ticksBack = replaced.tick - frame.islandTick;
			const jumpUm = distance(replaced.posUm, frame.posUm);
			assert.ok(ticksBack <= windowTicks, `seed ${seed}: frame ${frame.islandTick} replaced frame ${replaced.tick}`);
			assert.ok(jumpUm <= Number(ghostBound(speedUmPerTick, CUBE_A_HALF_UM_PER_TICK2, ticksBack)), `seed ${seed}: a ${jumpUm} µm step back`);
			stepsBack++;
			worstTicks = Math.max(worstTicks, ticksBack);
			worstUm = Math.max(worstUm, jumpUm);
		}
	}
	assert.ok(stepsBack > 0, "nothing reordered");
	console.log(`    measured: ${stepsBack} steps back, at most ${worstTicks} ticks (bound ${windowTicks}) and ${Math.round(worstUm)} µm`);
});

test("F2, once STATE frames carry the island tick: a reordered or copied frame never steps a thrown cube back", () => {
	let taken = 0;
	for (const [conditionsName, conditions] of [["stalls", BAD], ["200 ms jitter", JITTERY]]) {
		for (let seed = 1; seed <= 3 * FUZZ_SEEDS; seed++) {
			const { viewer } = flight({ seed, ticks: 64, downlink: conditions, stamped: true });
			const [first] = viewer.tickStepsBack();
			assert.equal(first, undefined, `${conditionsName}, seed ${seed}: frame ${first?.frame.islandTick} replaced frame ${first?.replaced.tick}`);
			taken += viewer.taken.length;
		}
	}
	console.log(`    measured: ${taken} frames taken, none behind the newest`);
});

test("F3a, until netphysd orders pushes by the page's tick: a late or copied push re-bases the hold at most the reorder window back", () => {
	const windowTicks = ticksOf(reorderWindowMs(BAD)) + 1; // a push lands in the tick after it arrives
	let latePushes = 0, worstTicks = 0, worstUm = 0;
	for (let seed = 1; seed <= FUZZ_SEEDS; seed++) {
		const { landings } = hold({ seed, hand: swing, ticks: FUZZ_TICKS, uplink: BAD, downlink: CLEAN });
		let newest;
		for (const landing of landings) {
			const handTickBefore = newest && newest.push.sentTick + (landing.tick - newest.tick);
			if (newest && landing.push.sentTick <= newest.push.sentTick) {
				const ticksBack = handTickBefore - landing.push.sentTick;
				const jumpUm = distance(swing(handTickBefore).posUm, landing.push.posUm);
				assert.ok(ticksBack <= windowTicks, `seed ${seed}: the push from tick ${landing.push.sentTick} took the hold ${ticksBack} ticks back`);
				assert.ok(jumpUm <= Number(ghostBound(Math.ceil(SWING_SPEED_UM_PER_TICK), CUBE_A_HALF_UM_PER_TICK2, ticksBack)), `seed ${seed}: a ${jumpUm} µm step back`);
				latePushes++;
				worstTicks = Math.max(worstTicks, ticksBack);
				worstUm = Math.max(worstUm, jumpUm);
			} else {
				newest = landing;
			}
		}
	}
	assert.ok(latePushes > 0, "no push landed late");
	console.log(`    measured: ${latePushes} late or copied pushes, at most ${worstTicks} ticks (bound ${windowTicks}) and ${Math.round(worstUm)} µm back`);
});

test("F3b, until netphysd orders pushes by the page's tick: pushes bunched by jitter put the hold off the page's model by at most the tangent bound", () => {
	const bunching = { baseDelayMs: 20, jitterMs: 64, inOrder: true };
	let mismatches = 0, worstUm = 0, worstBoundUm = 0;
	for (let seed = 1; seed <= FUZZ_SEEDS; seed++) {
		for (const { name, hand } of HANDS) {
			const ticks = 320;
			const { landings } = hold({ seed, hand, ticks, uplink: bunching, downlink: CLEAN });
			landings.forEach((landing, index) => {
				const page = landing.push.pageSamples, held = landing.samples;
				if (JSON.stringify(page) === JSON.stringify(held)) return;
				mismatches++;
				const horizon = (landings[index + 1]?.tick ?? ticks) - landing.tick;
				const offUm = Math.max(...range(1, horizon + 1).map((lag) =>
					Math.hypot(...[0, 1, 2].map((axis) => displacementUm(held, axis, lag) - displacementUm(page, axis, lag)))));
				const boundUm = Math.hypot(...[0, 1, 2].map((axis) => tangentBoundUm(held, axis, horizon) + tangentBoundUm(page, axis, horizon) + 1));
				assert.ok(offUm <= boundUm, `${name} seed ${seed}: ${offUm} µm off over ${horizon} ticks, over ${boundUm}`);
				if (offUm > worstUm) [worstUm, worstBoundUm] = [offUm, boundUm];
			});
		}
	}
	assert.ok(mismatches > 0, "jitter never bunched two pushes");
	console.log(`    measured: ${mismatches} pushes out of step, at most ${Math.round(worstUm)} µm (bound ${Math.round(worstBoundUm)})`);
});

test("F4, until held-cube frames carry the hand's velocity: a correction's one-tick step moves a viewer at most the predictor's bound", () => {
	const lossy = { baseDelayMs: 20, lossRate: 0.1 };
	const late = { baseDelayMs: 20, jitterMs: 48 };
	let worstUm = 0;
	for (let seed = 1; seed <= FUZZ_SEEDS; seed++) {
		const hand = velocityStep(0, ONE_M_PER_S, 40);
		const step = hold({ seed, hand, ticks: 320, uplink: lossy, downlink: late }).shown;
		const model = hold({ seed, hand, ticks: 320, uplink: lossy, downlink: late, handVelocityFrames: true }).shown;
		step.forEach((stepView, tick) => {
			const modelView = model[tick];
			const offUm = distance(stepView.posUm, modelView.posUm);
			const boundUm = Math.hypot(...[0, 1, 2].map((axis) =>
				Math.abs(stepView.ticksAhead * stepView.velHist[2][axis] - modelView.ticksAhead * modelView.velHist[2][axis]) * UM_PER_CODE
				+ tangentBoundUm(stepView.velHist, axis, stepView.ticksAhead) + tangentBoundUm(modelView.velHist, axis, modelView.ticksAhead) + 2));
			assert.ok(offUm <= boundUm, `seed ${seed}: ${offUm} µm apart at tick ${tick}, over ${boundUm}`);
			worstUm = Math.max(worstUm, offUm);
		});
	}
	console.log(`    measured: the step moves a viewer at most ${Math.round(worstUm)} µm off the hand's velocity`);
});

await run();

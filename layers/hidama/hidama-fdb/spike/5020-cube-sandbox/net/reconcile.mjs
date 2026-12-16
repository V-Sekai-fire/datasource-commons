// Client-side reconciliation of the authoritative STATE feed. Pure and transport-free so it runs the
// same in the browser render loop and in net/selftest.mjs under Node. Each cube keeps a short history
// of the integer velocity and rotation codes carried by its EntityPackets; between feed samples the
// position is dead-reckoned with the SAME integer Makima predictor the authority uses (predict.mjs
// dispUm) and the orientation with contract-entity-packet's integer spherical Makima
// (entity_predict_rot.mjs), so a viewer sees smooth motion that lands exactly on the next authoritative
// packet. No float predictor runs on the page.

import { V_MAX_UM_PER_TICK, splitClassOwner } from "./entity-packet.mjs";
import { RAW_MAX, predictPosUm } from "./predict.mjs";
import { predictRotCodes } from "./entity_predict_rot.mjs";
import { codesToQuat } from "./rot.mjs";

const UM_PER_M = 1000000;
const UM_PER_TICK_PER_CODE = V_MAX_UM_PER_TICK / Number(RAW_MAX);

// At-rest deadzone. A settled cube's authoritative velocity codes are ~0, but dead-reckoning any
// residual code over the inter-sample lag nudges the pose each frame and then snaps back on the next
// STATE packet — the visible micro-wobble. Below this many velocity codes a cube is treated as at
// rest: no extrapolation, snap to the authoritative pose, hold still. 24 codes ≈ 0.024 m/s, well under
// any real grab/throw (~0.1 m/s ≈ 100 codes), so moving cubes still dead-reckon normally.
const REST_VEL_CODE = 24;
// Datagrams reorder. A frame whose island tick is behind the newest taken for its cube is stale and
// dropped. Frames that tie, as every frame does from a sender that does not stamp the tick, are ordered
// by the clock: one whose hlc is behind the newest accepted one is stale too. A world reset restarts the
// clock and sends older clocks a frame a tick for at least the 50 ticks its cubes take to settle, while
// reordered frames land within the path's jitter or as one burst. So a run of older clocks
// STALE_RUN_LIMIT long that has lasted RESTART_AFTER_MS starts a new epoch. Once netphysd stamps the
// tick, a newer tick with an older clock will mark the restart and retire this rule.
const STALE_RUN_LIMIT = 8;
export const RESTART_AFTER_MS = 250;
const maxAbs3 = (v) => Math.max(Math.abs(v[0]), Math.abs(v[1]), Math.abs(v[2]));

// A rolling view of one cube from the feed: the last acked position plus the code history the
// predictors need (three velocity triples for dispUm, four rotation triples for predictRotCodes).
class CubeTrack {
	constructor(zone) {
		this.zone = zone;
		this.newestTick = 0n; // the island tick of the newest frame taken; 0 until one is stamped
		this.posUm = [0n, 0n, 0n];
		this.velHist = [[0, 0, 0], [0, 0, 0], [0, 0, 0]]; // L-2, L-1, L
		this.rotHist = [[0, 0, 0], [0, 0, 0], [0, 0, 0], [0, 0, 0]]; // L-3..L
		this.rotSamples = 0; // how many of rotHist, counted from the newest, are real samples
		this.rotPrediction = null; // { lag, codes }, until the next sample
		this.ownerId = 0; // controlling player from classOwner; 0 == free
		this.hlc = 0n;
		this.seen = false;
		this.staleRun = 0;
		this.staleSinceMs = 0;
		this.epoch = 0; // clock restarts taken: a RESET moves cubes on purpose
	}

	// Returns false when the packet was stale and left the track untouched. `nowMs` is when it arrived.
	ingest(packet, nowMs = 0) {
		const tick = BigInt(packet.tick ?? 0);
		if (this.seen && tick < this.newestTick) return false;
		if (this.seen && BigInt(packet.hlc) < this.hlc) {
			if (this.staleRun++ === 0) this.staleSinceMs = nowMs;
			if (this.staleRun < STALE_RUN_LIMIT || nowMs - this.staleSinceMs < RESTART_AFTER_MS) return false;
			this.epoch++;
		}
		this.staleRun = 0;
		this.posUm = [BigInt(packet.posUm[0]), BigInt(packet.posUm[1]), BigInt(packet.posUm[2])];
		this.velHist = [this.velHist[1], this.velHist[2], packet.vel.slice(0, 3)];
		this.rotHist = [this.rotHist[1], this.rotHist[2], this.rotHist[3], packet.rot.slice(0, 3)];
		this.rotSamples = Math.min(4, this.rotSamples + 1);
		this.rotPrediction = null;
		const co = splitClassOwner(packet.classOwner);
		this.ownerId = co ? co.owner : this.ownerId;
		this.hlc = BigInt(packet.hlc);
		this.newestTick = tick;
		this.seen = true;
		return true;
	}

	// True when the latest authoritative velocity is within the rest deadzone (cube is settled).
	atRest() { return maxAbs3(this.velHist[2]) <= REST_VEL_CODE; }

	velocityUmPerTick() { return this.velHist[2].map((code) => code * UM_PER_TICK_PER_CODE); }

	// Position (whole micrometres, and metres) and orientation (quaternion x,y,z,w) predicted `lag` ticks
	// past the last sample. A cube in the rest deadzone is pinned to its authoritative pose (effective lag 0)
	// so it holds perfectly still instead of jittering on extrapolated residual velocity.
	predict(lag) {
		const rest = this.atRest();
		const n = rest || lag < 0 ? 0 : lag | 0;
		const [a, b, c] = this.velHist;
		const posUm = [0, 1, 2].map((ax) => Number(predictPosUm(this.posUm[ax], a[ax], b[ax], c[ax], c[ax], n, V_MAX_UM_PER_TICK)));
		// A held cube keeps its last orientation, as the authority keeps the last pushed codes between pushes.
		const rotCodes = this.ownerId !== 0 ? this.rotHist[3] : this.predictedRotCodes(n);
		return { posUm, posM: posUm.map((micrometres) => micrometres / UM_PER_M), quat: codesToQuat(rotCodes[0], rotCodes[1], rotCodes[2]), atRest: rest };
	}

	// Rotation codes `lag` ticks past the last sample. Feed samples are one tick apart; a spacing of 0 is a
	// sample the track does not have yet. The BigInt kernel is slow, so it runs once per sample and lag.
	predictedRotCodes(lag) {
		if (this.rotPrediction?.lag !== lag) {
			const spacing = (newer) => (this.rotSamples > newer ? 1 : 0);
			this.rotPrediction = { lag, codes: predictRotCodes(...this.rotHist, spacing(3), spacing(2), spacing(1), lag) };
		}
		return this.rotPrediction.codes;
	}
}

export class SandboxState {
	constructor() { this.tracks = new Map(); }

	// The union feed can carry cubes from several islands (several owners), and gids repeat across
	// islands, so the dedupe key is (subIndex == island zone, gid) -- never gid alone. A client that
	// unions more than one owner's feed thus merges them without colliding same-gid cubes.
	static key(zone, gid) { return `${zone >>> 0}:${gid >>> 0}`; }

	track(zone, gid) {
		const k = SandboxState.key(zone, gid);
		let t = this.tracks.get(k);
		if (!t) { t = new CubeTrack(zone >>> 0); this.tracks.set(k, t); }
		return t;
	}

	ingest(packet, nowMs) { return this.track(packet.subIndex, packet.gid).ingest(packet, nowMs); }

	// The island's ticks may have started again (the page reconnected, or the island's epoch went down), so
	// each cube of `zone`, or of every island, takes its next frame whatever its tick.
	forgetTicks(zone) {
		for (const track of this.tracks.values()) if (zone === undefined || track.zone === zone >>> 0) track.newestTick = 0n;
	}

	// The track for one island's cube, or undefined if unseen.
	get(zone, gid) { return this.tracks.get(SandboxState.key(zone, gid)); }

	// True while the cube is controlled by a player other than `me` (render it as grabbed-elsewhere).
	heldByOther(zone, gid, me) { const t = this.get(zone, gid); return !!t && t.ownerId !== 0 && t.ownerId !== me; }
}

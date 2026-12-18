// Authority gaps per island, from the heartbeat a node sends for each island it hosts. Trust is keyed on
// the island (a lower epoch from another node is a fenced node's), the timer on the node: an island is in
// a gap once the node it trusts has gone AUTHORITY_GAP_MS without a heartbeat. An island that never beats
// never gaps.

export const HEARTBEAT_PERIOD_MS = 125;
// One lost heartbeat, even a tick late, leaves under 300 ms of silence.
export const AUTHORITY_GAP_MS = 3 * HEARTBEAT_PERIOD_MS;

export class AuthorityGaps {
	// `onEpochWentDown(zone)` hears each lower epoch the island takes: its ticks started again too.
	constructor({ onEpochWentDown = () => {} } = {}) {
		this.nodeHeardAtMs = new Map();
		this.islands = new Map();
		this.onEpochWentDown = onEpochWentDown;
	}

	receive(heartbeat, nowMs) {
		const island = this.islands.get(heartbeat.zone);
		if (island && heartbeat.epoch < island.epoch && heartbeat.owner !== island.owner && !this.epochsStartedAgain(island, nowMs)) {
			island.fenced++;
			return false;
		}
		if (island && heartbeat.epoch < island.epoch) this.onEpochWentDown(heartbeat.zone);
		this.recordSilences(heartbeat, nowMs);
		const trusted = island ?? this.addIsland(heartbeat.zone);
		trusted.owner = heartbeat.owner;
		trusted.epoch = heartbeat.epoch;
		trusted.lowerEpochRun = null;
		trusted.heartbeats++;
		this.nodeHeardAtMs.set(heartbeat.owner, nowMs);
		return true;
	}

	addIsland(zone) {
		const island = { owner: 0n, epoch: 0n, lowerEpochRun: null, heartbeats: 0, fenced: 0, gaps: 0, longestSilenceMs: 0 };
		this.islands.set(zone, island);
		return island;
	}

	// A node never fences itself, so its own lower epoch is taken at once. Under a lease a fenced node stops
	// sending, so another node's lower epochs that keep coming for AUTHORITY_GAP_MS, with no heartbeat taken
	// for the island between them, mean the epochs started again: a new cluster, or a restart without a lease.
	epochsStartedAgain(island, nowMs) {
		const run = island.lowerEpochRun;
		if (!run || nowMs - run.lastMs > AUTHORITY_GAP_MS) island.lowerEpochRun = { sinceMs: nowMs, lastMs: nowMs };
		else run.lastMs = nowMs;
		return nowMs - island.lowerEpochRun.sinceMs >= AUTHORITY_GAP_MS;
	}

	// Every island this heartbeat refreshes ends a silence: those trusting its node, and its own island.
	recordSilences(heartbeat, nowMs) {
		for (const [zone, island] of this.islands) {
			if (zone !== heartbeat.zone && island.owner !== heartbeat.owner) continue;
			const silenceMs = this.silenceMs(island, nowMs);
			island.longestSilenceMs = Math.max(island.longestSilenceMs, silenceMs);
			if (silenceMs > AUTHORITY_GAP_MS) island.gaps++;
		}
	}

	silenceMs(island, nowMs) { return nowMs - this.nodeHeardAtMs.get(island.owner); }

	silent(island, nowMs) { return this.silenceMs(island, nowMs) > AUTHORITY_GAP_MS; }

	inGap(zone, nowMs) {
		const island = this.islands.get(zone);
		return island !== undefined && this.silent(island, nowMs);
	}

	zonesInGap(nowMs) { return [...this.islands.keys()].filter((zone) => this.inGap(zone, nowMs)).sort((a, b) => a - b); }

	// The node and epoch are 64-bit, so the probe gets them as decimal strings.
	report(nowMs) {
		return Object.fromEntries([...this.islands].map(([zone, island]) => {
			const silenceMs = this.silenceMs(island, nowMs), inGap = this.silent(island, nowMs);
			return [zone, {
				owner: String(island.owner), epoch: String(island.epoch), inGap,
				silenceMs: Math.round(silenceMs), longestSilenceMs: Math.round(Math.max(island.longestSilenceMs, silenceMs)),
				gaps: island.gaps + (inGap ? 1 : 0), heartbeats: island.heartbeats, fenced: island.fenced,
			}];
		}));
	}
}

// page-metrics.mjs <raw.json> <page> <zone> [--from ms] [--to ms] -- what one page drew of one island through
// a failover phase, from the records proof.mjs failover keeps (<phase>.raw.json): the frame rate, the longest
// run of frames with no drawn motion, the largest correction, the time offline, the longest silence of the
// island's STATE feed and any hlc that went back.
// page-metrics.mjs work <raw.json> <ticks.json> <zone> [--from ms] [--to ms] -- the work the island's owner did
// per tick, from those records and ticks.mjs's summary of the observer trace for the same window.
// Node 22, no npm packages; proof.mjs imports the functions.
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";

export const V_MAX = Math.hypot(2, 8, 2); // m/s: the fastest throw proof.mjs makes
const STILL_M = 0.0005; // a drawn move below half a millimetre is no motion
const RUNAWAY_M = 6; // no throw climbs this high: a cube up there is carried by its holder

const quantile = (sorted, q) => (sorted.length ? sorted[Math.min(sorted.length - 1, Math.floor(q * sorted.length))] : null);
const round = (value, digits = 1) => (value === null || value === undefined ? null : +value.toFixed(digits));
const clock = (ms) => (ms === null ? null : new Date(ms).toISOString().slice(11, 23));

// A frame row is [wall ms, online, then per drawn cube: zone, gid, x, y, z (m), held (0 free, 1 this page, 2 another)].
// Returns the rows of one island in a window as { at, online, cubes: gid -> [x, y, z, held] }.
export function drawnRows(frames, zone, from, to, stride = 6) {
	return frames.filter((row) => row[0] >= from && row[0] <= to).map((row) => {
		const cubes = new Map();
		for (let i = 2; i + stride - 1 < row.length; i += stride) {
			if (row[i] === zone) cubes.set(row[i + 1], stride > 5 ? row.slice(i + 2, i + 6) : [...row.slice(i + 2, i + 5), 0]);
		}
		return { at: row[0], online: row[1], cubes };
	});
}

// One page's view of one island. Only cubes free in both frames count for motion, because a held cube is drawn
// where its holder pushes it, and that goes on while the authority is down. stall: the longest run of frames in
// which no free cube moved. correction: the largest frame-to-frame move beyond what the fastest throw covers in
// that frame. Datagrams are flat: wall ms, zone, gid, hlc ms, hlc counter, x, y, z (um).
export function pageView(frames, datagrams, zone, from, to, stride = 6) {
	const rows = drawnRows(frames, zone, from, to, stride);
	let stall = { frames: 0, ms: 0, from: null }, run = null, correction = { m: 0, excessM: 0, at: null, gid: null };
	let offlineMs = 0, longestOffline = 0, offlineRun = 0, mostHeld = 0;
	const runaway = new Set();
	for (let i = 1; i < rows.length; i++) {
		const [now, before] = [rows[i], rows[i - 1]], ms = now.at - before.at;
		let moved = 0, gid = null, held = 0;
		for (const [id, p] of now.cubes) {
			if (p[3]) held++;
			if (p[1] > RUNAWAY_M) runaway.add(id);
			const q = before.cubes.get(id);
			if (!q || p[3] || q[3]) continue;
			const d = Math.hypot(p[0] - q[0], p[1] - q[1], p[2] - q[2]);
			if (d > moved) [moved, gid] = [d, id];
		}
		mostHeld = Math.max(mostHeld, held);
		if (moved > STILL_M) run = null;
		else {
			run ??= { start: before.at, frames: 0 };
			run.frames++;
			if (now.at - run.start > stall.ms) stall = { frames: run.frames, ms: now.at - run.start, from: run.start };
		}
		const excess = moved - V_MAX * (ms / 1000);
		if (excess > correction.excessM) correction = { m: moved, excessM: excess, at: now.at, gid };
		if (now.online) offlineRun = 0;
		else {
			offlineMs += ms;
			offlineRun += ms;
			longestOffline = Math.max(longestOffline, offlineRun);
		}
	}
	let packets = 0, last = null, gap = { ms: 0, from: null }, regressions = 0;
	const lastHlc = new Map();
	for (let i = 0; i + 7 < datagrams.length; i += 8) {
		const [at, z, gid, hlcMs, hlcCount] = datagrams.slice(i, i + 5);
		if (z !== zone || at < from || at > to) continue;
		packets++;
		if (last !== null && at - last > gap.ms) gap = { ms: at - last, from: last };
		last = at;
		const previous = lastHlc.get(gid);
		if (previous && (hlcMs < previous[0] || (hlcMs === previous[0] && hlcCount < previous[1]))) regressions++;
		lastHlc.set(gid, [hlcMs, hlcCount]);
	}
	if (last !== null && Number.isFinite(to) && to - last > gap.ms) gap = { ms: to - last, from: last, toEnd: true };
	const span = rows.length > 1 ? (rows.at(-1).at - rows[0].at) / 1000 : 0;
	const fps = span ? (rows.length - 1) / span : 0;
	return {
		fps: round(fps), cubesDrawn: rows.at(-1)?.cubes.size ?? 0, mostHeld, runawayCubes: runaway.size,
		stall: { ...stall, ms: round(stall.ms), from: clock(stall.from) },
		correction: { ...correction, m: round(correction.m, 3), excessM: round(correction.excessM, 3), at: clock(correction.at) },
		offlineMs: round(offlineMs), longestOfflineMs: round(longestOffline),
		state: { packets, longestGapMs: round(gap.ms), longestGapFrames: Math.round((gap.ms * fps) / 1000), gapFrom: clock(gap.from),
			gapToEnd: !!gap.toEnd, hlcRegressions: regressions },
	};
}

// Two pages' drawn positions of the free cubes of one island that rest in both views, paired within 25 ms.
export function agreement(framesA, framesB, zone, from, to, stride = 6) {
	const online = (frames) => drawnRows(frames, zone, from, to, stride).filter((row) => row.online);
	const [a, b] = [online(framesA), online(framesB)];
	const still = (rows, k, gid) => {
		const [p, q] = [rows[k]?.cubes.get(gid), rows[k - 1]?.cubes.get(gid)];
		return p && q && !p[3] && !q[3] && Math.hypot(p[0] - q[0], p[1] - q[1], p[2] - q[2]) < 0.001;
	};
	const gaps = [];
	let j = 1;
	for (let i = 1; i < a.length; i++) {
		while (j + 1 < b.length && Math.abs(b[j + 1].at - a[i].at) <= Math.abs(b[j].at - a[i].at)) j++;
		if (!b[j] || Math.abs(b[j].at - a[i].at) > 25) continue;
		for (const [gid, p] of a[i].cubes) {
			const q = b[j].cubes.get(gid);
			if (q && still(a, i, gid) && still(b, j, gid)) gaps.push(Math.hypot(p[0] - q[0], p[1] - q[1], p[2] - q[2]));
		}
	}
	gaps.sort((x, y) => x - y);
	return { restingSamples: gaps.length, p50M: round(quantile(gaps, 0.5), 3), p99M: round(quantile(gaps, 0.99), 3), maxM: round(gaps.at(-1) ?? null, 3) };
}

// The work one island's owner did per tick in [from, to]. island is ticks.mjs's summary of the observer trace
// for that window: the tick rate, the tick interval and the owner changes. The owner sends each tick's
// broadcasts to every page connected to it, so per owner the page that saw the most of them counts. Up to the
// fork's readback fix, every broadcast is one FDB read transaction of the tick. A successful throw commits a
// GRAB and a RELEASE, and each of them publishes one more packet, a snapshot of its cube. Every committed op
// moves the cube's clock, which FDB keeps across owners: the moves that are not a GRAB or a RELEASE are
// committed pushes. A denied push moves no clock, so it is not counted.
export function islandWork(data, throws, zone, from, to, island) {
	if (!island?.hz) return null;
	const seconds = (to - from) / 1000;
	const cuts = [from, ...island.ownerChanges.map((change) => change.atMs).filter((at) => at > from && at < to), to];
	let packets = 0;
	const packetsFrom = [];
	for (let k = 0; k + 1 < cuts.length; k++) {
		const last = k + 2 === cuts.length;
		let best = null;
		for (const [label, { datagrams }] of Object.entries(data)) {
			let count = 0;
			for (let i = 0; i + 7 < datagrams.length; i += 8) {
				const at = datagrams[i];
				if (datagrams[i + 1] === zone && at >= cuts[k] && (at < cuts[k + 1] || (last && at === to))) count++;
			}
			if (count && (!best || count > best.count)) best = { label, count };
		}
		if (best) {
			packets += best.count;
			packetsFrom.push(best.label);
		}
	}
	const before = new Map(), first = new Map(), top = new Map(); // gid -> clock
	for (const { datagrams } of Object.values(data)) {
		for (let i = 0; i + 7 < datagrams.length; i += 8) {
			const [at, z, gid, hlcMs, hlcCount] = datagrams.slice(i, i + 5);
			if (z !== zone || at > to) continue;
			const clock = hlcMs * 65536 + hlcCount;
			if (at < from) before.set(gid, Math.max(before.get(gid) ?? clock, clock));
			else {
				if (!first.has(gid) || at < first.get(gid).at) first.set(gid, { at, clock });
				top.set(gid, Math.max(top.get(gid) ?? clock, clock));
			}
		}
	}
	let ops = 0;
	for (const [gid, clock] of top) ops += Math.max(0, clock - (before.get(gid) ?? first.get(gid).clock));
	const control = 2 * throws.filter((t) => t.ok && t.zone === zone && t.at >= from && t.at <= to).length;
	const broadcastsPerS = Math.max(0, packets - control) / seconds, pushesPerS = Math.max(0, ops - control) / seconds;
	return {
		ticksPerS: island.hz, tickMs: { p50: island.p50, p90: island.p90, max: island.max },
		broadcastsPerTick: round(broadcastsPerS / island.hz, 2), broadcastsPerS: round(broadcastsPerS),
		committedPushesPerTick: round(pushesPerS / island.hz, 2), committedPushesPerS: round(pushesPerS),
		committedGrabReleasePerS: round(control / seconds), packetsFrom,
	};
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
	const args = process.argv.slice(2);
	const option = (name) => {
		const at = args.indexOf(name);
		return at < 0 ? undefined : Number(args.splice(at, 2)[1]);
	};
	const from = option("--from") ?? 0;
	const to = option("--to") ?? Infinity;
	if (args[0] === "work") {
		const [, rawPath, ticksPath, zone] = args;
		if (!rawPath || !ticksPath || !zone || !Number.isFinite(to)) {
			console.error("usage: page-metrics.mjs work <raw.json> <ticks.json> <zone> [--from ms] --to ms");
			process.exit(64);
		}
		const raw = JSON.parse(readFileSync(rawPath, "utf8"));
		const island = JSON.parse(readFileSync(ticksPath, "utf8")).islands?.[zone];
		console.log(JSON.stringify(islandWork(raw.data, raw.throws ?? [], Number(zone), from, to, island)));
		process.exit(0);
	}
	const [rawPath, page, zone] = args;
	if (!rawPath || !page || !zone) {
		console.error("usage: page-metrics.mjs <raw.json> <page> <zone> [--from ms] [--to ms]");
		process.exit(64);
	}
	const raw = JSON.parse(readFileSync(rawPath, "utf8"));
	const { frames, datagrams } = raw.data[page];
	console.log(JSON.stringify(pageView(frames, datagrams, Number(zone), from, to, raw.cubeStride ?? 5)));
}

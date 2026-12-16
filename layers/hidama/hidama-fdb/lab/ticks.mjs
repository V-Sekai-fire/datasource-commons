// ticks.mjs <observe.tsv> [events.tsv] [--from ms] [--to ms] -- summarise an observer trace per island:
// the commit interval distribution against the 64 Hz budget (15.625 ms), the longest gap and when it
// started, every owner/epoch change, the largest pose jump at a change of owner, and every FDB outage.
// Node 22, no npm packages.
import { readFileSync } from "node:fs";

const TICK_MS = 1000 / 64;
const args = process.argv.slice(2);
const option = (name) => {
	const at = args.indexOf(name);
	return at < 0 ? undefined : Number(args.splice(at, 2)[1]);
};
const fromMs = option("--from") ?? 0;
const toMs = option("--to") ?? Infinity;
const [tracePath, eventsPath] = args;

const islands = new Map();
const outages = [];
let openOutage = null;
for (const line of readFileSync(tracePath, "utf8").split("\n")) {
	const field = line.split("\t");
	const realMs = Number(field[2]);
	if (realMs < fromMs || realMs > toMs) continue;
	if (field[0] === "E") {
		if (field[3] !== "0" && !openOutage) openOutage = { startMs: realMs, error: `${field[3]} ${field[4]}` };
		if (field[3] === "0" && openOutage) {
			outages.push({ ...openOutage, endMs: realMs });
			openOutage = null;
		}
		continue;
	}
	if (field[0] !== "T") continue;
	const row = {
		monoUs: Number(field[1]), realMs, zone: field[3], owner: field[4], epoch: field[5],
		tick: Number(field[7]), digest: field[8], jumpUm: Number(field[10]),
	};
	if (!islands.has(row.zone)) islands.set(row.zone, []);
	islands.get(row.zone).push(row);
}
if (openOutage) outages.push({ ...openOutage, endMs: null });

const percentile = (sorted, p) => sorted.length ? sorted[Math.min(sorted.length - 1, Math.floor(p * sorted.length))] : NaN;
const iso = (ms) => new Date(ms).toISOString().slice(11, 23);
const report = { tickMs: TICK_MS, islands: {}, outages: outages.map((o) => ({ ...o, start: iso(o.startMs), ms: o.endMs ? o.endMs - o.startMs : null })) };
for (const [zone, rows] of islands) {
	const intervals = [];
	let longest = { ms: 0, atMs: 0, fromTick: 0 };
	const changes = [];
	let advanced = rows[0]; // the last row whose tick moved: a stall runs from it, across owner changes
	for (let i = 1; i < rows.length; i++) {
		const previous = rows[i - 1], row = rows[i];
		if (row.owner !== previous.owner || row.epoch !== previous.epoch) {
			changes.push({ at: iso(row.realMs), atMs: row.realMs, owner: `${previous.owner}->${row.owner}`, epoch: `${previous.epoch}->${row.epoch}`,
				tick: `${previous.tick}->${row.tick}`, jumpUm: row.jumpUm });
		}
		const ticks = row.tick - advanced.tick;
		if (ticks <= 0) continue;
		const ms = (row.monoUs - advanced.monoUs) / 1000;
		for (let k = 0; k < ticks; k++) intervals.push(ms / ticks);
		if (ms > longest.ms) longest = { ms, atMs: advanced.realMs, fromTick: advanced.tick };
		advanced = row;
	}
	if (Number.isFinite(toMs) && rows.length && toMs - advanced.realMs > longest.ms) // still stalled at the window's end
		longest = { ms: toMs - advanced.realMs, atMs: advanced.realMs, fromTick: advanced.tick, untilWindowEnd: true };
	const sorted = [...intervals].sort((a, b) => a - b);
	const spanS = rows.length > 1 ? (rows.at(-1).monoUs - rows[0].monoUs) / 1e6 : 0;
	const ticks = rows.length > 1 ? rows.at(-1).tick - rows[0].tick : 0;
	report.islands[zone] = {
		ticks, spanS: +spanS.toFixed(2), hz: +(ticks / spanS || 0).toFixed(2),
		p50: +percentile(sorted, 0.5).toFixed(2), p90: +percentile(sorted, 0.9).toFixed(2),
		p99: +percentile(sorted, 0.99).toFixed(2), max: +(sorted.at(-1) ?? NaN).toFixed(2),
		overBudget: sorted.filter((ms) => ms > TICK_MS).length,
		overBudgetPlus1ms: sorted.filter((ms) => ms > TICK_MS + 1).length,
		longestGap: { ms: +longest.ms.toFixed(1), from: iso(longest.atMs), fromTick: longest.fromTick, ...(longest.untilWindowEnd ? { untilWindowEnd: true } : {}) },
		ownerChanges: changes,
		maxJumpUm: Math.max(0, ...rows.map((r) => r.jumpUm)),
	};
}
if (eventsPath) {
	report.events = readFileSync(eventsPath, "utf8").trim().split("\n").map((l) => l.split("\t"))
		.filter((e) => Number(e[0]) >= fromMs && Number(e[0]) <= toMs).map((e) => `${e[1].slice(11, 23)} ${e[2]}`);
}
console.log(JSON.stringify(report, null, 1));

// Gates for the island heartbeat. A node sends one for each island it hosts every 125 ms: command type 1
// of contract-entity-packet, read with net/entity_heartbeat.mjs, copied unchanged with its golden rows.
// An island whose node has sent no heartbeat for AUTHORITY_GAP_MS is in an authority gap. The timer is
// keyed on the node, and trust on the island: the highest epoch wins.
// Run: node net/heartbeat-gate.mjs

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { suite } from "./check.mjs";

const { test, run } = suite("heartbeat gate");

const ZONE = 7777, MIDDLE_ZONE = 7778, LAST_ZONE = 7779;
const PERIOD_MS = 125;
// The heartbeat netphysd sends for zone 7777 from node 3 under lease epoch 2 at tick 1000.
const EXAMPLE_HEX = "00000000" + "611e0000" + "0300000000000000" + "0200000000000000" + "e803000000000000" + "e803000000000000"
	+ "0000000000000000" + "00000080" + "01002400" + "00".repeat(44);
const EXAMPLE = { zone: ZONE, owner: 3n, epoch: 2n, tick: 1000n, durableTick: 1000n };

const bytesOf = (hex) => new Uint8Array(Buffer.from(hex, "hex"));
const goldenRows = () => readFileSync(new URL("./heartbeat_golden.csv", import.meta.url), "utf8")
	.trim().split("\n").slice(1).map((row) => {
		const [hex, zone, owner, epoch, tick, durableTick] = row.split(",");
		return { hex, fields: { zone: Number(zone), owner: BigInt(owner), epoch: BigInt(epoch), tick: BigInt(tick), durableTick: BigInt(durableTick) } };
	});
const sameHeartbeat = (a, b) => a !== null && ["zone", "owner", "epoch", "tick", "durableTick"].every((field) => a[field] === b[field]);
const rowsMissed = (decode) => goldenRows().filter(({ hex, fields }) => !sameHeartbeat(decode(bytesOf(hex)), fields));

const beat = (zone, owner, epoch = 1n, tick = 0n) =>
	({ zone, owner: BigInt(owner), epoch: BigInt(epoch), tick: BigInt(tick), durableTick: BigInt(tick) });
// Every PERIOD_MS from `fromMs` through `toMs`, `send(timeMs)`.
function everyPeriod(fromMs, toMs, send) {
	for (let timeMs = fromMs; timeMs <= toMs; timeMs += PERIOD_MS) send(timeMs);
}
// Delivers each [atMs, heartbeat] when its time comes, and calls `check(timeMs)` every millisecond.
function play(gaps, arrivals, untilMs, check) {
	const pending = [...arrivals].sort((a, b) => a[0] - b[0]);
	for (let timeMs = 0; timeMs <= untilMs; timeMs++) {
		while (pending.length && pending[0][0] <= timeMs) gaps.receive(pending[0][1], pending.shift()[0]);
		check(timeMs);
	}
}
const gapsOf = async () => {
	const { AuthorityGaps } = await import("./authority-gaps.mjs");
	return new AuthorityGaps();
};

test("the copied decoder reads every golden row's fields, and encodes them back to the row's bytes", async () => {
	const { decodeIslandHeartbeat, encodeIslandHeartbeat } = await import("./entity_heartbeat.mjs");
	assert.equal(goldenRows().length, 64);
	const missed = rowsMissed(decodeIslandHeartbeat);
	assert.equal(missed.length, 0, `${missed.length} rows differ, the first is ${missed[0]?.hex}`);
	const reencoded = goldenRows().filter(({ hex, fields }) => Buffer.from(encodeIslandHeartbeat(fields)).toString("hex") !== hex);
	assert.equal(reencoded.length, 0);
});

test("a decoder that reads the node as 32 bits fails the golden rows", async () => {
	const { decodeIslandHeartbeat } = await import("./entity_heartbeat.mjs");
	const ownerAs32Bits = (bytes) => ({ ...decodeIslandHeartbeat(bytes), owner: BigInt(new DataView(bytes.buffer).getUint32(8, true)) });
	assert.ok(rowsMissed(ownerAs32Bits).length > 0);
});

test("the session hands the page each heartbeat decoded, never as a cube", async () => {
	const { NetphysClient, routeDatagram } = await import("./transport.mjs");
	const calls = [];
	const client = new NetphysClient({ url: "https://127.0.0.1:7443/zone", discoveryUrl: "", certHashB64Url: "", zone: ZONE, route: false }, {
		onState: (state) => calls.push(["state", state.gid]),
		onHeartbeat: (heartbeat) => calls.push(["heartbeat", heartbeat]),
	});
	routeDatagram(bytesOf(EXAMPLE_HEX), client.routeHandlers);
	assert.equal(calls.length, 1);
	assert.equal(calls[0][0], "heartbeat");
	assert.ok(sameHeartbeat(calls[0][1], EXAMPLE), `got ${JSON.stringify(calls[0][1], (_key, value) => typeof value === "bigint" ? String(value) : value)}`);
});

test("a command of type 1 whose data run is not 36 bytes reaches no handler", async () => {
	const { routeDatagram } = await import("./transport.mjs");
	const bytes = bytesOf(EXAMPLE_HEX);
	bytes[54] = 40;
	const calls = [];
	routeDatagram(bytes, { onState: () => calls.push("state"), onHeartbeat: () => calls.push("heartbeat"), onReply: () => calls.push("reply") });
	assert.deepEqual(calls, []);
});

test("an island that never sends a heartbeat never shows a gap", async () => {
	const gaps = await gapsOf();
	assert.equal(gaps.inGap(ZONE, 60_000), false);
	gaps.receive(beat(ZONE, 3), 0);
	assert.equal(gaps.inGap(MIDDLE_ZONE, 60_000), false);
	assert.deepEqual(Object.keys(gaps.report(60_000)), [String(ZONE)]);
});

test("a node's first heartbeat arms its timer: 375 ms of silence is no gap, and a moment more is", async () => {
	const { AUTHORITY_GAP_MS } = await import("./authority-gaps.mjs");
	const gaps = await gapsOf();
	assert.equal(AUTHORITY_GAP_MS, 3 * PERIOD_MS);
	gaps.receive(beat(ZONE, 3), 1000);
	assert.equal(gaps.inGap(ZONE, 1375), false);
	assert.equal(gaps.inGap(ZONE, 1376), true);
	assert.deepEqual(gaps.zonesInGap(1376), [ZONE]);
});

test("one lost heartbeat followed by a late one is no gap", async () => {
	const gaps = await gapsOf();
	const arrivals = [0, 125, 390].map((timeMs) => [timeMs, beat(ZONE, 3)]); // 250 is lost, 375 slips a tick
	play(gaps, arrivals, 390, (timeMs) => assert.equal(gaps.inGap(ZONE, timeMs), false, `gap at ${timeMs} ms`));
	const island = gaps.report(390)[ZONE];
	assert.equal(island.longestSilenceMs, 265);
	assert.equal(island.gaps, 0);
});

test("a node's heartbeat for any of its islands keeps all of them out of a gap", async () => {
	const gaps = await gapsOf();
	const arrivals = [ZONE, MIDDLE_ZONE, LAST_ZONE].map((zone) => [0, beat(zone, 3)]);
	// The middle island's heartbeat is overwritten every period; the first and last get out.
	everyPeriod(PERIOD_MS, 2000, (timeMs) => arrivals.push([timeMs, beat(ZONE, 3)], [timeMs, beat(LAST_ZONE, 3)]));
	play(gaps, arrivals, 2000, (timeMs) => assert.equal(gaps.inGap(MIDDLE_ZONE, timeMs), false, `gap at ${timeMs} ms`));
	const report = gaps.report(2000);
	assert.deepEqual([report[MIDDLE_ZONE].heartbeats, report[MIDDLE_ZONE].longestSilenceMs, report[MIDDLE_ZONE].gaps], [1, PERIOD_MS, 0]);
	assert.equal(report[ZONE].heartbeats, 17);
});

test("one node going quiet gaps only its own islands", async () => {
	const gaps = await gapsOf();
	gaps.receive(beat(ZONE, 3), 0);
	gaps.receive(beat(MIDDLE_ZONE, 4), 0);
	everyPeriod(PERIOD_MS, 500, (timeMs) => gaps.receive(beat(ZONE, 3), timeMs));
	assert.deepEqual(gaps.zonesInGap(500), [MIDDLE_ZONE]);
});

test("a fenced node's lower epoch neither takes the island nor keeps it out of a gap", async () => {
	const gaps = await gapsOf();
	gaps.receive(beat(ZONE, 4, 2), 0);
	const accepted = [];
	// Node 3 lost the island's lease, and stops beating once it learns so.
	everyPeriod(PERIOD_MS, 375, (timeMs) => accepted.push(gaps.receive(beat(ZONE, 3, 1), timeMs)));
	assert.deepEqual(accepted, [false, false, false]);
	assert.equal(gaps.inGap(ZONE, 500), true);
	assert.equal(gaps.receive(beat(ZONE, 3, 1), 2000), false, "one stale heartbeat in a gap took the island");
	const island = gaps.report(2000)[ZONE];
	assert.deepEqual([island.owner, island.epoch, island.fenced, island.inGap], ["4", "2", 4, true]);
});

test("a fenced node that keeps beating never takes an island whose node keeps beating for it", async () => {
	const gaps = await gapsOf();
	const arrivals = [];
	everyPeriod(0, 2000, (timeMs) => arrivals.push([timeMs, beat(ZONE, 4, 2)], [timeMs, beat(ZONE, 3, 1)]));
	play(gaps, arrivals, 2000, () => {});
	const island = gaps.report(2000)[ZONE];
	assert.deepEqual([island.owner, island.epoch, island.heartbeats, island.fenced], ["4", "2", 17, 17]);
});

test("lower epochs from another node that keep coming for 375 ms mean the epochs started again, and take the island", async () => {
	const gaps = await gapsOf();
	gaps.receive(beat(ZONE, 3, 7), 0);
	// A new cluster, where node 4 hosts the island at epoch 1, and its heartbeats keep coming.
	const accepted = [];
	everyPeriod(1000, 1375, (timeMs) => accepted.push(gaps.receive(beat(ZONE, 4, 1), timeMs)));
	assert.deepEqual(accepted, [false, false, false, true]);
	assert.equal(gaps.inGap(ZONE, 1375), false);
	assert.deepEqual([gaps.report(1375)[ZONE].owner, gaps.report(1375)[ZONE].epoch], ["4", "1"]);
	assert.equal(gaps.receive(beat(ZONE, 5, 2), 1400), true);
});

test("a node's own lower epoch means its epochs started again: every island it hosts takes it at once", async () => {
	const gaps = await gapsOf();
	gaps.receive(beat(ZONE, 3, 7), 0);
	gaps.receive(beat(MIDDLE_ZONE, 3, 7), 0);
	// A new cluster: node 3 is back at epoch 1 with both islands.
	const arrivals = [];
	everyPeriod(1000, 2000, (timeMs) => arrivals.push([timeMs, beat(ZONE, 3, 1)], [timeMs, beat(MIDDLE_ZONE, 3, 1)]));
	play(gaps, arrivals, 2000, (timeMs) => {
		if (timeMs >= 1000) assert.deepEqual(gaps.zonesInGap(timeMs), [], `gap at ${timeMs} ms`);
	});
	const report = gaps.report(2000);
	for (const zone of [ZONE, MIDDLE_ZONE]) {
		assert.deepEqual([report[zone].owner, report[zone].epoch, report[zone].heartbeats, report[zone].fenced], ["3", "1", 10, 0], `island ${zone}`);
	}
	assert.equal(gaps.receive(beat(MIDDLE_ZONE, 4, 2), 2010), true, "the old epoch 7 still fenced a takeover at epoch 2");
});

test("after the epochs start again, an island another node now hosts leaves a node that still beats for its other islands", async () => {
	const gaps = await gapsOf();
	gaps.receive(beat(ZONE, 3, 7), 0);
	gaps.receive(beat(MIDDLE_ZONE, 3, 7), 0);
	// A new cluster: node 3 hosts only the first island, and node 4 the middle one.
	const accepted = [];
	everyPeriod(1000, 2000, (timeMs) => {
		gaps.receive(beat(ZONE, 3, 1), timeMs);
		accepted.push(gaps.receive(beat(MIDDLE_ZONE, 4, 1), timeMs));
	});
	assert.deepEqual(accepted.slice(0, 5), [false, false, false, true, true]);
	const island = gaps.report(2000)[MIDDLE_ZONE];
	assert.deepEqual([island.owner, island.epoch, island.fenced, island.inGap], ["4", "1", 3, false]);
});

test("a higher epoch takes the island over at once and ends its gap", async () => {
	const gaps = await gapsOf();
	gaps.receive(beat(ZONE, 3, 1), 0);
	assert.equal(gaps.inGap(ZONE, 699), true);
	assert.equal(gaps.receive(beat(ZONE, 4, 2), 700), true);
	assert.equal(gaps.inGap(ZONE, 700), false);
	const island = gaps.report(700)[ZONE];
	assert.deepEqual([island.owner, island.epoch, island.longestSilenceMs, island.gaps], ["4", "2", 700, 1]);
});

test("without a lease, a node that restarts at tick 0 keeps the island", async () => {
	const gaps = await gapsOf();
	assert.equal(gaps.receive(beat(ZONE, 0, 0, 1000), 0), true);
	assert.equal(gaps.receive(beat(ZONE, 0, 0, 0), PERIOD_MS), true);
	assert.equal(gaps.report(PERIOD_MS)[ZONE].fenced, 0);
});

test("a takeover whose heartbeats for the island never arrive leaves it in a gap until one does", async () => {
	const gaps = await gapsOf();
	gaps.receive(beat(ZONE, 3, 1), 0);
	gaps.receive(beat(LAST_ZONE, 4, 1), 0);
	// Node 4 took ZONE at epoch 2, but its heartbeat for ZONE loses the outgoing slot every period.
	everyPeriod(PERIOD_MS, 2000, (timeMs) => gaps.receive(beat(LAST_ZONE, 4, 1), timeMs));
	assert.equal(gaps.inGap(ZONE, 2000), true);
	gaps.receive(beat(ZONE, 4, 2), 2010);
	assert.equal(gaps.inGap(ZONE, 2010), false);
});

test("the report gives each island's node and epoch as exact decimal strings, so it survives JSON", async () => {
	const gaps = await gapsOf();
	gaps.receive(beat(ZONE, (1n << 64n) - 1n, (1n << 63n) + 1n), 0);
	const island = JSON.parse(JSON.stringify(gaps.report(10)))[ZONE];
	assert.deepEqual([island.owner, island.epoch, island.silenceMs], ["18446744073709551615", "9223372036854775809", 10]);
});

await run();

// proof.mjs <scenario> [options] -- drive the lab page with Playwright (the pinned playwright-core, which
// works offline) and act only through the page's WebMCP tools (net/webmcp.mjs). A test-only
// document.modelContext, installed before the page's own scripts, records the tools the page registers;
// nothing here ships with the page.
//
//   rtt    one player grabs and releases cubes; each grab_cube is timed from the call to the authority's
//          reply, which is the authority op round trip the player sees
//   play   two players: A throws and B sees the cube move; B joins late, after the cubes rest, and is
//          checked for what it draws; then B throws and A sees it move
//   failover   the T4 proof. Each phase starts from a fresh space with every cube drawn. Two players throw
//          cubes of island 7777 on node 0, and one page per other node throws in that node's islands, while
//          lab.sh kills, freezes and revives nodes. Per page and island: the stall in frames, the largest
//          correction, time offline, the STATE gap and hlc order (page-metrics.mjs). Per island, from the FDB
//          observer: the commit rate, the longest gap against delta_fail and every owner change (ticks.mjs);
//          and before the first fault, the work its owner did per tick: broadcasts, committed pushes and the
//          tick interval (page-metrics.mjs islandWork).
//          --phases a,b picks phases; --headless runs Edge headless.
//
// Options: --url <page url> (required), --out <dir> for screenshots and the JSON result, --keep to leave
// the browsers open, --engine chromium|edge:
//   chromium (default) headless Chromium on SwiftShader. WSLg's WAYLAND_DISPLAY and DISPLAY are removed:
//            with them ANGLE asks SwiftShader for a Wayland surface and the page loses WebGL.
//   edge     Windows Edge on the Windows GPU, reached over CDP through WSL's mirrored 127.0.0.1, with the
//            flags that keep a covered or background window rendering. Use it when frame timing matters.
// lab.sh proof sets LAB_PLAYWRIGHT_CORE and PLAYWRIGHT_BROWSERS_PATH from lab.env.
import { execFile, execFileSync, spawn } from "node:child_process";
import { appendFileSync, mkdirSync, openSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { V_MAX, agreement, islandWork, pageView } from "./page-metrics.mjs";

const { chromium } = createRequire(import.meta.url)(process.env.LAB_PLAYWRIGHT_CORE ?? "playwright-core");
const EDGE = "/mnt/c/Program Files (x86)/Microsoft/Edge/Application/msedge.exe";
// Edge keeps its profiles in the Windows temp dir, read at run time so that no account name is written here.
const edgeProfile = (name) => `${execFileSync("/mnt/c/Windows/System32/cmd.exe", ["/d", "/c", "echo", "%TEMP%"],
	{ cwd: "/mnt/c", encoding: "utf8" }).trim()}\\hidama-lab-edge-${name}`;
const sleep = (ms) => new Promise((done) => setTimeout(done, ms));
const stamp = () => new Date().toISOString().slice(11, 23);
const log = (...parts) => console.error(stamp(), ...parts);

// Runs in the page before its scripts: record every WebMCP tool, and keep each WebTransport for getStats.
// It also records, for the failover proof, every STATE datagram (time, zone, gid, hlc, position) as the page
// receives it, and the drawn positions get_space reports at every display frame.
const INIT = () => {
	window.__webmcpTools = {};
	const recorder = { registerTool(tool) { window.__webmcpTools[tool.name] = tool; return Promise.resolve(); } };
	Object.defineProperty(document, "modelContext", { value: recorder, configurable: true });
	window.__labTransports = [];
	window.__labDatagrams = []; // flat: wall ms, zone, gid, hlc ms, hlc counter, x, y, z (um)
	window.__labFrames = []; // per frame: [wall ms, online, then zone, gid, x, y, z (m), held per drawn cube]
	const Native = window.WebTransport;
	if (Native) window.WebTransport = class extends Native {
		constructor(...args) {
			super(...args);
			window.__labTransports.push(this);
			const duplex = this.datagrams;
			const tap = new TransformStream({ transform(chunk, controller) {
				if (chunk.byteLength >= 100) { // an EntityPacket: subIndex (52) carries the zone on the STATE feed
					const view = new DataView(chunk.buffer, chunk.byteOffset, chunk.byteLength);
					const hlc = view.getBigUint64(40, true);
					window.__labDatagrams.push(performance.timeOrigin + performance.now(), view.getUint32(52, true),
						view.getUint32(0, true), Number(hlc >> 16n), Number(hlc & 0xffffn), Number(view.getBigInt64(4, true)),
						Number(view.getBigInt64(12, true)), Number(view.getBigInt64(20, true)));
				}
				controller.enqueue(chunk);
			} });
			Object.defineProperty(duplex, "readable", { value: duplex.readable.pipeThrough(tap), configurable: true });
		}
	};
	const HELD = { null: 0, you: 1 }; // 0 free, 1 held by this page, 2 held by another player
	const frame = async (at) => {
		const tool = window.__webmcpTools.get_space;
		if (tool) {
			const space = JSON.parse((await tool.execute({}, {})).content[0].text);
			const row = [performance.timeOrigin + at, space.authorityOnline ? 1 : 0];
			for (const cube of space.cubes) row.push(cube.zone ?? 0, cube.gid, ...cube.positionMetres, HELD[cube.heldBy] ?? 2);
			window.__labFrames.push(row);
		}
		requestAnimationFrame(frame);
	};
	requestAnimationFrame(frame);
};

async function callTool(page, name, input = {}) {
	return page.evaluate(async ([toolName, toolInput]) => {
		const tool = window.__webmcpTools[toolName];
		if (!tool) return { missing: toolName, registered: Object.keys(window.__webmcpTools) };
		const result = await tool.execute(toolInput, {});
		const text = result?.content?.[0]?.text ?? "";
		try { return { isError: !!result?.isError, value: JSON.parse(text) }; } catch { return { isError: !!result?.isError, value: text }; }
	}, [name, input]);
}
const getSpace = async (player) => (await callTool(player.page, "get_space")).value;

async function waitOnline(player, timeoutMs = 20000) {
	const deadline = Date.now() + timeoutMs;
	for (;;) {
		const space = await callTool(player.page, "get_space").catch(() => null);
		if (space?.value?.authorityOnline) return space.value;
		if (Date.now() > deadline) throw new Error(`${player.label}: authority never came online: ${JSON.stringify(space).slice(0, 200)}`);
		await sleep(250);
	}
}

// A late joiner on main draws nothing until something moves; RESET makes the authority send every cube.
async function ensureCubes(player, expected = 1) {
	let space = await getSpace(player);
	if (space.cubes.length >= expected) return { reset: false, cubes: space.cubes.length };
	await callTool(player.page, "reset_world");
	for (let i = 0; i < 20 && space.cubes.length < expected; i++) {
		await sleep(250);
		space = await getSpace(player);
	}
	return { reset: true, cubes: space.cubes.length };
}

// The largest drawn displacement of one cube (by gid) in a player's view over ms.
async function watchMotion(player, gid, ms) {
	const position = async () => (await getSpace(player)).cubes.find((cube) => cube.gid === gid)?.positionMetres ?? null;
	const start = await position();
	let moved = 0, drawn = !!start;
	const deadline = Date.now() + ms;
	while (Date.now() < deadline) {
		const now = await position();
		if (now && start) moved = Math.max(moved, Math.hypot(...now.map((v, i) => v - start[i])));
		drawn ||= !!now;
		await sleep(50);
	}
	return { gid, drawn, movedM: +moved.toFixed(3) };
}

async function throwFree(player, preferIndex, velocity = [1.0, 3.0, 0.0]) {
	const cubes = (await getSpace(player)).cubes.filter((cube) => cube.heldBy === null);
	const cube = cubes.find((entry) => entry.index === preferIndex) ?? cubes[0];
	if (!cube) throw new Error(`${player.label} draws no free cube`);
	const result = await callTool(player.page, "throw_cube", { cube: cube.index, velocity });
	log(player.label, "throw_cube", cube.index, JSON.stringify(result.value).slice(0, 80));
	return { index: cube.index, gid: cube.gid, ok: !result.isError };
}

class Lab {
	static edgeLaunches = 0;
	constructor(engine, headless = false) { this.engine = engine; this.headless = headless; this.browsers = []; }

	async player(label, url) {
		let context;
		if (this.engine === "edge") { // one Edge instance per player, each with its own profile
			// Two sets of ports and profiles in turn, so a phase never meets the Edge its previous phase closed
			const port = 9231 + (Lab.edgeLaunches++ % 8);
			spawn(EDGE, [`--remote-debugging-port=${port}`, `--user-data-dir=${edgeProfile(`${label}-${port}`)}`, "--no-first-run",
				"--no-default-browser-check", "--disable-features=msEdgeSidebarV2", "--window-size=960,760", "--new-window",
				"--disable-backgrounding-occluded-windows", "--disable-renderer-backgrounding",
				"--disable-background-timer-throttling", `--window-position=${970 * this.browsers.length},0`,
				...(this.headless ? ["--headless=new"] : []), "about:blank"],
			{ detached: true, stdio: "ignore" }).unref();
			let browser;
			for (let i = 0; !browser; i++) {
				browser = await chromium.connectOverCDP(`http://127.0.0.1:${port}`).catch(async (error) => {
					if (i > 80) throw error;
					await sleep(250);
				});
			}
			this.browsers.push(browser);
			context = browser.contexts()[0];
		} else {
			if (!this.chromium) {
				const env = { ...process.env };
				delete env.DISPLAY;
				delete env.WAYLAND_DISPLAY;
				this.chromium = await chromium.launch({ headless: true, env,
					args: ["--enable-unsafe-swiftshader", "--use-angle=swiftshader", "--ignore-gpu-blocklist"] });
				this.browsers.push(this.chromium);
			}
			context = await this.chromium.newContext({ viewport: { width: 1100, height: 690 } });
		}
		await context.addInitScript(INIT);
		const page = context.pages()[0] ?? await context.newPage();
		page.on("pageerror", (error) => log(label, "page error:", error.message));
		await page.goto(url);
		return { label, page };
	}

	async close(keep) {
		if (keep) return;
		for (const browser of this.browsers) {
			// A browser reached over CDP only disconnects on close(); Edge itself is closed through CDP.
			if (this.engine === "edge") await (await browser.newBrowserCDPSession()).send("Browser.close").catch(() => {});
			await browser.close().catch(() => {});
		}
	}
}

async function rtt({ url, out, engine, keep }, cycles = 16) {
	const lab = new Lab(engine);
	const a = await lab.player("A", url);
	const result = { url, engine, startedAt: new Date().toISOString(), online: await waitOnline(a) };
	delete result.online.cubes;
	await callTool(a.page, "reset_world"); // a fresh world: a hold whose player left would keep a cube taken
	result.cubesAtStart = await ensureCubes(a, 16);
	const trips = [];
	for (let i = 0; i < cycles; i++) {
		const free = (await getSpace(a)).cubes.filter((cube) => cube.heldBy === null);
		const cube = free[i % Math.max(free.length, 1)];
		if (!cube) break;
		trips.push(await a.page.evaluate(async (index) => {
			const tools = window.__webmcpTools;
			const start = performance.now();
			const grabbed = await tools.grab_cube.execute({ cube: index }, {});
			const ms = performance.now() - start;
			await tools.release_cube.execute({ cube: index }, {});
			return { cube: index, ms: +ms.toFixed(2), reply: grabbed?.content?.[0]?.text ?? "" };
		}, cube.index));
		await sleep(250);
	}
	const committed = trips.filter((trip) => /COMMITTED/.test(trip.reply)).map((trip) => trip.ms).sort((x, y) => x - y);
	const at = (q) => committed[Math.min(committed.length - 1, Math.floor(q * committed.length))];
	result.grabRoundTripMs = { committed: committed.length, of: trips.length, min: committed[0], p50: at(0.5), p90: at(0.9), max: committed.at(-1) };
	result.quic = await a.page.evaluate(async () => Promise.all(window.__labTransports.map(async (wt) => {
		if (typeof wt.getStats !== "function") return { error: "no WebTransport.getStats" };
		const stats = await wt.getStats().catch((error) => ({ error: String(error) }));
		return stats.error ? stats : { smoothedRttMs: stats.smoothedRtt, minRttMs: stats.minRtt, rttVariationMs: stats.rttVariation };
	})));
	result.trips = trips;
	writeFileSync(join(out, "rtt.json"), JSON.stringify(result, null, 1));
	console.log(JSON.stringify({ ...result, trips: undefined }, null, 1));
	await lab.close(keep);
}

async function play({ url, out, engine, keep }) {
	const lab = new Lab(engine);
	const result = { url, engine, startedAt: new Date().toISOString() };
	const a = await lab.player("A", url);
	result.aOnline = (await waitOnline(a)).authorityOnline;
	await sleep(1500);
	result.aCubesAtStart = await ensureCubes(a, 16);
	result.aFirstThrow = await throwFree(a, 5);
	await sleep(4000); // let it come to rest before B joins
	const b = await lab.player("B", url);
	result.bOnline = (await waitOnline(b)).authorityOnline;
	await sleep(3000);
	result.lateJoinerCubes = (await getSpace(b)).cubes.length;
	await b.page.screenshot({ path: join(out, "b-late-join.png") });
	log("B joined late and draws", result.lateJoinerCubes, "cubes");
	const second = await throwFree(a, 9);
	result.aThrowSeenByB = { thrown: second, ...(await watchMotion(b, second.gid, 4000)) };
	result.lateJoinerCubesAfterMotion = (await getSpace(b)).cubes.length;
	if (result.lateJoinerCubesAfterMotion < 16) { // the second remedy for a late joiner: RESET
		await callTool(b.page, "reset_world");
		await sleep(3000);
		result.lateJoinerCubesAfterReset = (await getSpace(b)).cubes.length;
	}
	const third = await throwFree(b, 12);
	result.bThrowSeenByA = { thrown: third, ...(await watchMotion(a, third.gid, 4000)) };
	const [viewA, viewB] = [await getSpace(a), await getSpace(b)];
	const gaps = viewA.cubes.map((cube) => {
		const other = viewB.cubes.find((entry) => entry.gid === cube.gid);
		return other ? Math.hypot(...cube.positionMetres.map((v, i) => v - other.positionMetres[i])) : null;
	}).filter((gap) => gap !== null);
	result.agreement = { cubesInBoth: gaps.length, maxGapM: +Math.max(0, ...gaps).toFixed(3) };
	await a.page.screenshot({ path: join(out, "a.png") });
	await b.page.screenshot({ path: join(out, "b.png") });
	result.pass = result.aThrowSeenByB.movedM > 0.05 && result.bThrowSeenByA.movedM > 0.05;
	writeFileSync(join(out, "play.json"), JSON.stringify(result, null, 1));
	console.log(JSON.stringify(result, null, 1));
	await lab.close(keep);
}

// ---- failover: the T4 proof. Pages throw cubes without pause while lab.sh kills, freezes and revives
// nodes; each phase starts from a fresh space with every cube drawn. ----------------------------------------
const runFile = promisify(execFile);
const HERE = dirname(fileURLToPath(import.meta.url));
const ZONE = 7777; // Morton places it on node 0 (node ID 1), and node 2 (node ID 3) ghosts it
const DELTA_FAIL_MS = (31 * 1000) / 64; // increment 3: the 390 ms tlog stall plus the 6-tick latency floor
const A_HALF = 9.81 / 2;
const OWNERS = { 7777: 1, 7778: 2, 7801: 2, 7802: 3 }; // node IDs, as Morton places the lab's islands in mode three
// [label, node, islands it throws in]. A page on main draws only the islands of the node it is connected to, and
// it resets only the islands it already draws or its own zone, so each island gets a page that names it: a
// quiet island sends a late page no snapshot (bug G). The two players share ZONE.
const PAGES = [["A", 0, [ZONE]], ["B", 0, [ZONE]], ["N1", 1, [7778]], ["N1b", 1, [7801]], ["N2", 2, [7802]]];
const CUBE = 6; // values per drawn cube in a frame row: zone, gid, x, y, z, held (0 free, 1 by this page, 2 by another)
const nodeUrl = (base, node, zone) => { // the same page, pinned to another node's gateway
	const url = new URL(base);
	url.searchParams.set("gw", `https://127.0.0.1:${7443 + 10 * node}/zone`);
	url.searchParams.set("disc", `http://127.0.0.1:${7444 + 10 * node}/cert-hash`);
	url.searchParams.set("zone", String(zone));
	return url.toString();
};
const PHASES = { // [seconds after play starts, lab.sh command...]; kill-adopter kills whichever node took ZONE
	steady: { seconds: 40, steps: [] },
	"kill-owner": { seconds: 80, steps: [[15, "kill", "0"], [55, "up", "0"]] },
	"kill-non-owner": { seconds: 60, steps: [[15, "kill", "1"], [40, "up", "1"]] },
	"kill-two": { seconds: 85, steps: [[15, "kill", "1"], [15, "kill", "2"], [45, "up", "1", "2"]] },
	"freeze-owner": { seconds: 70, steps: [[15, "freeze", "0"], [25, "thaw", "0"]] },
	"revive-then-kill-adopter": { seconds: 105, steps: [[15, "kill", "0"], [30, "up", "0"], [50, "kill-adopter"], [80, "up-adopter"]] },
};

async function labsh(...args) {
	const started = Date.now();
	try {
		return (await runFile(join(HERE, "lab.sh"), args, { timeout: 600000, maxBuffer: 64 << 20 })).stdout;
	} catch (error) {
		log("lab.sh", args.join(" "), "failed after", Date.now() - started, "ms:", String(error.message).split("\n")[0]);
		return null;
	}
}

async function ownerOf(zone) { // from the first node whose discovery answers
	for (const port of [7444, 7454, 7464]) {
		try {
			const answer = await (await fetch(`http://127.0.0.1:${port}/owner?zone=${zone}`, { signal: AbortSignal.timeout(1000) })).json();
			if (answer?.owner) return answer;
		} catch { /* that node is down */ }
	}
	return null;
}

async function fdbRoles() { // the node of each FDB role, cluster controller and master included
	const text = (await labsh("fdbcli", "--exec", "status json")) ?? "";
	try {
		const roles = {};
		for (const process of Object.values(JSON.parse(text.slice(text.indexOf("{"))).cluster.processes)) {
			for (const { role } of process.roles ?? []) (roles[role] ??= new Set()).add(process.locality?.zoneid ?? process.address);
		}
		return Object.fromEntries(Object.entries(roles).map(([role, nodes]) => [role, [...nodes].sort().join(",")]));
	} catch (error) {
		return { error: String(error).slice(0, 200) };
	}
}

async function freshSpace() { // every node up, FDB tolerant, the lab's zones reseeded, ZONE on node 0 and staying
	for (let attempt = 1; attempt <= 3; attempt++) {
		await labsh("up");
		await labsh("wait-healthy", "300");
		await labsh("fresh-space");
		await labsh("up");
		await sleep(12000); // past netphysd's start: a slow start loses its own lease to the neighbour's ghost
		const owner = await ownerOf(ZONE);
		if (owner?.owner === 1) return attempt;
		log("fresh space:", ZONE, "is", JSON.stringify(owner), "-- once more");
	}
	throw new Error(`${ZONE} did not settle on node 0`);
}

async function throwLoop(player, zones, state) { // grab, push, release through WebMCP; a lost GRAB costs the reply timeout
	while (!state.stop) {
		const started = Date.now();
		const velocity = [Math.random() * 4 - 2, 6 + Math.random() * 2, Math.random() * 4 - 2].map((v) => +v.toFixed(2));
		let outcome, cube;
		try {
			const free = (await getSpace(player)).cubes.filter((candidate) => candidate.heldBy === null && zones.includes(candidate.zone));
			cube = free[Math.floor(Math.random() * free.length)];
			outcome = cube ? (await callTool(player.page, "throw_cube", { cube: cube.index, velocity })) : { isError: true, value: "no free cube" };
		} catch (error) {
			outcome = { isError: true, value: `exception: ${error.message}` };
		}
		state.throws.push({ at: started, player: player.label, zone: cube?.zone ?? null, gid: cube?.gid ?? null, ok: !outcome.isError,
			ms: Date.now() - started, outcome: String(outcome.value).slice(0, 70) });
		await sleep(outcome.isError ? 400 : 600);
	}
}

const quantile = (sorted, q) => (sorted.length ? sorted[Math.min(sorted.length - 1, Math.floor(q * sorted.length))] : null);
const round = (value, digits = 1) => (value === null || value === undefined ? null : +value.toFixed(digits));

async function failoverPhase(name, spec, { url, engine, out, headless }) {
	const mark = (text) => appendFileSync(join(out, "marks.tsv"), `${Date.now()}\t${new Date().toISOString()}\t${text}\n`);
	const zonesOf = Object.fromEntries(PAGES.map(([label, , zones]) => [label, zones]));
	const drawnOf = async (page) => (await getSpace(page)).cubes.filter((cube) => zonesOf[page.label].includes(cube.zone)).length;
	let attempts = 0, roles, lab, pages, drawn = [];
	for (;;) { // a new peer or a RESET can crash netphysd on main (bug B): then set the phase up again
		attempts += await freshSpace();
		roles = await fdbRoles();
		lab = new Lab(engine, headless);
		pages = [];
		for (const [label, node, zones] of PAGES) pages.push(await lab.player(label, node ? nodeUrl(url, node, zones[0]) : url));
		for (const page of pages) await waitOnline(page);
		// One RESET per island, from the page that names it, wakes every cube there so that each page draws them
		// all. A lost RESET is sent again.
		const resetters = pages.filter((page, i) => i === 0 || PAGES[i][2][0] !== PAGES[i - 1][2][0]);
		for (let i = 0; i < 60; i++) {
			if (i % 10 === 0) for (const page of resetters) await callTool(page.page, "reset_world").catch(() => null);
			drawn = await Promise.all(pages.map(drawnOf));
			if (drawn.every((count, k) => count >= 16 * PAGES[k][2].length)) break;
			await sleep(250);
		}
		await sleep(3000);
		const owners = await Promise.all(Object.keys(OWNERS).map(async (zone) => (await ownerOf(zone))?.owner));
		if (owners.every((owner, i) => owner === Object.values(OWNERS)[i])) break;
		if (attempts >= 6) throw new Error(`${name}: the islands did not stay with their owners: ${owners}`);
		log(name, "owners after the pages joined:", owners.join(","), "-- setting the phase up again");
		await lab.close(false);
	}
	const data = Object.fromEntries(pages.map((page) => [page.label, { frames: [], datagrams: [] }]));
	const drain = async () => {
		for (const page of pages) {
			const got = await page.page.evaluate(() => ({ frames: window.__labFrames.splice(0), datagrams: window.__labDatagrams.splice(0) })).catch(() => null);
			if (!got) continue;
			for (const row of got.frames) data[page.label].frames.push(row);
			for (const value of got.datagrams) data[page.label].datagrams.push(value);
		}
	};
	await drain(); // drop what the pages recorded before play
	for (const page of pages) { data[page.label].frames.length = 0; data[page.label].datagrams.length = 0; }
	const state = { stop: false, throws: [] };
	const start = Date.now();
	mark(`${name} start`);
	const thrower = Promise.all(pages.map((page) => throwLoop(page, zonesOf[page.label], state)));
	const drainer = (async () => { while (!state.stop) { await sleep(2000); await drain(); } })();
	const faults = [];
	let adopter = null;
	for (const [second, action, ...args] of spec.steps) {
		await sleep(Math.max(0, start + second * 1000 - Date.now()));
		let command = [action, ...args];
		if (action === "kill-adopter") {
			const owner = await ownerOf(ZONE);
			adopter = owner && owner.owner !== 1 ? String(owner.owner - 1) : null;
			if (!adopter) { faults.push({ at: Date.now(), command: "kill-adopter skipped", owner }); continue; }
			command = ["kill", adopter];
		} else if (action === "up-adopter") {
			if (!adopter) continue;
			command = ["up", adopter];
		}
		const at = Date.now();
		mark(`${name} ${command.join(" ")}`);
		await labsh(...command);
		faults.push({ at, tookMs: Date.now() - at, command: command.join(" "), owner: await ownerOf(ZONE) });
		log(name, command.join(" "), "done");
	}
	await sleep(Math.max(0, start + spec.seconds * 1000 - Date.now()));
	state.stop = true;
	await Promise.all([thrower, drainer]);
	await drain();
	const end = Date.now();
	mark(`${name} end`);
	await lab.close(false);
	const faultAt = faults[0]?.at ?? null;
	const views = Object.fromEntries(PAGES.map(([label, , zones]) => [label, Object.fromEntries(zones.map((zone) => [zone, {
		whole: pageView(data[label].frames, data[label].datagrams, zone, start, end),
		beforeFault: faultAt ? pageView(data[label].frames, data[label].datagrams, zone, start, faultAt) : null,
	}]))]));
	const throws = Object.fromEntries(PAGES.map(([label]) => {
		const mine = state.throws.filter((t) => t.player === label);
		return [label, { ok: mine.filter((t) => t.ok).length, failed: mine.filter((t) => !t.ok).length,
			failures: [...new Set(mine.filter((t) => !t.ok).map((t) => t.outcome.replace(/\d+/g, "#")))] }];
	}));
	const result = { phase: name, start: new Date(start).toISOString(), seconds: (end - start) / 1000, freshSpaceAttempts: attempts,
		cubesDrawnAtStart: Object.fromEntries(PAGES.map(([label], k) => [label, drawn[k]])), fdbRolesBeforeFault: roles,
		faults: faults.map((f) => ({ ...f, at: new Date(f.at).toISOString().slice(11, 23) })), throws,
		deltaFailMs: round(DELTA_FAIL_MS), ghostBoundM: round(V_MAX * (DELTA_FAIL_MS / 1000) + A_HALF * (DELTA_FAIL_MS / 1000) ** 2, 2),
		agreement: { [ZONE]: agreement(data.A.frames, data.B.frames, ZONE, start, end) }, pages: views };
	writeFileSync(join(out, `${name}.json`), JSON.stringify(result, null, 1));
	writeFileSync(join(out, `${name}.raw.json`), JSON.stringify({ pages: PAGES, cubeStride: CUBE, data, throws: state.throws }));
	return { result, data, throws: state.throws, faultAt };
}

// ticks.mjs's summary of the FDB observer's trace for [from, to]
async function ticksSummary(out, from, to) {
	const { stdout } = await runFile(process.execPath, [join(HERE, "ticks.mjs"), join(out, "observe.tsv"), "--from", String(from), "--to", String(to)],
		{ maxBuffer: 64 << 20 }).catch((error) => ({ stdout: JSON.stringify({ error: String(error.message).split("\n")[0] }) }));
	return JSON.parse(stdout);
}

// The authority side of a phase: per island the commit rate, the longest gap between two commits that moved its
// tick, and every owner/epoch change.
function authority(summary) {
	return { outages: summary.outages, islands: Object.fromEntries(Object.entries(summary.islands ?? {}).map(([zone, island]) => [zone, {
		hz: island.hz, longestGapMs: island.longestGap.ms, gapFrom: island.longestGap.from, gapToEnd: !!island.longestGap.untilWindowEnd,
		deltaFails: round(island.longestGap.ms / DELTA_FAIL_MS, 1), ownerChanges: island.ownerChanges }])) };
}

async function failover(options) {
	const names = options.phases ? options.phases.split(",") : Object.keys(PHASES);
	for (const name of names) if (!PHASES[name]) throw new Error(`unknown phase ${name}; phases: ${Object.keys(PHASES).join(", ")}`);
	const results = [];
	const began = new Date();
	// The observer reads every island's lease, tick and poses from FDB every 4 ms for the whole run, in its own
	// process group so that it can be stopped with its sandbox.
	const observer = spawn(join(HERE, "lab.sh"), ["observe", "86400"], { detached: true,
		stdio: ["ignore", openSync(join(options.out, "observe.tsv"), "w"), "ignore"] });
	for (const name of names) {
		log("phase", name);
		const { result, data, throws, faultAt } = await failoverPhase(name, PHASES[name], options);
		const [from, to] = [Date.parse(result.start), Date.parse(result.start) + result.seconds * 1000];
		result.authority = authority(await ticksSummary(options.out, from, to));
		// What each island's owner did per tick under the players' load: before the first fault.
		const underLoad = await ticksSummary(options.out, from, faultAt ?? to);
		result.work = { window: faultAt ? "before the first fault" : "whole phase", islands: Object.fromEntries(Object.keys(OWNERS)
			.map((zone) => [zone, islandWork(data, throws, Number(zone), from, faultAt ?? to, underLoad.islands?.[zone])])) };
		writeFileSync(join(options.out, `${name}.json`), JSON.stringify(result, null, 1));
		results.push(result);
		for (const [zone, island] of Object.entries(result.authority.islands)) {
			log(name, `authority ${zone}: ${island.hz} Hz, gap ${island.longestGapMs} ms = ${island.deltaFails} x delta_fail from ${island.gapFrom}`
				+ `${island.gapToEnd ? " to the end" : ""}; ${island.ownerChanges.map((c) => `${c.owner}@e${c.epoch} at ${c.at}`).join(", ") || "no owner change"}`);
		}
		for (const [zone, work] of Object.entries(result.work.islands)) {
			if (!work) continue;
			log(name, `work ${zone} (${result.work.window}): ${work.ticksPerS} ticks/s, tick interval p50 ${work.tickMs.p50} ms,`
				+ ` p90 ${work.tickMs.p90} ms, max ${work.tickMs.max} ms; ${work.broadcastsPerTick} broadcasts per tick (${work.broadcastsPerS}/s),`
				+ ` ${work.committedPushesPerTick} committed pushes per tick (${work.committedPushesPerS}/s), GRAB+RELEASE ${work.committedGrabReleasePerS}/s`);
		}
		for (const [label, zones] of Object.entries(result.pages)) {
			for (const [zone, { whole: v }] of Object.entries(zones)) {
				log(name, `${label} ${zone}: ${v.fps} fps, ${v.cubesDrawn} cubes, throws ${result.throws[label].ok}/${result.throws[label].ok + result.throws[label].failed},`
					+ ` stall ${v.stall.frames} frames ${v.stall.ms} ms from ${v.stall.from}, correction ${v.correction.excessM} m (jump ${v.correction.m} m) at ${v.correction.at},`
					+ ` offline ${v.longestOfflineMs} ms, STATE gap ${v.state.longestGapMs} ms, hlc regressions ${v.state.hlcRegressions}, runaway ${v.runawayCubes}`);
			}
		}
	}
	try { process.kill(-observer.pid, "SIGTERM"); } catch { /* already gone */ }
	writeFileSync(join(options.out, "failover.json"), JSON.stringify(results, null, 1));
	// netphysd's own account of the run: claims, failovers, fences and process exits
	const journal = await runFile("journalctl", ["--user", "-u", "hidama-lab-netphysd@*", "--since", began.toISOString().replace("T", " ").slice(0, 19) + " UTC",
		"--no-pager", "-o", "short-iso-precise"], { maxBuffer: 256 << 20 }).catch(() => ({ stdout: "" }));
	writeFileSync(join(options.out, "netphysd-events.txt"), journal.stdout.split("\n")
		.filter((line) => /status=|CLAIMED|FENCED|FAILOVER|LOST|dropping/.test(line)).join("\n") + "\n");
}

const [scenario, ...rest] = process.argv.slice(2);
const options = { keep: rest.includes("--keep"), headless: rest.includes("--headless"), engine: "chromium" };
for (const key of ["url", "out", "engine", "phases"]) {
	const at = rest.indexOf(`--${key}`);
	if (at >= 0) options[key] = rest[at + 1];
}
options.out ??= ".";
mkdirSync(options.out, { recursive: true });
switch (scenario) {
	case "rtt":
		await rtt(options);
		break;
	case "play":
		await play(options);
		break;
	case "failover":
		await failover(options);
		break;
	default:
		console.error("usage: proof.mjs rtt|play|failover --url <page url> [--out dir] [--engine chromium|edge [--headless]] [--phases a,b] [--keep]");
		process.exit(64);
}

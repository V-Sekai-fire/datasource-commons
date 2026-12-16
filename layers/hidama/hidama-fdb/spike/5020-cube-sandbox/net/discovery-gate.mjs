// Gates for finding an island's owner and following it. The owner's discovery keeps the scheme of the
// configured `disc` (plain http in the lab, https on a public host), and a page with no session asks again within a
// second, not after a growing backoff, so it reaches an island's new owner soon after discovery names one.
// Run: node net/discovery-gate.mjs

import assert from "node:assert/strict";
import { readdirSync, readFileSync } from "node:fs";
import { suite } from "./check.mjs";
import { ManualTimers } from "./manual-timers.mjs";

const { test, run } = suite("discovery gate");

const ZONE = 7777;
const PAGE = "http://127.0.0.1:8080/index.html";
const RETRY_DEADLINE_MS = 1000; // the longest a page with no session may wait before it asks again
const DOWN_MS = 40000; // how long the lab kept node 0 down
const STEP_MS = 25;

const sameBytes = (a, b) => a?.length === b.length && a.every((byte, index) => byte === b[index]);
const answer = (body, status = 200) => ({ ok: status < 300, status, json: async () => body });
const settle = async () => { for (let round = 0; round < 3; round++) await new Promise(setImmediate); };

// netphysd nodes as the lab runs them, behind a discovery front where the first node that answers wins
// (lab/serve.mjs). Each node serves discovery in `scheme` (plain http in the lab): /cert-hash, and
// /owner?zone=N, which reads the lease, so it names a dead owner until the lease moves. A WebTransport
// session to a node comes up only when it is pinned with that node's certificate hash.
class FakeLab {
	constructor(timers, scheme) {
		this.timers = timers;
		this.front = `${scheme}://127.0.0.1:8080/discovery`;
		this.nodes = [0, 1, 2].map((slot) => ({
			id: slot + 1, alive: true, hash: new Uint8Array(32).fill(slot + 1), sessions: new Set(),
			sessionUrl: `https://127.0.0.1:${7443 + 10 * slot}/zone`,
			discoveryOrigin: `${scheme}://127.0.0.1:${7444 + 10 * slot}`,
			endpoint: `127.0.0.1:${7443 + 10 * slot}:${7444 + 10 * slot}`,
		}));
		this.owners = new Map(); // zone -> owning node, or null while unleased
		this.handshakes = []; // { url, pinned, atMs }
	}

	lease(zone, node) { this.owners.set(zone, node); }
	kill(node) { node.alive = false; for (const endSession of node.sessions) endSession(); node.sessions.clear(); }
	revive(node) { node.alive = true; }

	discovery(node, url) {
		if (url.pathname.endsWith("/cert-hash"))
			return answer({ serverCertificateHashes: [{ algorithm: "sha-256", value: Buffer.from(node.hash).toString("base64url") }] });
		const zone = Number(url.searchParams.get("zone"));
		const owner = this.owners.get(zone);
		return answer({ zone, owner: owner?.id ?? 0, epoch: 1, endpoint: owner?.endpoint ?? "" });
	}

	async fetch(resource) {
		const url = new URL(String(resource), globalThis.location?.href);
		if (url.href.startsWith(`${this.front}/`)) {
			const node = this.nodes.find((candidate) => candidate.alive);
			return node ? this.discovery(node, new URL(url.href.slice(this.front.length), node.discoveryOrigin)) : answer({}, 502);
		}
		const node = this.nodes.find((candidate) => candidate.discoveryOrigin === url.origin);
		if (!node?.alive) throw new TypeError("Failed to fetch"); // nothing listens there in that scheme
		return this.discovery(node, url);
	}

	webTransport() {
		const lab = this;
		return class {
			constructor(url, options = {}) {
				const node = lab.nodes.find((candidate) => candidate.sessionUrl === url);
				const pinned = (options.serverCertificateHashes ?? []).some((pin) => node && sameBytes(pin.value, node.hash));
				lab.handshakes.push({ url, pinned, atMs: lab.timers.now() });
				let endSession;
				this.closed = new Promise((resolve) => { endSession = resolve; });
				const up = Boolean(node?.alive && pinned);
				this.ready = up ? Promise.resolve() : Promise.reject(new Error("Opening handshake failed."));
				if (up) node.sessions.add(endSession);
				this.close = () => { node?.sessions.delete(endSession); endSession(); };
				const ended = this.closed.then(() => ({ done: true }));
				this.datagrams = { readable: { getReader: () => ({ read: () => ended }) }, writable: { getWriter: () => ({ write: async () => {} }) } };
			}
		};
	}
}

// Runs `body` with the lab standing in for the network and a manual clock for the timers, then puts the
// real ones back and closes every page it opened.
async function inLab(body, { scheme = "http" } = {}) {
	const { NetphysClient } = await import("./transport.mjs");
	const timers = new ManualTimers();
	const lab = new FakeLab(timers, scheme);
	const replaced = ["fetch", "WebTransport", "setTimeout", "clearTimeout", "location"];
	const saved = new Map(replaced.map((name) => [name, Object.getOwnPropertyDescriptor(globalThis, name)]));
	const pages = [];
	Object.assign(globalThis, {
		fetch: (resource) => lab.fetch(resource),
		WebTransport: lab.webTransport(),
		setTimeout: (callback, delayMs) => timers.setTimeout(callback, delayMs),
		clearTimeout: (id) => timers.clearTimeout(id),
	});
	const openPage = async (config) => {
		const client = new NetphysClient({ certHashB64Url: "", zone: ZONE, ...config });
		pages.push(client);
		await client.connect();
		await settle();
		return client;
	};
	// Advances the clock in steps until `done()` holds; returns the time that took, or Infinity.
	const runFor = async (limitMs, done = () => false) => {
		for (let elapsedMs = STEP_MS; elapsedMs <= limitMs; elapsedMs += STEP_MS) {
			timers.advance(STEP_MS);
			await settle();
			if (done()) return elapsedMs;
		}
		return Infinity;
	};
	try {
		await body({ lab, timers, openPage, runFor });
	} finally {
		for (const client of pages) await client.close();
		for (const [name, descriptor] of saved) {
			if (descriptor) Object.defineProperty(globalThis, name, descriptor);
			else delete globalThis[name];
		}
	}
}

test("the owner's discovery keeps the scheme of the configured disc, and its session stays https", async () => {
	const { resolveOwner } = await import("./config.mjs");
	await inLab(async ({ lab }) => {
		const owner = lab.nodes[1];
		lab.lease(ZONE, owner);
		const expected = { owner: owner.id, url: owner.sessionUrl, discoveryUrl: `${owner.discoveryOrigin}/cert-hash` };
		assert.deepEqual(await resolveOwner({ route: true, discoveryUrl: `${lab.front}/cert-hash` }, ZONE), expected,
			"the owner's discovery must speak http when the configured disc does");
		globalThis.location = { href: PAGE, search: "" };
		assert.deepEqual(await resolveOwner({ route: true, discoveryUrl: "/discovery/cert-hash" }, ZONE), expected,
			"a disc relative to the page takes the page's scheme");
	});
	await inLab(async () => {
		globalThis.fetch = async () => answer({ zone: ZONE, owner: 1, epoch: 1, endpoint: "node1.internal:443:8443" });
		assert.deepEqual(await resolveOwner({ route: true, discoveryUrl: "https://server.example/cert-hash" }, ZONE),
			{ owner: 1, url: "https://node1.internal:443/zone", discoveryUrl: "https://node1.internal:8443/cert-hash" });
	});
});

test("a lab-style http disc brings the session up on the island's owner, pinned with the owner's hash", async () => {
	const { Status } = await import("./transport.mjs");
	await inLab(async ({ lab, openPage }) => {
		const [gateway, owner] = lab.nodes;
		lab.lease(ZONE, owner);
		const page = await openPage({ url: gateway.sessionUrl, discoveryUrl: `${lab.front}/cert-hash`, route: true });
		const { url, pinned } = lab.handshakes.at(-1);
		assert.deepEqual({ url, pinned }, { url: owner.sessionUrl, pinned: true },
			"the session to the owner must carry the pin fetched from the owner's plain-http discovery");
		assert.equal(page.status, Status.up);
	});
});

test("with no injected host and no params, the page has no default server", async () => {
	const { configFrom, CONFIG } = await import("./config.mjs");
	assert.deepEqual({ url: configFrom("").url, discoveryUrl: configFrom("").discoveryUrl }, { url: "", discoveryUrl: "" });
	assert.deepEqual({ url: CONFIG.url, discoveryUrl: CONFIG.discoveryUrl, route: CONFIG.route }, { url: "", discoveryUrl: "", route: true },
		"a page with no meta tag and no params must not invent a server");
});

test("an injected host makes the default session and discovery urls", async () => {
	const { configFrom } = await import("./config.mjs");
	const config = configFrom("", "server.example");
	assert.deepEqual({ url: config.url, discoveryUrl: config.discoveryUrl },
		{ url: "https://server.example/zone", discoveryUrl: "https://server.example/cert-hash" });
});

test("the query params win over an injected host", async () => {
	const { configFrom } = await import("./config.mjs");
	const config = configFrom("?gw=https://a.example:9/zone&disc=http://b.example:8/cert-hash&cert=abc&zone=5&route=0", "server.example");
	assert.deepEqual({ url: config.url, discoveryUrl: config.discoveryUrl, certHashB64Url: config.certHashB64Url, zone: config.zone, route: config.route },
		{ url: "https://a.example:9/zone", discoveryUrl: "http://b.example:8/cert-hash", certHashB64Url: "abc", zone: 5, route: false });
});

test("a page with no server says what it needs, and does not connect", async () => {
	const { SERVER_MISSING_MESSAGE } = await import("./config.mjs");
	assert.match(String(SERVER_MISSING_MESSAGE), /\?gw.*\?disc/, "the message must name both params");
	const page = readFileSync(new URL("../index.html", import.meta.url), "utf8");
	assert.match(page, /SERVER_MISSING_MESSAGE/, "the page must show the message");
	assert.match(page, /if \(CONFIG\.url\) client\.connect\(\)/, "the page must not connect without a server");
});

// The page source names no hosting vendor: the Pages workflow injects the server address at publish.
const VENDOR_NAME = /\bfly\b|flyctl|fly\.(io|dev)|\bFLY_/i;
const vendorLinesIn = (text) => text.split("\n").map((line, index) => ({ line, number: index + 1 })).filter(({ line }) => VENDOR_NAME.test(line));
function pageSources() {
	const netDirectory = new URL(".", import.meta.url);
	const own = new URL(import.meta.url).pathname;
	const sources = [["index.html", readFileSync(new URL("../index.html", import.meta.url), "utf8")]];
	for (const name of readdirSync(netDirectory).filter((file) => file.endsWith(".mjs"))) {
		if (new URL(name, netDirectory).pathname !== own) sources.push([`net/${name}`, readFileSync(new URL(name, netDirectory), "utf8")]);
	}
	// The flake check sees only this directory, so it hands the workflow in by path.
	const workflow = process.env.PAGES_WORKFLOW_FILE ?? new URL("../../../.github/workflows/cube-sandbox-pages.yml", import.meta.url).pathname;
	sources.push(["cube-sandbox-pages.yml", readFileSync(workflow, "utf8")]);
	return sources;
}

test("the page source names no vendor host or vendor name", () => {
	const found = pageSources().flatMap(([name, text]) => vendorLinesIn(text).map(({ number, line }) => `${name}:${number}: ${line.trim()}`));
	assert.deepEqual(found, []);
});

test("planted control: a source line with a vendor host is caught", () => {
	const planted = ["const a = 1;", "const url = \"https://" + "cube-sandbox.fl" + "y.dev/zone\";"].join("\n");
	assert.equal(vendorLinesIn(planted).length, 1);
	assert.equal(vendorLinesIn("// a deploy only swaps this host").length, 0);
});

// The page's session node dies and stays down for DOWN_MS while discovery says `whileDown`; then discovery
// names an owner that answers. The page must ask again at least every RETRY_DEADLINE_MS the whole time,
// and be up on the owner within RETRY_DEADLINE_MS of discovery naming it. Attempts fail at once here, as
// at a closed loopback port. Discovery is https here, as in production, so only the retry is under test.
async function followOwner({ route, whileDown }) {
	const { Status } = await import("./transport.mjs");
	await inLab(async ({ lab, openPage, runFor }) => {
		const [first, second] = lab.nodes;
		lab.lease(ZONE, first);
		const page = await openPage(route
			? { url: first.sessionUrl, discoveryUrl: `${lab.front}/cert-hash`, route: true }
			: { url: first.sessionUrl, discoveryUrl: `${first.discoveryOrigin}/cert-hash`, route: false });
		assert.equal(page.status, Status.up, "the page never came up on its first node");
		lab.kill(first);
		const handshakesBefore = lab.handshakes.length;
		const newOwner = whileDown({ lab, first, second });
		await runFor(DOWN_MS);
		const attemptTimes = lab.handshakes.slice(handshakesBefore).map((handshake) => handshake.atMs);
		assert.ok(attemptTimes.length >= 6, `only ${attemptTimes.length} attempts in ${DOWN_MS} ms down`);
		const longestGapMs = Math.max(...attemptTimes.slice(1).map((atMs, index) => atMs - attemptTimes[index]));
		newOwner();
		const tookMs = await runFor(RETRY_DEADLINE_MS * 2, () => page.status === Status.up);
		assert.ok(tookMs <= RETRY_DEADLINE_MS, `the page was still down ${RETRY_DEADLINE_MS} ms after discovery named the `
			+ `owner; while down it waited up to ${longestGapMs} ms between attempts`);
		assert.ok(longestGapMs <= RETRY_DEADLINE_MS, `the page waited ${longestGapMs} ms between attempts while down`);
	}, { scheme: "https" });
}

test("after the owner dies, the page is on the new owner within a retry of discovery naming it", async () => {
	await followOwner({ route: true, whileDown: ({ lab, second }) => () => lab.lease(ZONE, second) });
});

test("the same while discovery names no owner before the lease moves", async () => {
	await followOwner({
		route: true,
		whileDown: ({ lab, second }) => { lab.lease(ZONE, null); return () => lab.lease(ZONE, second); },
	});
});

test("a page pinned to one node (route=0) is back within a retry of the node's return", async () => {
	await followOwner({ route: false, whileDown: ({ lab, first }) => () => lab.revive(first) });
});

await run();

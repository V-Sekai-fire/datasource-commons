// Gates for the holder mark: every held cube shows who holds it, by label and by color. The color depends on
// the player id alone, so every page, in any scheme, shows one player in one color.
// Run: node net/holder-mark-gate.mjs

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { suite } from "./check.mjs";
import { Class, decode, encode } from "./entity-packet.mjs";
import { FeedView } from "./feed-view.mjs";
import { SandboxState } from "./reconcile.mjs";

const { test, run } = suite("holder mark gate");

const ZONE = 7777, OTHER_ZONE = 7778;
const PLAYER = 0x2f5a11, OTHER_PLAYER = 0xc0ffee, THIRD_PLAYER = 0x00beef;
const holderMark = () => import("./holder-mark.mjs");
let pagesLoaded = 0;
const pageSource = () => readFileSync(new URL("../index.html", import.meta.url), "utf8");
const playerIds = (count) => Array.from({ length: count }, (_, index) => (Math.imul(index + 1, 2654435761) >>> 8) & 0xffffff);

// One page as index.html wires it: its player, the feed it draws from, and the cubes in its hand (`mine`).
// Each page loads its own copy of the module, as each tab does.
async function pageOf(player, { marksOf } = {}) {
	const { holderMarks } = await import(`./holder-mark.mjs?page=${++pagesLoaded}`);
	const feedView = new FeedView({ tickMs: 1000 / 64, deltaFailTicks: 6 });
	const localHolds = new Set();
	const cubes = new Map();
	const view = { player, localHolds, feed: feedView.feed };
	let tick = 0n;
	return {
		view,
		cubes,
		frame(zone, gid, holder) {
			tick++;
			const packet = decode(encode({ gid, posUm: [0n, 600000n, 0n], vel: [0, 0, 0], accel: [0, 0, 0], hlc: tick,
				classOwner: (Class.prop << 24) | holder, subIndex: zone, rot: [0, 0, 0], tick }));
			const cubeKey = SandboxState.key(zone, gid);
			assert.ok(feedView.receive(packet, Number(tick) * 16, localHolds.has(cubeKey)), "a fresh frame was taken as stale");
			cubes.set(cubeKey, { zone, gid, cubeKey });
		},
		grab(zone, gid) { localHolds.add(SandboxState.key(zone, gid)); },
		release(zone, gid) { localHolds.delete(SandboxState.key(zone, gid)); },
		marks: () => (marksOf ?? holderMarks)(cubes.values(), view),
	};
}

// Two pages, each holding a cube itself, meet the same players in opposite orders: the players they color differently.
async function playersColoredDifferently(colorerForPage) {
	const players = playerIds(40);
	const colorsOnPage = async (own) => {
		const page = await pageOf(players[own]);
		const colorOf = colorerForPage();
		const colors = new Map();
		const look = () => { for (const mark of page.marks().values()) if (!colors.has(mark.holderId)) colors.set(mark.holderId, colorOf(mark)); };
		page.frame(ZONE, own + 1, 0);
		page.grab(ZONE, own + 1);
		look();
		const others = players.map((_, index) => index).filter((index) => index !== own);
		for (const index of own === 0 ? others : others.reverse()) { page.frame(ZONE, index + 1, players[index]); look(); }
		return colors;
	};
	const [first, second] = [await colorsOnPage(0), await colorsOnPage(1)];
	return players.filter((player) => !first.has(player) || first.get(player) !== second.get(player));
}

// A hold, its RELEASE, a grab, a TAKE, then a hold that lapsed after its tab closed, which netphysd lets go of.
async function holdersShownThroughFeed(marksOf) {
	const page = await pageOf(PLAYER, { marksOf });
	const steps = [];
	const frames = (holder, count) => {
		for (let index = 0; index < count; index++) page.frame(ZONE, 5, holder);
		steps.push(page.marks().get(SandboxState.key(ZONE, 5))?.holderId ?? 0);
	};
	frames(0, 3);
	frames(OTHER_PLAYER, 5);
	frames(0, 3);
	frames(OTHER_PLAYER, 2);
	frames(THIRD_PLAYER, 4);
	frames(0, 3);
	return steps;
}

// Grab, GRAB commits, let go, RELEASE commits; then a grab of another player's cube, until the DENIED lets it go.
async function holdersShownThroughHand(marksOf) {
	const page = await pageOf(PLAYER, { marksOf });
	const steps = [];
	const look = (gid) => steps.push(page.marks().get(SandboxState.key(ZONE, gid))?.holderId ?? 0);
	page.frame(ZONE, 3, 0);
	page.grab(ZONE, 3); look(3);
	page.frame(ZONE, 3, PLAYER); look(3);
	page.release(ZONE, 3);
	page.frame(ZONE, 3, PLAYER); look(3);
	page.frame(ZONE, 3, 0); look(3);
	page.frame(ZONE, 4, OTHER_PLAYER);
	page.grab(ZONE, 4); look(4);
	page.release(ZONE, 4); look(4);
	return steps;
}

function tokenBlock(css, selector) {
	const open = css.indexOf("{", css.indexOf(selector));
	const body = css.slice(open + 1, css.indexOf("}", open));
	return [...body.matchAll(/(--[a-z0-9-]+):\s*([^;]+);(?:\s*\/\*\s*oklab\(([^)]*)\)\s*\*\/)?/g)]
		.map(([, token, value, oklab]) => [token, { value: value.trim(), oklab: oklab?.trim().split(/\s+/).map(Number) }]);
}
function schemes() {
	const css = readFileSync(new URL("../tokens.css", import.meta.url), "utf8");
	const paperAndInk = tokenBlock(css, ":root {");
	const scheme = (selector) => new Map([...paperAndInk, ...tokenBlock(css, selector)]);
	return { "paper-and-ink": new Map(paperAndInk), observatory: scheme(':root[data-theme="observatory"]'), blueprint: scheme(':root[data-theme="blueprint"]') };
}
function rgbaOf(value) {
	const hex = /^#([0-9a-f]{6})$/i.exec(value ?? "");
	if (hex) return [16, 8, 0].map((shift) => (parseInt(hex[1], 16) >> shift) & 255).concat(1);
	const rgb = /^rgb\((\d+) (\d+) (\d+) \/ ([\d.]+)\)$/.exec(value ?? "");
	if (rgb) return rgb.slice(1).map(Number);
	throw new Error(`not a color: ${value}`);
}
const over = (top, ground) => [0, 1, 2].map((channel) => top[channel] * top[3] + ground[channel] * (1 - top[3])).concat(1);
const linear = (channel) => (channel / 255 <= 0.04045 ? channel / 255 / 12.92 : ((channel / 255 + 0.055) / 1.055) ** 2.4);
const luminance = ([red, green, blue]) => 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue);
const contrast = (first, second) => {
	const [lighter, darker] = [luminance(first), luminance(second)].sort((a, b) => b - a);
	return (lighter + 0.05) / (darker + 0.05);
};
const cardOf = (tokens) => over(rgbaOf(tokens.get("--color-card")?.value), rgbaOf(tokens.get("--color-paper")?.value));
const bodyTokens = (tokens) => [...tokens.keys()].filter((token) => token.startsWith("--part-mask-"));

// The holder colors that some scheme lacks or gives another value, so pages on two schemes would disagree.
const colorsNotSharedBySchemes = (colorTokens) => colorTokens.filter((token) => {
	const values = Object.values(schemes()).map((tokens) => tokens.get(token)?.value);
	return !/^#[0-9a-f]{6}$/i.test(values[0] ?? "") || new Set(values).size !== 1;
});

// What keeps a holder color from reading: under WCAG's 3:1 for a mark on the tag's card in some scheme, or
// within 0.05 in OKLab of a cube body's color, the house's floor for two colors to differ.
function illegibleColors(colorTokens) {
	const failures = [];
	for (const [scheme, tokens] of Object.entries(schemes())) {
		for (const token of colorTokens) {
			const ratio = contrast(rgbaOf(tokens.get(token)?.value), cardOf(tokens));
			if (ratio < 3) failures.push(`${token} on the ${scheme} card is ${ratio.toFixed(2)}:1`);
			for (const body of bodyTokens(tokens)) {
				const [first, second] = [tokens.get(token).oklab, tokens.get(body).oklab];
				if (Math.hypot(...first.map((axis, index) => axis - second[index])) < 0.05) failures.push(`${token} is ${body} in ${scheme}`);
			}
		}
	}
	return failures;
}

const styleOf = (page) => /<style>([^]*?)<\/style>/.exec(page)?.[1] ?? "";
const ruleOf = (style, selector) => new RegExp(`(?:^|[\\n}])\\s*${selector.replace(/[.#]/g, "\\$&")}\\s*\\{([^}]*)\\}`).exec(style)?.[1];
const rulesTakingPointerEvents = (style) =>
	["#holder-tags", ".holder-tag"].filter((selector) => !/pointer-events:\s*none/.test(ruleOf(style, selector) ?? ""));
const scriptSources = (page) => [...page.matchAll(/<script\b[^>]*\bsrc="([^"]*)"/g)].map((match) => match[1]);

test("a holder is \"you\" on its own page, and elsewhere the hex id that the status line shows", async () => {
	const { holderLabel, playerHex } = await holderMark();
	assert.equal(holderLabel(PLAYER, PLAYER), "you");
	assert.equal(holderLabel(OTHER_PLAYER, PLAYER), "c0ffee");
	assert.equal(holderLabel(THIRD_PLAYER, PLAYER), "beef");
	assert.equal(playerHex(THIRD_PLAYER), THIRD_PLAYER.toString(16));
	const page = pageSource();
	assert.match(page, / you \$\{playerHex\(PLAYER\)\}/, "the status line must write the id with the tags' playerHex");
	assert.doesNotMatch(page, /PLAYER\.toString\(16\)/);
});

test("two pages show the same color for the same player, whatever order they meet the players in", async () => {
	const { holderColorToken } = await holderMark();
	assert.deepEqual(await playersColoredDifferently(() => (mark) => mark.colorToken), []);
	const page = await pageOf(PLAYER);
	page.frame(ZONE, 1, OTHER_PLAYER);
	page.frame(ZONE, 2, 0);
	page.grab(ZONE, 2);
	for (const mark of page.marks().values()) assert.equal(mark.colorToken, holderColorToken(mark.holderId));
});

test("planted control: a color picked by arrival order or by Math.random fails the two pages", async () => {
	const { HOLDER_COLOR_TOKENS } = await holderMark();
	const byArrival = () => { let next = 0; return () => HOLDER_COLOR_TOKENS[next++ % HOLDER_COLOR_TOKENS.length]; };
	const byChance = () => () => HOLDER_COLOR_TOKENS[Math.floor(Math.random() * HOLDER_COLOR_TOKENS.length)];
	assert.ok((await playersColoredDifferently(byArrival)).length > 0, "an arrival-order color passed");
	assert.ok((await playersColoredDifferently(byChance)).length > 0, "a Math.random color passed");
});

test("players spread over every holder color, none taking more than twice another's share", async () => {
	const { HOLDER_COLOR_TOKENS, holderColorToken } = await holderMark();
	const unevenSpread = (colorOf) => {
		const counts = HOLDER_COLOR_TOKENS.map((token) => playerIds(900).filter((player) => colorOf(player) === token).length);
		return Math.min(...counts) === 0 || Math.max(...counts) > 2 * Math.min(...counts);
	};
	assert.equal(unevenSpread(holderColorToken), false);
	assert.equal(unevenSpread(() => HOLDER_COLOR_TOKENS[0]), true, "planted control: one color for every player passed");
});

test("a mark shows while frames name a holder, and goes when they return to owner 0", async () => {
	assert.deepEqual(await holdersShownThroughFeed(), [0, OTHER_PLAYER, 0, OTHER_PLAYER, THIRD_PLAYER, 0]);
});

test("planted control: a mark that stays after the frames return to owner 0 fails", async () => {
	const { holderMarks } = await holderMark();
	const kept = new Map();
	const sticky = (cubes, view) => { for (const [cubeKey, mark] of holderMarks(cubes, view)) kept.set(cubeKey, mark); return new Map(kept); };
	assert.notDeepEqual(await holdersShownThroughFeed(sticky), [0, OTHER_PLAYER, 0, OTHER_PLAYER, THIRD_PLAYER, 0]);
});

test("this page's own hold is marked from the hand: before a frame names it, and not after the hand lets go", async () => {
	assert.deepEqual(await holdersShownThroughHand(), [PLAYER, PLAYER, 0, 0, PLAYER, OTHER_PLAYER]);
});

test("planted control: a mark drawn from the feed alone fails the hand", async () => {
	const fromFeedAlone = (cubes, view) => new Map([...cubes].flatMap((cube) => {
		const holderId = view.feed.get(cube.zone, cube.gid)?.ownerId ?? 0;
		return holderId === 0 ? [] : [[cube.cubeKey, { holderId }]];
	}));
	assert.notDeepEqual(await holdersShownThroughHand(fromFeedAlone), [PLAYER, PLAYER, 0, 0, PLAYER, OTHER_PLAYER]);
});

test("marks are keyed by island and gid, and holderOf, which get_space reports, names the same holders", async () => {
	const { holderOf } = await holderMark();
	const page = await pageOf(PLAYER);
	page.frame(ZONE, 4, OTHER_PLAYER);
	page.frame(OTHER_ZONE, 4, 0);
	page.frame(OTHER_ZONE, 6, THIRD_PLAYER);
	page.frame(OTHER_ZONE, 7, 0);
	page.grab(OTHER_ZONE, 7);
	const marks = page.marks();
	assert.deepEqual([...marks].map(([cubeKey, mark]) => [cubeKey, mark.holderId, mark.label]), [
		[SandboxState.key(ZONE, 4), OTHER_PLAYER, "c0ffee"],
		[SandboxState.key(OTHER_ZONE, 6), THIRD_PLAYER, "beef"],
		[SandboxState.key(OTHER_ZONE, 7), PLAYER, "you"],
	]);
	for (const cube of page.cubes.values()) assert.equal(holderOf(cube, page.view), marks.get(cube.cubeKey)?.holderId ?? 0, cube.cubeKey);
});

test("each holder color is a house token with one value in every scheme, so pages on two schemes agree", async () => {
	const { HOLDER_COLOR_TOKENS } = await holderMark();
	assert.equal(new Set(HOLDER_COLOR_TOKENS).size, HOLDER_COLOR_TOKENS.length);
	assert.deepEqual(colorsNotSharedBySchemes(HOLDER_COLOR_TOKENS), []);
	assert.deepEqual(colorsNotSharedBySchemes(["--color-good", "--color-warn", "--color-bad", "--color-note", "--measure-none"]),
		["--color-good", "--color-warn", "--color-bad", "--color-note", "--measure-none"], "planted control: per-scheme colors passed");
});

test("each holder color reads on the tag's card in every scheme and is no cube body's color; the tag's word is ink", async () => {
	const { HOLDER_COLOR_TOKENS } = await holderMark();
	assert.deepEqual(illegibleColors(HOLDER_COLOR_TOKENS), []);
	for (const [scheme, tokens] of Object.entries(schemes())) {
		const ink = over(rgbaOf(tokens.get("--color-ink").value), cardOf(tokens));
		assert.ok(contrast(ink, cardOf(tokens)) >= 4.5, `ink on the ${scheme} card`);
	}
	const tag = ruleOf(styleOf(pageSource()), ".holder-tag") ?? "";
	for (const declaration of [/color: var\(--color-ink\)/, /background: var\(--color-card\)/, /border: [^;]*var\(--holder-color\)/]) assert.match(tag, declaration);
});

test("planted control: the cube bodies' part-mask colors fail as holder colors", () => {
	const bodies = bodyTokens(schemes()["paper-and-ink"]);
	const failures = illegibleColors(bodies);
	assert.ok(failures.some((failure) => failure.includes("paper-and-ink card")), "a part-mask color read on the paper-and-ink card");
	assert.ok(bodies.every((token) => failures.includes(`${token} is ${token} in paper-and-ink`)));
});

test("the tags ride over the canvas and take no pointer events, so the mouse still grabs through Babylon's pick", () => {
	const page = pageSource();
	assert.match(page, /<div id="holder-tags"><\/div>/);
	assert.deepEqual(rulesTakingPointerEvents(styleOf(page)), []);
	const planted = styleOf(page).replace(/(#holder-tags\s*\{[^}]*?)pointer-events:\s*none;?/, "$1");
	assert.deepEqual(rulesTakingPointerEvents(planted), ["#holder-tags"], "planted control: an overlay that takes the pointer passed");
});

test("the page loads no new library: Babylon's core build is its only script", () => {
	const page = pageSource();
	assert.equal(scriptSources(page).length, 1);
	assert.match(scriptSources(page)[0], /\/babylonjs@[\d.]+\/babylon\.js$/);
	for (const [, module] of page.matchAll(/\bfrom "([^"]+)"/g)) assert.match(module, /^\.\/net\/[a-z_-]+\.mjs$/);
	const planted = page.replace("</head>", '<script src="https://cdn.jsdelivr.net/npm/babylonjs-gui@7.54.3/babylon.gui.js"></script></head>');
	assert.equal(scriptSources(planted).length, 2, "planted control: a second script went unseen");
});

test("the page draws the marks and answers get_space from one hold rule, and keeps heldBy as it was", () => {
	const page = pageSource();
	assert.match(page, /import \{ holderMarks, holderOf, playerHex \} from "\.\/net\/holder-mark\.mjs";/);
	assert.match(page, /const holdView = \{ player: PLAYER, localHolds: mine, feed: feedView\.feed \};/);
	assert.match(page, /holderMarks\(\[\.\.\.cubes\.values\(\)\]\.map\(\(box\) => box\.metadata\), holdView\)/);
	assert.match(page, /heldBy: \{ me: "you", remote: "other" \}\[box\.metadata\.held\] \?\? null,\n\s*holderId: holderOf\(box\.metadata, holdView\) \|\| null,/);
});

await run();

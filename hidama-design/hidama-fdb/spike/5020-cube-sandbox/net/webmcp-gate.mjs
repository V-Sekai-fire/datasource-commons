// Gate for the WebMCP tools (net/webmcp.mjs). A fake modelContext records registrations and a fake
// facade stands in for the page, so this runs offline under node. Every test runs; the process exits
// non-zero if any failed.
// Run: node net/webmcp-gate.mjs

import assert from "node:assert/strict";
import { registerWebMcpTools } from "./webmcp.mjs";

const failures = [];
async function test(name, body) {
	try { await body(); console.log("  ok:", name); }
	catch (e) { failures.push(name); console.log("  FAIL:", name, "\n       ", String(e.message).split("\n")[0]); }
}

function fakeModelContext() {
	const registrations = [];
	return {
		registrations,
		registerTool(tool, options) { registrations.push({ tool, options }); },
		toolNamed(name) { return registrations.find((entry) => entry.tool.name === name)?.tool; },
	};
}

function fakeFacade() {
	const calls = [];
	return {
		calls,
		status: () => ({ authorityOnline: true, gatewayUrl: "https://example.test/zone", zone: 7777, playerId: 42 }),
		cubes: () => [
			{ index: 0, gid: 1, positionMetres: [0.1, 0.6, -0.2], heldBy: null },
			{ index: 1, gid: 2, positionMetres: [0.3, 0.8, 0.4], heldBy: "you" },
		],
		grab: async (index) => { calls.push(["grab", index]); return "COMMITTED"; },
		pushHeld: async (index, velocity) => { calls.push(["pushHeld", index, velocity]); },
		release: (index) => { calls.push(["release", index]); },
		reset: () => { calls.push(["reset"]); return true; },
	};
}

const textOf = (result) => result.content[0].text;

await test("registers the five tools with strict schemas", () => {
	const modelContext = fakeModelContext();
	registerWebMcpTools(modelContext, fakeFacade());
	assert.deepEqual(modelContext.registrations.map((entry) => entry.tool.name).sort(),
		["get_space", "grab_cube", "release_cube", "reset_world", "throw_cube"]);
	for (const { tool } of modelContext.registrations) {
		assert.equal(tool.inputSchema.type, "object", tool.name);
		assert.equal(tool.inputSchema.additionalProperties, false, tool.name);
		assert.equal(typeof tool.description, "string", tool.name);
		assert.equal(typeof tool.execute, "function", tool.name);
	}
	assert.deepEqual(modelContext.toolNamed("grab_cube").inputSchema.required, ["cube"]);
	assert.deepEqual(modelContext.toolNamed("throw_cube").inputSchema.required.sort(), ["cube", "velocity"]);
	const velocity = modelContext.toolNamed("throw_cube").inputSchema.properties.velocity;
	assert.equal(velocity.minItems, 3);
	assert.equal(velocity.maxItems, 3);
});

await test("annotations: get_space is read-only, reset_world is destructive", () => {
	const modelContext = fakeModelContext();
	registerWebMcpTools(modelContext, fakeFacade());
	assert.equal(modelContext.toolNamed("get_space").annotations.readOnlyHint, true);
	assert.equal(modelContext.toolNamed("reset_world").annotations.destructiveHint, true);
});

await test("get_space returns the facade's status and cubes", async () => {
	const modelContext = fakeModelContext();
	registerWebMcpTools(modelContext, fakeFacade());
	const result = await modelContext.toolNamed("get_space").execute({});
	assert.notEqual(result.isError, true);
	const space = JSON.parse(textOf(result));
	assert.equal(space.authorityOnline, true);
	assert.equal(space.gatewayUrl, "https://example.test/zone");
	assert.equal(space.zone, 7777);
	assert.equal(space.playerId, 42);
	assert.deepEqual(space.cubes, fakeFacade().cubes());
});

await test("reset_world calls the facade's reset exactly once", async () => {
	const modelContext = fakeModelContext();
	const facade = fakeFacade();
	registerWebMcpTools(modelContext, facade);
	const result = await modelContext.toolNamed("reset_world").execute({});
	assert.notEqual(result.isError, true);
	assert.deepEqual(facade.calls, [["reset"]]);
});

await test("grab_cube grabs and reports the outcome", async () => {
	const modelContext = fakeModelContext();
	const facade = fakeFacade();
	registerWebMcpTools(modelContext, facade);
	const result = await modelContext.toolNamed("grab_cube").execute({ cube: 1 });
	assert.notEqual(result.isError, true);
	assert.match(textOf(result), /COMMITTED/);
	assert.deepEqual(facade.calls, [["grab", 1]]);
});

await test("throw_cube grabs, pushes along the velocity, then releases", async () => {
	const modelContext = fakeModelContext();
	const facade = fakeFacade();
	registerWebMcpTools(modelContext, facade);
	const result = await modelContext.toolNamed("throw_cube").execute({ cube: 0, velocity: [1, 2, -3] });
	assert.notEqual(result.isError, true);
	assert.deepEqual(facade.calls[0], ["grab", 0]);
	assert.deepEqual(facade.calls.at(-1), ["release", 0]);
	const pushes = facade.calls.filter((call) => call[0] === "pushHeld");
	assert.ok(pushes.length > 0);
	for (const push of pushes) assert.deepEqual(push, ["pushHeld", 0, [1, 2, -3]]);
});

await test("throw_cube does not push or release when the grab is denied", async () => {
	const modelContext = fakeModelContext();
	const facade = fakeFacade();
	facade.grab = async (index) => { facade.calls.push(["grab", index]); return "DENIED"; };
	registerWebMcpTools(modelContext, facade);
	const result = await modelContext.toolNamed("throw_cube").execute({ cube: 0, velocity: [1, 0, 0] });
	assert.equal(result.isError, true);
	assert.deepEqual(facade.calls, [["grab", 0]]);
});

await test("release_cube releases the cube", async () => {
	const modelContext = fakeModelContext();
	const facade = fakeFacade();
	registerWebMcpTools(modelContext, facade);
	const result = await modelContext.toolNamed("release_cube").execute({ cube: 1 });
	assert.notEqual(result.isError, true);
	assert.deepEqual(facade.calls, [["release", 1]]);
});

await test("an unknown cube index gives an error result and touches nothing", async () => {
	const modelContext = fakeModelContext();
	const facade = fakeFacade();
	registerWebMcpTools(modelContext, facade);
	for (const name of ["grab_cube", "release_cube", "throw_cube"]) {
		for (const cube of [2, -1, 1.5, "0", null, undefined]) {
			const result = await modelContext.toolNamed(name).execute({ cube, velocity: [0, 0, 0] });
			assert.equal(result.isError, true, `${name} cube=${String(cube)}`);
		}
	}
	assert.deepEqual(facade.calls, []);
});

await test("throw_cube rejects a malformed velocity with an error result", async () => {
	const modelContext = fakeModelContext();
	const facade = fakeFacade();
	registerWebMcpTools(modelContext, facade);
	for (const velocity of [undefined, [1, 2], [1, 2, 3, 4], [1, "2", 3], [1, 2, NaN], "fast"]) {
		const result = await modelContext.toolNamed("throw_cube").execute({ cube: 0, velocity });
		assert.equal(result.isError, true, JSON.stringify(velocity));
	}
	assert.deepEqual(facade.calls, []);
});

// Planted control: a browser without WebMCP must be left alone.
await test("control: without a modelContext registration is a no-op and throws nothing", () => {
	for (const missing of [undefined, null]) registerWebMcpTools(missing, fakeFacade());
});

if (failures.length) { console.log(`\n${failures.length} failed`); process.exit(1); }
console.log("\nall webmcp gates passed");

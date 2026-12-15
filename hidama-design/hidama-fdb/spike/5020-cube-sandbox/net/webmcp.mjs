// WebMCP tools for the cube sandbox page. The page, not a server, is the tool provider: an agent in the
// browser reads the space and acts in it as this tab's player. The authority is untouched.
//
// `registerWebMcpTools(modelContext, facade)` registers every tool and returns the AbortController that
// unregisters them (the spec removes a tool by aborting the signal it was registered with). With no
// modelContext (a browser without WebMCP) it does nothing.
//
// The facade is the page's side of the contract, so this module holds no rendering or wire code:
//   status()                   -> { authorityOnline, gatewayUrl, zone, islands, playerId, islandAuthority, freezeMeter }
//   cubes()                    -> [{ index, gid, positionMetres: [x, y, z], heldBy: "you" | "other" | null, holderId }]
//   grab(index)                -> Promise<what the page decided> ("COMMITTED", "DENIED", "NO_REPLY", ...)
//   pushHeld(index, velocity)  -> Promise, moves the held cube one tick along velocity (m/s)
//   release(index)             -> void
//   reset()                    -> boolean, whether RESET was sent

// Twelve 64 Hz ticks, about 190 ms of pushing, is what a quick mouse flick gives the drag-throw UI.
const THROW_PUSH_TICKS = 12;

const textResult = (value) => ({ content: [{ type: "text", text: typeof value === "string" ? value : JSON.stringify(value) }] });
// A failure the agent can read and recover from; tools never throw.
const errorResult = (message) => ({ ...textResult(message), isError: true });

const cubeSchema = { type: "integer", minimum: 0, description: "Cube index, as listed by get_space." };
const velocitySchema = {
	type: "array", items: { type: "number" }, minItems: 3, maxItems: 3,
	description: "Throw velocity [x, y, z] in metres per second; Y is up, -Z is forward.",
};
const objectSchema = (properties, required) => ({ type: "object", properties, required, additionalProperties: false });

function knownCube(facade, cube) {
	return Number.isInteger(cube) && facade.cubes().some((entry) => entry.index === cube);
}

const validVelocity = (velocity) =>
	Array.isArray(velocity) && velocity.length === 3 && velocity.every((axis) => typeof axis === "number" && Number.isFinite(axis));

// The shared front of every cube tool: a bad cube is an error result, never a throw.
function cubeTool(facade, body) {
	return async (input) => {
		const cube = input?.cube;
		if (!knownCube(facade, cube)) return errorResult(`Unknown cube ${JSON.stringify(cube)}; call get_space for the valid indices.`);
		return body(cube, input);
	};
}

function describeOutcome(cube, outcome) {
	switch (outcome) {
		case "COMMITTED": return textResult(`Grabbed cube ${cube}: COMMITTED.`);
		default: return errorResult(`Grab of cube ${cube} not committed: ${outcome}.`);
	}
}

export function registerWebMcpTools(modelContext, facade) {
	const controller = new AbortController();
	if (!modelContext) return controller;

	const tools = [
		{
			name: "get_space",
			description: "Read the space: connection status, zone, this page's player id, every cube drawn "
				+ "(index, gid, position in metres in the Godot frame, whether it is held by you, by another player, or free, "
				+ "and the holder's player id, or null), "
				+ "and per island: the node it trusts, that node's epoch, whether the node has gone quiet (an authority gap), "
				+ "and the feed's corrections (how many, how many snapped over the ghost bound, how many clock resets, and the largest against its bound).",
			inputSchema: objectSchema({}, []),
			annotations: { readOnlyHint: true },
			execute: async () => textResult({ ...facade.status(), cubes: facade.cubes() }),
		},
		{
			name: "grab_cube",
			description: "Grab a cube as this page's player. Reports what the page decided: COMMITTED, or why it let "
				+ "the grab go (the authority's outcome, or NO_REPLY).",
			inputSchema: objectSchema({ cube: cubeSchema }, ["cube"]),
			execute: cubeTool(facade, async (cube) => describeOutcome(cube, await facade.grab(cube))),
		},
		{
			name: "throw_cube",
			description: "Throw a cube like the drag-throw UI: grab it, push it along the velocity, then release it.",
			inputSchema: objectSchema({ cube: cubeSchema, velocity: velocitySchema }, ["cube", "velocity"]),
			execute: cubeTool(facade, async (cube, input) => {
				if (!validVelocity(input.velocity)) return errorResult("velocity must be three finite numbers [x, y, z] in m/s.");
				const outcome = await facade.grab(cube);
				if (outcome !== "COMMITTED") return describeOutcome(cube, outcome);
				for (let tick = 0; tick < THROW_PUSH_TICKS; tick++) await facade.pushHeld(cube, input.velocity);
				facade.release(cube);
				return textResult(`Threw cube ${cube} at [${input.velocity.join(", ")}] m/s.`);
			}),
		},
		{
			name: "release_cube",
			description: "Let go of a cube this page holds.",
			inputSchema: objectSchema({ cube: cubeSchema }, ["cube"]),
			execute: cubeTool(facade, async (cube) => {
				facade.release(cube);
				return textResult(`Released cube ${cube}.`);
			}),
		},
		{
			name: "reset_world",
			description: "Re-initialise the world for EVERY player, like the Reset positions button. Destructive: all cubes return to their start layout.",
			inputSchema: objectSchema({}, []),
			annotations: { destructiveHint: true },
			execute: async () => facade.reset()
				? textResult("RESET sent to the authority.")
				: errorResult("RESET not sent: the authority is unreachable."),
		},
	];

	for (const tool of tools) {
		// The spec's registerTool returns a promise that rejects (NotAllowedError) when a Permissions-Policy blocks tools.
		try { modelContext.registerTool(tool, { signal: controller.signal })?.catch?.((e) => console.warn("WebMCP tool refused:", tool.name, e.message)); }
		catch (e) { console.warn("WebMCP tool refused:", tool.name, e.message); }
	}
	return controller;
}

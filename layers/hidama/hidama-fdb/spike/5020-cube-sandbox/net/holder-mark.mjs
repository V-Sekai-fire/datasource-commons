// Who holds which cube. A player's color comes from its id alone, so every page shows it in one color; the
// house's measure-kind colors have one value in every scheme and keep clear of the cube bodies' colors.

export const HOLDER_COLOR_TOKENS = Object.freeze([
	"--measure-circumference", "--measure-surface-distance", "--measure-axis-extent",
	"--measure-euclidean-distance", "--measure-edge-loop-length", "--measure-height-marker",
	"--measure-landmark-position", "--measure-angle", "--measure-difference",
]);

export const playerHex = (playerId) => (playerId >>> 0).toString(16);

export const holderLabel = (holderId, player) => (holderId === player ? "you" : playerHex(holderId));

export const holderColorToken = (holderId) => HOLDER_COLOR_TOKENS[(holderId >>> 0) % HOLDER_COLOR_TOKENS.length];

// The hand decides this page's own holds: a grab reaches the feed only once it commits, and frames still name
// the page until its RELEASE commits.
export function holderOf(cube, { player, localHolds, feed }) {
	if (localHolds.has(cube.cubeKey)) return player;
	const feedHolder = feed.get(cube.zone, cube.gid)?.ownerId ?? 0;
	return feedHolder === player ? 0 : feedHolder;
}

export function holderMarks(cubes, view) {
	const marks = new Map();
	for (const cube of cubes) {
		const holderId = holderOf(cube, view);
		if (holderId !== 0) marks.set(cube.cubeKey, { holderId, label: holderLabel(holderId, view.player), colorToken: holderColorToken(holderId) });
	}
	return marks;
}

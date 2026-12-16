// Writes the cone occlusion table of the capsule shadows: the share of a cone that a sphere covers, for
// the cone half-angles in CONE_HALF_ANGLES_DEGREES, one slice each. A fixed midpoint quadrature over the
// cone, so the same code always writes the same bytes.
//
// Within a slice, a column is the sphere's angular radius, column / (WIDTH - 1) = sqrt(radius / (pi/2)),
// which spends more columns on small spheres. A row is a place across the band where the cone's edge
// crosses the sphere: row / (HEIGHT - 1) = (angle - start) / (end - start), with start = |radius - cone|
// and end = radius + cone. Before the band the share is the row-0 value; after it the share is 0.
//
// Run: node net/cone-occlusion-table-generator.mjs > net/cone-occlusion-table.mjs

export const CONE_HALF_ANGLES_DEGREES = [1, 2, 4, 8, 16];
export const WIDTH = 64;
export const HEIGHT = 32;
const RINGS = 48;
const SPOKES = 96;

export const sphereRadiusOfColumn = (column) => (Math.PI / 2) * (column / (WIDTH - 1)) ** 2;
export const bandOf = (cone, radius) => ({ start: Math.abs(radius - cone), end: radius + cone });

// The share of the cone around +Z that a sphere covers, angle away from the axis, radius across.
export function coveredShare(cone, radius, angle) {
	const sphere = { x: Math.sin(angle), y: 0, z: Math.cos(angle) }, inside = Math.cos(radius);
	const lowest = Math.cos(cone);
	let covered = 0;
	for (let ring = 0; ring < RINGS; ring++) {
		// Equal steps of the cosine are equal solid angles.
		const height = lowest + ((ring + 0.5) / RINGS) * (1 - lowest), across = Math.sqrt(1 - height * height);
		for (let spoke = 0; spoke < SPOKES; spoke++) {
			const turn = ((spoke + 0.5) / SPOKES) * 2 * Math.PI;
			if (across * Math.cos(turn) * sphere.x + height * sphere.z >= inside) covered++;
		}
	}
	return covered / (RINGS * SPOKES);
}

export function coneOcclusionTable() {
	const bytes = new Uint8Array(WIDTH * HEIGHT * CONE_HALF_ANGLES_DEGREES.length);
	CONE_HALF_ANGLES_DEGREES.forEach((degrees, slice) => {
		const cone = (degrees * Math.PI) / 180;
		for (let column = 0; column < WIDTH; column++) {
			const radius = sphereRadiusOfColumn(column), { start, end } = bandOf(cone, radius);
			for (let row = 0; row < HEIGHT; row++) {
				const angle = start + (row / (HEIGHT - 1)) * (end - start);
				// Row 0 is the inside of the band: the cone inside the sphere, or the sphere inside the cone.
				const share = row === 0 ? Math.min(1, (1 - Math.cos(radius)) / (1 - Math.cos(cone))) : row === HEIGHT - 1 ? 0 : coveredShare(cone, radius, angle);
				bytes[(slice * HEIGHT + row) * WIDTH + column] = Math.round(255 * Math.min(1, Math.max(0, share)));
			}
		}
	});
	return bytes;
}

export function tableModule(bytes) {
	return `// Written by net/cone-occlusion-table-generator.mjs. Do not edit; run the generator again.\n` +
		`export const CONE_OCCLUSION_TABLE = "${Buffer.from(bytes).toString("base64")}";\n`;
}

if (typeof process !== "undefined" && import.meta.url === `file://${process.argv[1]}`) process.stdout.write(tableModule(coneOcclusionTable()));

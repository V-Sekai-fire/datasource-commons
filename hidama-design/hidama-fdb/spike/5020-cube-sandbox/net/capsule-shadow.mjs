// Capsule shadows: every cube stands in as one tapered capsule, the capsule of Godot PR 116707 (a segment
// of mid_height between two hemispheres, top_radius at its top end and bottom_radius at its bottom end).
// A capsule with equal radii occludes as one ellipsoid, a sphere scaled along the capsule's axis; a
// tapered capsule as a row of spheres whose radii follow the taper.
//
// Each occluder darkens two terms of the light at a receiver point:
// - ambient: the share of the cosine-weighted hemisphere above the point that the sphere covers;
// - direct: the share of a cone toward the sun, of half the sun's source angle, that the sphere covers,
//   read from a table (net/cone-occlusion-table-generator.mjs).
// An ellipsoid is tested in the space where it is a sphere: the cone's direction is squashed with it, and
// its angle is kept. The visibilities of the occluders multiply.
//
// The terms are drawn into a target of a quarter of the screen's pixels, and the ground's and the cubes'
// materials read it back, scaled up with a plain bilinear filter. The screen is cut into tiles; each tile
// lists the occluders whose regions of influence meet its own pixels, and a pixel evaluates only those.
//
// The shader math is GLSL in OCCLUDER_FUNCTIONS, written in scalar floats only, so the gate runs the same
// text in node. Everything is in the frame the page draws, in metres, with up +Y.

import { quaternionToBasis } from "./rot.mjs";
import { CONE_OCCLUSION_TABLE } from "./cone-occlusion-table.mjs";
import { CONE_HALF_ANGLES_DEGREES, WIDTH as TABLE_WIDTH, HEIGHT as TABLE_HEIGHT } from "./cone-occlusion-table-generator.mjs";

export const OCCLUDER_CAP = 32; // occluders drawn per frame, the nearest to the camera
export const SUN_SOURCE_ANGLE_DEGREES = 8; // the one softness tunable; half of it must be a table slice
export const AMBIENT_LEAST_OCCLUSION = 1 / 255; // one step of an 8-bit colour: less sky shadow than this is not drawn
// The sky shadow is at most (radius / distance)^2, so it falls below the least occlusion past this many radii.
export const AMBIENT_REACH_RADII = Math.sqrt(1 / AMBIENT_LEAST_OCCLUSION);
export const SKY_MINIMUM_VISIBILITY = 0.25; // the ambient shadow is never darker than this
export const MINIMUM_MID_HEIGHT = 0.001; // as Godot: a capsule keeps a positive mid_height
export const TARGET_DIVISOR = 2; // the target is half as wide and half as high as the screen
export const TILE_PIXELS = 8; // a tile's side, in target pixels
const MOST_SPHERES_PER_CAPSULE = 4;
const FAR = 100; // metres: how far a tile reaches when the ground under it runs to the horizon

const AXES = ["x", "y", "z"];
const radians = (degrees) => (degrees * Math.PI) / 180;
const subtract = (a, b) => ({ x: a.x - b.x, y: a.y - b.y, z: a.z - b.z });
const dot = (a, b) => a.x * b.x + a.y * b.y + a.z * b.z;
const scaled = (a, factor) => ({ x: a.x * factor, y: a.y * factor, z: a.z * factor });
const lengthOf = (a) => Math.sqrt(dot(a, a));

// The capsule fitted to a box: { key, top, bottom, topRadius, bottomRadius, midHeight }, with top and
// bottom the centres of its end hemispheres. Its axis is the box's longest axis, the first on a tie, so
// it stays fixed to the box while the box turns. Its radius gives a disc the area of the box's cross
// section. A box is the same at both ends, so both radii are equal.
export function fitCapsuleToBox(box) {
	const half = box.halfExtents;
	const along = AXES.reduce((longest, axis) => (half[axis] > half[longest] ? axis : longest), "x");
	const [first, second] = AXES.filter((axis) => axis !== along);
	const radius = Math.sqrt((4 * half[first] * half[second]) / Math.PI);
	const midHeight = Math.max(2 * (half[along] - radius), MINIMUM_MID_HEIGHT);
	const basis = quaternionToBasis(box.rotation), column = AXES.indexOf(along);
	const reach = midHeight / 2, position = box.position;
	const end = (sign) => ({
		x: position.x + sign * reach * basis[0][column],
		y: position.y + sign * reach * basis[1][column],
		z: position.z + sign * reach * basis[2][column],
	});
	return { key: box.key, top: end(1), bottom: end(-1), topRadius: radius, bottomRadius: radius, midHeight };
}

// The occluders of a capsule: { key, centre, radius, axis, scale }, an ellipsoid of radius across its
// axis and radius * scale along it. A sphere has scale 1.
export function occludersOfCapsule(capsule) {
	const segment = subtract(capsule.top, capsule.bottom), length = lengthOf(segment);
	const axis = length > 0 ? scaled(segment, 1 / length) : { x: 0, y: 1, z: 0 };
	if (capsule.topRadius === capsule.bottomRadius) {
		const radius = capsule.topRadius;
		return [{ key: capsule.key, centre: { x: capsule.bottom.x + segment.x / 2, y: capsule.bottom.y + segment.y / 2, z: capsule.bottom.z + segment.z / 2 }, radius, axis, scale: (length / 2 + radius) / radius }];
	}
	const smaller = Math.min(capsule.topRadius, capsule.bottomRadius);
	const count = Math.min(MOST_SPHERES_PER_CAPSULE, Math.max(2, Math.ceil(length / smaller) + 1));
	return Array.from({ length: count }, (_, index) => {
		const share = index / (count - 1);
		return {
			key: capsule.key, axis, scale: 1,
			centre: { x: capsule.bottom.x + share * segment.x, y: capsule.bottom.y + share * segment.y, z: capsule.bottom.z + share * segment.z },
			radius: capsule.bottomRadius + share * (capsule.topRadius - capsule.bottomRadius),
		};
	});
}

// The direct cone points against the direction the sun shines.
export function capsuleShadowLighting(sunDirection, sunIntensity, skyIntensity) {
	const length = Math.hypot(sunDirection.x, sunDirection.y, sunDirection.z);
	const halfAngleDegrees = SUN_SOURCE_ANGLE_DEGREES / 2;
	return {
		direct: [-sunDirection.x / length, -sunDirection.y / length, -sunDirection.z / length, radians(halfAngleDegrees)],
		strength: [sunIntensity, skyIntensity, SKY_MINIMUM_VISIBILITY, 0],
		slice: CONE_HALF_ANGLES_DEGREES.indexOf(halfAngleDegrees),
	};
}

// Where an occluder can darken a receiver: where its sky shadow is at least the least occlusion, or where
// a cone toward the light from the receiver can meet it. Receivers are never below the ground (y = 0),
// which ends the direct shadow. In the occluder's sphere space the cone keeps its angle; back in the world
// it is at most scale times wider. Each region is given as a sphere { centre, radius }; groundAmbient and
// groundDirect hold only the region's points on the ground.
export function occluderInfluence(occluder, lighting) {
	const [x, y, z, cone] = lighting.direct, toward = { x, y, z };
	const stretch = Math.max(1, occluder.scale), bound = occluder.radius * stretch;
	// On the ground the facing is at most height / distance in sphere space, where distances are at least
	// 1 / stretch of the world's, so the sky shadow is at most height * radius^2 * stretch^3 / distance^3.
	const height = occluder.centre.y;
	const groundReach = Math.max(bound, Math.cbrt((height * occluder.radius ** 2 * stretch ** 3) / AMBIENT_LEAST_OCCLUSION));
	const worldCone = Math.min(Math.PI / 2, Math.atan(stretch * Math.tan(cone)));
	const lowestRise = toward.y * Math.cos(worldCone) - Math.sqrt(Math.max(0, 1 - toward.y * toward.y)) * Math.sin(worldCone);
	const reach = lowestRise > 0 ? Math.max(0, height + bound) / lowestRise : FAR;
	const direct = { centre: subtract(occluder.centre, scaled(toward, reach / 2)), radius: reach / 2 + bound + reach * worldCone };
	// A ground point's cone meets the bounding sphere only if the line from it toward the light passes the
	// centre within distance * sin(worldCone) + bound. That line crosses the centre's height a horizontal
	// gap from the centre of at most that over toward.y, and so does the point from where the light
	// carries the centre down to the ground.
	const sine = Math.sin(worldCone), fall = Math.abs(height) / toward.y;
	const groundDirect = toward.y > sine
		? { centre: subtract(occluder.centre, scaled(toward, height / toward.y)), radius: (fall * sine + bound) / (toward.y - sine) }
		: direct;
	return {
		ambient: { centre: occluder.centre, radius: AMBIENT_REACH_RADII * bound },
		direct,
		groundAmbient: { centre: { x: occluder.centre.x, y: 0, z: occluder.centre.z }, radius: Math.sqrt(Math.max(0, groundReach ** 2 - height * height)) },
		groundDirect,
	};
}

// The occluders the target draws this frame: those of the capsules nearest the camera, up to the cap,
// packed for the shader, with each capsule's occluders together so a cube can skip its own.
export function packOccluders(capsules, cameraPosition) {
	const ordered = capsules.map((capsule) => ({ capsule, distance: lengthOf(subtract(scaled({ x: capsule.top.x + capsule.bottom.x, y: capsule.top.y + capsule.bottom.y, z: capsule.top.z + capsule.bottom.z }, 0.5), cameraPosition)) }))
		.sort((a, b) => a.distance - b.distance);
	const occluders = [], ranges = new Map();
	for (const { capsule } of ordered) {
		const own = occludersOfCapsule(capsule);
		if (occluders.length + own.length > OCCLUDER_CAP) break;
		ranges.set(capsule.key, [occluders.length, occluders.length + own.length]);
		occluders.push(...own);
	}
	// Two texels a row: the sphere (centre, radius), then the axis and the scale along it.
	const texels = new Float32Array(8 * OCCLUDER_CAP);
	occluders.forEach((occluder, index) => texels.set([occluder.centre.x, occluder.centre.y, occluder.centre.z, occluder.radius,
		occluder.axis.x, occluder.axis.y, occluder.axis.z, occluder.scale], 8 * index));
	return { occluders, ranges, texels, count: occluders.length };
}

// The tiles of a target and the occluders each must evaluate. The view is { eye, forward, right, up,
// frustum: { left, right, bottom, top } } in world terms, the frustum's edges as slopes sx and sy; a
// pixel's ray is forward + sx * right + sy * up, so a point at view depth z along it is eye + z * ray. An
// eye's frustum may be off centre. Rows count up from the bottom, as GL draws.
// A tile has two lists: one for its ground pixels (y = 0), and one for its pixels on the receivers, boxes
// { key, position, rotation, halfExtents }. The box around the tile's ground in view space is tested
// against each occluder's ground regions; each face of a receiver that the eye sees, against the sky
// shadow on that face and the direct region of the occluders of other receivers. A list is LIST_TEXELS texels of four
// bytes: its count, then the indices of its occluders. The lists of every tile for the ground come first,
// then those for the receivers.
export const LIST_TEXELS = Math.ceil((1 + OCCLUDER_CAP) / 4);
export const GROUND_LIST = 0, RECEIVER_LIST = 1;
// The faces of a box that an eye at the given point sees: { key, centre, normal, sides: [[axis, half]],
// radius }, with radius that of the sphere around the face.
const facesSeenFrom = (eye) => (box) => {
	const basis = quaternionToBasis(box.rotation);
	const axes = AXES.map((axis, column) => [{ x: basis[0][column], y: basis[1][column], z: basis[2][column] }, box.halfExtents[axis]]);
	return axes.flatMap(([axis, half], index) => [1, -1].map((sign) => {
		const normal = scaled(axis, sign), centre = { x: box.position.x + normal.x * half, y: box.position.y + normal.y * half, z: box.position.z + normal.z * half };
		const sides = axes.filter((_, other) => other !== index);
		return { key: box.key, centre, normal, sides, radius: Math.hypot(sides[0][1], sides[1][1]) };
	})).filter((face) => dot(subtract(eye, face.centre), face.normal) > 0);
};
export function tileOccluderLists(view, targetWidth, targetHeight, receivers, occluders, lighting) {
	const tilesAcross = Math.ceil(targetWidth / TILE_PIXELS), tilesUp = Math.ceil(targetHeight / TILE_PIXELS);
	const lists = new Uint8Array(2 * 4 * LIST_TEXELS * tilesAcross * tilesUp);
	const toView = (point) => { const offset = subtract(point, view.eye); return { x: dot(offset, view.right), y: dot(offset, view.up), z: dot(offset, view.forward) }; };
	const { frustum } = view;
	const edges = (count, size, low, high) => Float64Array.from({ length: count + 1 }, (_, index) => low + ((high - low) * Math.min(size, index * TILE_PIXELS)) / size);
	const columnEdges = edges(tilesAcross, targetWidth, frustum.left, frustum.right), rowEdges = edges(tilesUp, targetHeight, frustum.bottom, frustum.top);
	// The tiles whose four side planes a sphere in the world is inside, as [first column, last column,
	// first row, last row]; the planes split into columns and rows.
	const tilesAround = ({ centre, radius }) => {
		const { x, y, z } = toView(centre);
		if (z + radius <= 0) return [0, -1, 0, -1];
		const inside = (low, high, coordinate) => (coordinate - low * z) / Math.hypot(1, low) >= -radius && (high * z - coordinate) / Math.hypot(1, high) >= -radius;
		const span = (edge, coordinate) => {
			let first = edge.length - 1, last = -1;
			for (let index = 0; index + 1 < edge.length; index++) if (inside(edge[index], edge[index + 1], coordinate)) { first = Math.min(first, index); last = index; }
			return [first, last];
		};
		return [...span(columnEdges, x), ...span(rowEdges, y)];
	};
	const regions = occluders.map((occluder) => occluderInfluence(occluder, lighting));
	// The occluders a list holds are bits of a mask, so at most 32.
	const groundMasks = new Uint32Array(tilesAcross * tilesUp), receiverMasks = new Uint32Array(tilesAcross * tilesUp);
	for (const face of receivers.flatMap(facesSeenFrom(view.eye))) {
		let mask = 0;
		occluders.forEach((occluder, index) => {
			if (occluder.key === face.key) return;
			// The sky shadow on a flat face: as on the ground, with the occluder's height over the face.
			const offset = subtract(occluder.centre, face.centre), height = dot(offset, face.normal);
			const sideways = face.sides.reduce((sum, [side, half]) => sum + Math.max(Math.abs(dot(offset, side)) - half, 0) ** 2, 0);
			const stretch = Math.max(1, occluder.scale), bound = occluder.radius * stretch;
			const reach = Math.max(bound, height > 0 ? Math.cbrt((height * occluder.radius ** 2 * stretch ** 3) / AMBIENT_LEAST_OCCLUSION) : 0);
			const { direct } = regions[index];
			if (sideways + height * height <= reach * reach || lengthOf(subtract(direct.centre, face.centre)) <= direct.radius + face.radius) mask |= 1 << index;
		});
		if (mask === 0) continue;
		const [firstColumn, lastColumn, firstRow, lastRow] = tilesAround(face);
		for (let row = firstRow; row <= lastRow; row++) for (let column = firstColumn; column <= lastColumn; column++) receiverMasks[row * tilesAcross + column] |= mask;
	}
	// The box in view space around each tile's ground: low x, low y, near, high x, high y, far. The ground
	// under a tile is a flat quad, so the box around its corners holds it. A tile that reaches the horizon
	// holds the ground out to FAR.
	const groundBoxes = new Float64Array(6 * tilesAcross * tilesUp).fill(NaN);
	for (let row = 0; row < tilesUp; row++) for (let column = 0; column < tilesAcross; column++) {
		const left = columnEdges[column], right = columnEdges[column + 1], bottom = rowEdges[row], top = rowEdges[row + 1];
		let lowX = Infinity, lowY = Infinity, highX = -Infinity, highY = -Infinity, near = Infinity, far = -Infinity, missed = false;
		for (let corner = 0; corner < 4; corner++) {
			const sx = corner & 1 ? right : left, sy = corner & 2 ? top : bottom;
			const fall = view.forward.y + sx * view.right.y + sy * view.up.y;
			if (!(fall < 0 && view.eye.y > 0)) { missed = true; continue; }
			const depth = -view.eye.y / fall;
			near = Math.min(near, depth); far = Math.max(far, depth);
			lowX = Math.min(lowX, sx * depth); highX = Math.max(highX, sx * depth); lowY = Math.min(lowY, sy * depth); highY = Math.max(highY, sy * depth);
		}
		if (view.eye.y <= 0) { near = 0; far = FAR; missed = true; } else if (missed && near < Infinity) far = FAR;
		if (near === Infinity) continue;
		if (missed) {
			lowX = Math.min(left * near, left * far); highX = Math.max(right * near, right * far);
			lowY = Math.min(bottom * near, bottom * far); highY = Math.max(top * near, top * far);
		}
		const box = 6 * (row * tilesAcross + column);
		groundBoxes[box] = lowX; groundBoxes[box + 1] = lowY; groundBoxes[box + 2] = near;
		groundBoxes[box + 3] = highX; groundBoxes[box + 4] = highY; groundBoxes[box + 5] = far;
	}
	regions.forEach(({ groundAmbient, groundDirect }, index) => {
		for (const sphere of [groundAmbient, groundDirect]) {
			const { x, y, z } = toView(sphere.centre), radiusSquared = sphere.radius * sphere.radius;
			const [firstColumn, lastColumn, firstRow, lastRow] = tilesAround(sphere);
			for (let row = firstRow; row <= lastRow; row++) for (let column = firstColumn; column <= lastColumn; column++) {
				const tile = row * tilesAcross + column, box = 6 * tile;
				// A tile with no ground holds NaN, which meets nothing.
				const gapX = Math.max(groundBoxes[box] - x, 0, x - groundBoxes[box + 3]), gapY = Math.max(groundBoxes[box + 1] - y, 0, y - groundBoxes[box + 4]);
				const gapZ = Math.max(groundBoxes[box + 2] - z, 0, z - groundBoxes[box + 5]);
				if (gapX * gapX + gapY * gapY + gapZ * gapZ <= radiusSquared) groundMasks[tile] |= 1 << index;
			}
		}
	});
	[groundMasks, receiverMasks].forEach((masks, layer) => masks.forEach((mask, tile) => {
		const at = 4 * LIST_TEXELS * (layer * tilesUp * tilesAcross + tile);
		for (let index = 0; index < occluders.length; index++) if ((mask >>> index) & 1) lists[at + 1 + lists[at]++] = index;
	}));
	return { lists, tilesAcross, tilesUp };
}

const TABLE_BYTES = Uint8Array.from(atob(CONE_OCCLUSION_TABLE), (character) => character.charCodeAt(0));
// The table as the shader's bilinear lookup reads it: the same texel centres as the GLSL below.
export function sampleConeTable(across, band, slice) {
	const x = Math.min(Math.max(across, 0), 1) * (TABLE_WIDTH - 1), y = Math.min(Math.max(band, 0), 1) * (TABLE_HEIGHT - 1);
	const column = Math.min(Math.floor(x), TABLE_WIDTH - 2), row = Math.min(Math.floor(y), TABLE_HEIGHT - 2);
	const sideways = x - column, upward = y - row;
	const at = (c, r) => TABLE_BYTES[(slice * TABLE_HEIGHT + r) * TABLE_WIDTH + c] / 255;
	const lower = at(column, row) * (1 - sideways) + at(column + 1, row) * sideways;
	const upper = at(column, row + 1) * (1 - sideways) + at(column + 1, row + 1) * sideways;
	return lower * (1 - upward) + upper * upward;
}

export const OCCLUDER_FUNCTIONS = `
float occluderDirect(float pointX, float pointY, float pointZ, float towardX, float towardY, float towardZ, float cone,
		float centreX, float centreY, float centreZ, float radius, float axisX, float axisY, float axisZ, float scale) {
	// Into the space where the ellipsoid is a sphere: squash along its axis.
	float squash = 1.0 - 1.0 / scale;
	float offsetX = centreX - pointX;
	float offsetY = centreY - pointY;
	float offsetZ = centreZ - pointZ;
	float offsetAlong = offsetX * axisX + offsetY * axisY + offsetZ * axisZ;
	offsetX = offsetX - squash * offsetAlong * axisX;
	offsetY = offsetY - squash * offsetAlong * axisY;
	offsetZ = offsetZ - squash * offsetAlong * axisZ;
	float towardAlong = towardX * axisX + towardY * axisY + towardZ * axisZ;
	float squashedX = towardX - squash * towardAlong * axisX;
	float squashedY = towardY - squash * towardAlong * axisY;
	float squashedZ = towardZ - squash * towardAlong * axisZ;
	float squashedLength = sqrt(squashedX * squashedX + squashedY * squashedY + squashedZ * squashedZ);
	float distance = sqrt(offsetX * offsetX + offsetY * offsetY + offsetZ * offsetZ);
	if (distance <= radius) return 1.0;
	float sphereAngle = asin(radius / distance);
	float angle = acos(clamp((offsetX * squashedX + offsetY * squashedY + offsetZ * squashedZ) / (distance * squashedLength), -1.0, 1.0));
	float bandStart = abs(sphereAngle - cone);
	float bandEnd = sphereAngle + cone;
	if (angle >= bandEnd) return 0.0;
	return occluderConeTable(sqrt(sphereAngle / 1.5707963267948966), max(angle - bandStart, 0.0) / (bandEnd - bandStart));
}

float occluderAmbient(float pointX, float pointY, float pointZ, float normalX, float normalY, float normalZ,
		float centreX, float centreY, float centreZ, float radius, float axisX, float axisY, float axisZ, float scale) {
	float squash = 1.0 - 1.0 / scale;
	float offsetX = centreX - pointX;
	float offsetY = centreY - pointY;
	float offsetZ = centreZ - pointZ;
	float offsetAlong = offsetX * axisX + offsetY * axisY + offsetZ * axisZ;
	offsetX = offsetX - squash * offsetAlong * axisX;
	offsetY = offsetY - squash * offsetAlong * axisY;
	offsetZ = offsetZ - squash * offsetAlong * axisZ;
	// A normal stretches where a surface squashes.
	float normalAlong = normalX * axisX + normalY * axisY + normalZ * axisZ;
	float stretchedX = normalX + (scale - 1.0) * normalAlong * axisX;
	float stretchedY = normalY + (scale - 1.0) * normalAlong * axisY;
	float stretchedZ = normalZ + (scale - 1.0) * normalAlong * axisZ;
	float stretchedLength = sqrt(stretchedX * stretchedX + stretchedY * stretchedY + stretchedZ * stretchedZ);
	float distance = sqrt(offsetX * offsetX + offsetY * offsetY + offsetZ * offsetZ);
	if (distance <= radius) return 1.0;
	// The cosine lobe over the sphere's solid angle, over the cosine lobe over the hemisphere.
	float sine = radius / distance;
	float facing = clamp((offsetX * stretchedX + offsetY * stretchedY + offsetZ * stretchedZ) / (distance * stretchedLength), 0.0, 1.0);
	float occlusion = facing * sine * sine;
	// Less than the least occlusion is not drawn, so the tile lists can end where it falls below that.
	if (occlusion < ${AMBIENT_LEAST_OCCLUSION}) return 0.0;
	return occlusion;
}

float occluderVisibility(float directOcclusion, float ambientOcclusion, float normalDotSun, float sunIntensity, float skyIntensity, float skyMinimumVisibility) {
	float sunLight = sunIntensity * max(normalDotSun, 0.0);
	float light = sunLight + skyIntensity;
	if (light <= 0.0) return 1.0;
	float skyVisibility = mix(skyMinimumVisibility, 1.0, 1.0 - ambientOcclusion);
	return (sunLight * (1.0 - directOcclusion) + skyIntensity * skyVisibility) / light;
}
`;

const TABLE_LOOKUP = `
uniform sampler2D coneTable;
uniform float coneSlice;
float occluderConeTable(float across, float band) {
	float column = clamp(across, 0.0, 1.0) * ${TABLE_WIDTH - 1}.0 + 0.5;
	float row = coneSlice * ${TABLE_HEIGHT}.0 + clamp(band, 0.0, 1.0) * ${TABLE_HEIGHT - 1}.0 + 0.5;
	return texture2D(coneTable, vec2(column / ${TABLE_WIDTH}.0, row / ${TABLE_HEIGHT * CONE_HALF_ANGLES_DEGREES.length}.0)).r;
}
`;

const TARGET_VERTEX = `
precision highp float;
attribute vec3 position;
attribute vec3 normal;
uniform mat4 world;
uniform mat4 viewProjection;
varying vec3 worldPosition;
varying vec3 worldNormal;
void main(void) {
	vec4 placed = world * vec4(position, 1.0);
	worldPosition = placed.xyz;
	worldNormal = mat3(world) * normal;
	gl_Position = viewProjection * placed;
}
`;

export const TARGET_FRAGMENT = `
precision highp float;
varying vec3 worldPosition;
varying vec3 worldNormal;
uniform sampler2D occluders;
uniform float occluderCount;
uniform vec2 ownOccluders;
uniform float listLayer;
uniform vec4 directCone;
uniform vec3 tileGrid;
uniform sampler2D tileLists;
${TABLE_LOOKUP}
${OCCLUDER_FUNCTIONS}
vec4 tileListTexel(vec2 tile, float texel) {
	return floor(texture2D(tileLists, vec2((tile.x * ${LIST_TEXELS}.0 + texel + 0.5) / (tileGrid.x * ${LIST_TEXELS}.0), (listLayer * tileGrid.y + tile.y + 0.5) / (2.0 * tileGrid.y))) * 255.0 + 0.5);
}
void main(void) {
	vec3 normal = normalize(worldNormal);
	vec2 tile = floor(gl_FragCoord.xy / tileGrid.z);
	float listed = tileListTexel(tile, 0.0).x;
	float directLeft = 1.0;
	float ambientLeft = 1.0;
	// A tile's pixels of one mesh share its count, so the loop ends for all of them at once.
	for (int slot = 1; slot <= ${OCCLUDER_CAP}; slot++) {
		if (float(slot) > listed) break;
		vec4 texel = tileListTexel(tile, floor(float(slot) / 4.0));
		float lane = mod(float(slot), 4.0);
		float index = lane < 0.5 ? texel.x : lane < 1.5 ? texel.y : lane < 2.5 ? texel.z : texel.w;
		if (index >= ownOccluders.x && index < ownOccluders.y) continue;
		vec4 sphere = texture2D(occluders, vec2(0.25, (index + 0.5) / ${OCCLUDER_CAP}.0));
		vec4 axis = texture2D(occluders, vec2(0.75, (index + 0.5) / ${OCCLUDER_CAP}.0));
		directLeft *= 1.0 - occluderDirect(worldPosition.x, worldPosition.y, worldPosition.z, directCone.x, directCone.y, directCone.z, directCone.w,
			sphere.x, sphere.y, sphere.z, sphere.w, axis.x, axis.y, axis.z, axis.w);
		ambientLeft *= 1.0 - occluderAmbient(worldPosition.x, worldPosition.y, worldPosition.z, normal.x, normal.y, normal.z,
			sphere.x, sphere.y, sphere.z, sphere.w, axis.x, axis.y, axis.z, axis.w);
	}
	gl_FragColor = vec4(directLeft, ambientLeft, 0.0, 1.0);
}
`;

const RECEIVER_UNIFORMS = [["capsuleShadowViewport", 4, "vec4"], ["capsuleShadowDirect", 4, "vec4"], ["capsuleShadowStrength", 4, "vec4"], ["capsuleShadowEnabled", 1, "float"]];
export const RECEIVER_APPLY = `
#ifdef CAPSULE_SHADOW
	if (capsuleShadowEnabled > 0.5) {
		vec2 capsuleShadowLeft = texture2D(capsuleShadowTarget, (gl_FragCoord.xy - capsuleShadowViewport.xy) / capsuleShadowViewport.zw).rg;
		color.rgb *= occluderVisibility(1.0 - capsuleShadowLeft.r, 1.0 - capsuleShadowLeft.g, dot(normalW, capsuleShadowDirect.xyz),
			capsuleShadowStrength.x, capsuleShadowStrength.y, capsuleShadowStrength.z);
	}
#endif
`;
// A sampler is never in a uniform buffer, so it is declared with the functions.
const RECEIVER_DEFINITIONS = "#ifdef CAPSULE_SHADOW\nuniform sampler2D capsuleShadowTarget;\n#endif\n" + OCCLUDER_FUNCTIONS.slice(OCCLUDER_FUNCTIONS.indexOf("float occluderVisibility("));

// The view of a Babylon camera, in the terms of tileOccluderLists, from its own matrices, so that an
// eye's off-centre projection is kept. A perspective projection's w is projection[11] times view z: 1 when
// the camera looks down +z, -1 when it looks down -z.
export function cameraView(camera) {
	const world = camera.getViewMatrix().clone().invert().m, projection = camera.getProjectionMatrix().m;
	const hand = projection[11];
	const row = (start, sign = 1) => ({ x: sign * world[start], y: sign * world[start + 1], z: sign * world[start + 2] });
	const across = (edge) => (edge - hand * projection[8]) / projection[0];
	const upward = (edge) => (edge - hand * projection[9]) / projection[5];
	return { eye: row(12), right: row(0), up: row(4), forward: row(8, hand), frustum: { left: across(-1), right: across(1), bottom: upward(-1), top: upward(1) } };
}

// Draws capsule shadows for every camera that draws the scene: the page's camera, and in immersive VR each
// eye. A camera with eyes draws nothing itself, so it gets no target. Each camera that draws gets its own
// target, tiles and occluders, drawn from its own view.
// casters() gives the boxes that cast and receive: { key, position, rotation, halfExtents, mesh }.
export function capsuleShadowRenderer(BABYLON, scene, { sun, sky, ground, casters }) {
	const engine = scene.getEngine();
	const tableRgba = new Uint8Array(TABLE_BYTES.length * 4);
	TABLE_BYTES.forEach((value, index) => tableRgba.set([value, value, value, 255], 4 * index));
	const table = BABYLON.RawTexture.CreateRGBATexture(tableRgba, TABLE_WIDTH, TABLE_HEIGHT * CONE_HALF_ANGLES_DEGREES.length, scene, false, false, BABYLON.Texture.BILINEAR_SAMPLINGMODE);
	table.wrapU = table.wrapV = BABYLON.Texture.CLAMP_ADDRESSMODE;
	const unshadowed = BABYLON.RawTexture.CreateRGBATexture(new Uint8Array([255, 255, 255, 255]), 1, 1, scene, false, false, BABYLON.Texture.NEAREST_SAMPLINGMODE);
	const receivers = [], keyOf = new Map(), views = new Map();
	let lighting = capsuleShadowLighting(sun.direction, sun.intensity, sky.intensity);

	function createView(camera) {
		const target = new BABYLON.RenderTargetTexture(`capsuleShadowTarget ${camera.name}`, { width: 1, height: 1 }, scene, { generateMipMaps: false, generateDepthBuffer: true });
		target.activeCamera = camera;
		target.clearColor = new BABYLON.Color4(1, 1, 1, 1);
		target.renderList = [];
		target.wrapU = target.wrapV = BABYLON.Texture.CLAMP_ADDRESSMODE;
		// The terms change only when the view, the light or an occluder does, so the target draws only then.
		target.refreshRate = BABYLON.RenderTargetTexture.REFRESHRATE_RENDER_ONCE;
		// The ground draws last, so the depth test keeps it from shading where a cube hides it.
		target.setRenderingOrder(0, (a, b) => (a.getMesh() === ground) - (b.getMesh() === ground));
		camera.customRenderTargets.push(target);
		const terms = new BABYLON.ShaderMaterial(`capsuleShadowTerms ${camera.name}`, scene, { vertexSource: TARGET_VERTEX, fragmentSource: TARGET_FRAGMENT }, {
			attributes: ["position", "normal"],
			uniforms: ["world", "viewProjection", "occluderCount", "ownOccluders", "listLayer", "directCone", "tileGrid", "coneSlice"],
			samplers: ["tileLists", "occluders", "coneTable"],
		});
		terms.setTexture("coneTable", table);
		const occluderTexture = BABYLON.RawTexture.CreateRGBATexture(new Float32Array(8 * OCCLUDER_CAP), 2, OCCLUDER_CAP, scene, false, false, BABYLON.Texture.NEAREST_SAMPLINGMODE, BABYLON.Constants.TEXTURETYPE_FLOAT);
		terms.setTexture("occluders", occluderTexture);
		const view = { target, terms, occluderTexture, listsTexture: null, packed: { ranges: new Map(), count: 0 }, drawn: new Float32Array(0) };
		terms.onBindObservable.add((mesh) => {
			const own = view.packed.ranges.get(keyOf.get(mesh)) ?? [-1, -1];
			terms.getEffect()?.setFloat2("ownOccluders", own[0], own[1]);
			terms.getEffect()?.setFloat("listLayer", keyOf.has(mesh) ? RECEIVER_LIST : GROUND_LIST);
		});
		for (const mesh of receivers) { target.renderList.push(mesh); target.setMaterialForRendering(mesh, terms); }
		camera.onDisposeObservable.addOnce(() => {
			views.delete(camera);
			for (const disposable of [target, terms, occluderTexture, view.listsTexture]) disposable?.dispose();
		});
		views.set(camera, view);
		return view;
	}

	// The camera's own framebuffer is bound here, so its viewport gives the pixels it draws.
	scene.onBeforeCameraRenderObservable.add((camera) => {
		if (camera.rigCameras.length > 0) return;
		const view = views.get(camera) ?? createView(camera);
		const pixels = camera.viewport.toGlobal(engine.getRenderWidth(), engine.getRenderHeight());
		const width = Math.max(1, Math.ceil(pixels.width / TARGET_DIVISOR)), height = Math.max(1, Math.ceil(pixels.height / TARGET_DIVISOR));
		if (view.target.getRenderWidth() !== width || view.target.getRenderHeight() !== height) view.target.resize({ width, height });
		lighting = capsuleShadowLighting(sun.direction, sun.intensity, sky.intensity);
		const boxes = casters().filter((box) => box.mesh.isVisible);
		const seen = cameraView(camera);
		const packed = packOccluders(boxes.map(fitCapsuleToBox), seen.eye);
		const state = Float32Array.from([width, height, ...camera.getViewMatrix().m, ...camera.getProjectionMatrix().m, ...lighting.direct, packed.count, ...packed.texels]);
		if (state.length === view.drawn.length && state.every((value, index) => value === view.drawn[index])) return;
		view.drawn = state;
		view.packed = packed;
		view.target.resetRefreshCounter();
		const { lists, tilesAcross, tilesUp } = tileOccluderLists(seen, width, height, boxes, packed.occluders, lighting);
		const listsSize = view.listsTexture?.getSize();
		if (!listsSize || listsSize.width !== tilesAcross * LIST_TEXELS || listsSize.height !== 2 * tilesUp) {
			view.listsTexture?.dispose();
			view.listsTexture = BABYLON.RawTexture.CreateRGBATexture(lists, tilesAcross * LIST_TEXELS, 2 * tilesUp, scene, false, false, BABYLON.Texture.NEAREST_SAMPLINGMODE);
			view.terms.setTexture("tileLists", view.listsTexture);
		} else view.listsTexture.update(lists);
		view.occluderTexture.update(packed.texels);
		view.terms.setFloat("occluderCount", packed.count);
		view.terms.setVector4("directCone", new BABYLON.Vector4(...lighting.direct));
		view.terms.setVector3("tileGrid", new BABYLON.Vector3(tilesAcross, tilesUp, TILE_PIXELS));
		view.terms.setFloat("coneSlice", lighting.slice);
	});

	class CapsuleShadowPlugin extends BABYLON.MaterialPluginBase {
		constructor(material) {
			super(material, "CapsuleShadow", 200, { CAPSULE_SHADOW: false });
			this._enable(true);
		}
		getClassName() { return "CapsuleShadowPlugin"; }
		prepareDefines(defines) { defines.CAPSULE_SHADOW = true; }
		getSamplers(samplers) { samplers.push("capsuleShadowTarget"); }
		getUniforms() {
			return {
				ubo: RECEIVER_UNIFORMS.map(([name, size, type]) => ({ name, size, type })),
				fragment: `#ifdef CAPSULE_SHADOW\n${RECEIVER_UNIFORMS.map(([name, , type]) => `uniform ${type} ${name};`).join("\n")}\n#endif`,
			};
		}
		getCustomCode(shaderType) {
			return shaderType === "fragment" ? { CUSTOM_FRAGMENT_DEFINITIONS: RECEIVER_DEFINITIONS, CUSTOM_FRAGMENT_BEFORE_FOG: RECEIVER_APPLY } : null;
		}
		// The camera drawing now reads its own target.
		bindForSubMesh(uniformBuffer) {
			const camera = scene.activeCamera, view = views.get(camera);
			const viewport = camera.viewport.toGlobal(engine.getRenderWidth(), engine.getRenderHeight());
			uniformBuffer.setTexture("capsuleShadowTarget", view?.target ?? unshadowed);
			uniformBuffer.updateFloat4("capsuleShadowViewport", viewport.x, viewport.y, viewport.width, viewport.height);
			uniformBuffer.updateFloat4("capsuleShadowDirect", ...lighting.direct);
			uniformBuffer.updateFloat4("capsuleShadowStrength", ...lighting.strength);
			uniformBuffer.updateFloat("capsuleShadowEnabled", view ? 1 : 0);
		}
	}
	const receive = (mesh) => {
		new CapsuleShadowPlugin(mesh.material);
		receivers.push(mesh);
		for (const { target, terms } of views.values()) { target.renderList.push(mesh); target.setMaterialForRendering(mesh, terms); }
	};
	receive(ground);
	return {
		addReceiver(mesh, key) { keyOf.set(mesh, key); receive(mesh); },
		targetOf: (camera) => views.get(camera)?.target ?? null,
	};
}

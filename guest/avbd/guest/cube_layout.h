// SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee
// SPDX-License-Identifier: MIT
// The Lean engine's body record (lean/Cube/Engine.lean, BS), shared by both kernel hosts. Positions (p, initial p,
// inertial p) are local to the body's cell: integer metres at CELL, so an absolute position is cell + local, exact
// over the wire's Int64-micrometre range. Pairwise quantities are (cell b - cell a) + (local b - local a).
#pragma once
#include <cmath>
#include <cstddef>

namespace cube_layout {
// Body record (Engine.lean): p 0..2, rotation 3..8 (columns c0, c1 of the 6D basis; c2 = c0 x c1), v 9..11,
// w 12..14, initial p 15..17, initial rotation 18..23, inertial p 24..26, inertial rotation 27..32, previous v
// 33..35, mass 36, moment 37, cell 38..40.
constexpr size_t BODY = 41, ROTATION = 3, VELOCITY = 9, SPIN = 12, START = 15, START_ROTATION = 18, INERTIAL = 24,
		INERTIAL_ROTATION = 27, PREVIOUS_VELOCITY = 33, MASS = 36, MOMENT = 37, CELL = 38;
// Per cube in the hold targets: driven flag, absolute position, rotation columns c0 and c1.
constexpr size_t TARGET = 10;
// Past this the local part carries its whole metres into the cell; a double step at 1024 m is 2.3e-13 m.
constexpr double CARRY = 1024.0;

inline double cellDelta(const double *a, const double *b, int axis) {
	return (b[CELL + axis] - a[CELL + axis]) + (b[axis] - a[axis]);
}

inline void carry(double *b) {
	for (int axis = 0; axis < 3; axis++) {
		double l = b[axis];
		if (l > CARRY || l < -CARRY) {
			double k = std::floor(l + 0.5);
			b[CELL + axis] += k;
			b[axis] -= k;
			b[START + axis] -= k;
			b[INERTIAL + axis] -= k;
		}
	}
}
} // namespace cube_layout

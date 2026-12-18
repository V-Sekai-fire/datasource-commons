// SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee
// SPDX-License-Identifier: MIT
// The Lean engine's body record (lean/Cube/Engine.lean, BS), shared by both kernel hosts. Positions (p, initial p,
// inertial p) are local to the body's cell: integer metres at CELL, so an absolute position is cell + local, exact
// over the wire's Int64-micrometre range. Pairwise quantities are (cell b - cell a) + (local b - local a).
#pragma once
#include <cmath>
#include <cstddef>

namespace cube_layout {
constexpr size_t BODY = 35, CELL = 32;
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
			b[13 + axis] -= k;
			b[20 + axis] -= k;
		}
	}
}
} // namespace cube_layout

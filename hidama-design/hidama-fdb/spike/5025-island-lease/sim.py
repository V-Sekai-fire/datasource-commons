# SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>
# SPDX-License-Identifier: MIT
#
# Spike 5025 - deterministic cube sim + contact islanding + predictive merge broad-phase.
#
# Throwaway stand-in for the guest's island pass. The production island source is the MuJoCo guest's
# own deterministic union-find over AABB overlap (sleepIslandPass in fdbserver/workloads/guests/
# mjc_world_guest.c of the fork): union over ascending body index, the representative is the minimum
# body index, published in CubePose.flags >> 8. It is not MuJoCo's native constraint islands. The
# union-find here follows that rule. Axis-aligned unit cubes, fixed dt, semi-implicit Euler,
# floor plane, pairwise AABB impulse resolution. Determinism bar = same host + same code + same seed
# -> bit-identical (all state is IEEE-754 double, hashed raw).
import struct, hashlib

DT = 1.0 / 64.0          # 64 Hz tick
G = -9.81                # gravity, y
H = 0.5                  # cube half-extent (unit cube)
REST = 0.3               # restitution
SLOP = 1e-4              # allowed penetration after resolve

# A Body is a flat tuple (x,y,z, vx,vy,vz). A world is an ordered list of bodies.
# Bodies carry no id beyond their index; islands are index sets.

def make_two_clusters():
    # Cluster A: 8 cubes near x=-2; cluster B: 8 cubes near x=+2. Resting 2x2x2 stacks.
    bodies = []
    for cx in (-2.0, 2.0):
        for i in range(2):
            for j in range(2):
                for k in range(2):
                    x = cx + (i - 0.5) * (2 * H + 0.01)
                    y = H + k * (2 * H + 0.01)
                    z = (j - 0.5) * (2 * H + 0.01)
                    bodies.append((x, y, z, 0.0, 0.0, 0.0))
    return bodies  # indices 0..7 = cluster A, 8..15 = cluster B

def aabb(b):
    x, y, z = b[0], b[1], b[2]
    return (x - H, y - H, z - H, x + H, y + H, z + H)

def _overlap(a, b, margin=0.0):
    return (a[0] <= b[3] + margin and b[0] <= a[3] + margin and
            a[1] <= b[4] + margin and b[1] <= a[4] + margin and
            a[2] <= b[5] + margin and b[2] <= a[5] + margin)

def contact_islands(bodies, margin=0.02):
    # Union-find over AABB-overlapping pairs (island-granularity contact islanding).
    n = len(bodies)
    parent = list(range(n))
    def find(a):
        while parent[a] != a:
            parent[a] = parent[parent[a]]
            a = parent[a]
        return a
    def union(a, b):
        ra, rb = find(a), find(b)
        if ra != rb:
            parent[max(ra, rb)] = min(ra, rb)
    boxes = [aabb(b) for b in bodies]
    for i in range(n):
        for j in range(i + 1, n):
            if _overlap(boxes[i], boxes[j], margin):
                union(i, j)
    islands = {}
    for i in range(n):
        islands.setdefault(find(i), []).append(i)
    # Deterministic island ids = sorted by min member index.
    return [sorted(v) for _, v in sorted(islands.items())]

def swept_aabb(bodies, members, lookahead_ticks):
    # Island swept AABB: union of each member's AABB inflated by its velocity * lookahead.
    lo = [1e18, 1e18, 1e18]; hi = [-1e18, -1e18, -1e18]
    for m in members:
        b = bodies[m]
        dx, dy, dz = b[3] * DT * lookahead_ticks, b[4] * DT * lookahead_ticks, b[5] * DT * lookahead_ticks
        bx = aabb(b)
        lo[0] = min(lo[0], bx[0], bx[0] + dx); lo[1] = min(lo[1], bx[1], bx[1] + dy); lo[2] = min(lo[2], bx[2], bx[2] + dz)
        hi[0] = max(hi[0], bx[3], bx[3] + dx); hi[1] = max(hi[1], bx[4], bx[4] + dy); hi[2] = max(hi[2], bx[5], bx[5] + dz)
    return (lo[0], lo[1], lo[2], hi[0], hi[1], hi[2])

def predict_merge(bodies, isl_a, isl_b, lookahead_ticks):
    # Predictive broad-phase: do the two islands' swept AABBs overlap within lookahead?
    return _overlap(swept_aabb(bodies, isl_a, lookahead_ticks),
                    swept_aabb(bodies, isl_b, lookahead_ticks))

def min_separation(bodies, ia, ib):
    # Signed gap along the least-penetrating axis between any A-body and any B-body.
    # >0 = apart; <0 = interpenetrating.
    best = 1e18
    for i in ia:
        for j in ib:
            a, b = aabb(bodies[i]), aabb(bodies[j])
            # per-axis gap (negative if overlapping on that axis)
            gx = max(a[0] - b[3], b[0] - a[3])
            gy = max(a[1] - b[4], b[1] - a[4])
            gz = max(a[2] - b[5], b[2] - a[5])
            sep = max(gx, gy, gz)  # separated iff any axis gap > 0
            best = min(best, sep)
    return best

def step(bodies, members):
    # One deterministic tick over the given member indices only (the island this owner holds).
    b = {m: list(bodies[m]) for m in members}
    for m in members:                       # integrate
        s = b[m]
        s[4] += G * DT
        s[0] += s[3] * DT; s[1] += s[4] * DT; s[2] += s[5] * DT
        if s[1] < H:                        # floor
            s[1] = H
            if s[4] < 0: s[4] = -s[4] * REST
    ms = sorted(members)                    # pairwise resolve in sorted order (determinism)
    for ai in range(len(ms)):
        for bi in range(ai + 1, len(ms)):
            _resolve(b[ms[ai]], b[ms[bi]])
    out = list(bodies)
    for m in members:
        out[m] = tuple(b[m])
    return out

def _resolve(p, q):
    # AABB penetration resolve on axis of least penetration, split correction, impulse.
    pen_x = (H + H) - abs(p[0] - q[0])
    pen_y = (H + H) - abs(p[1] - q[1])
    pen_z = (H + H) - abs(p[2] - q[2])
    if pen_x <= SLOP or pen_y <= SLOP or pen_z <= SLOP:
        return  # separated on at least one axis -> no contact
    # least-penetration axis
    axis = 0; pen = pen_x
    if pen_y < pen: axis, pen = 1, pen_y
    if pen_z < pen: axis, pen = 2, pen_z
    pi, vi = axis, axis + 3
    sign = 1.0 if p[pi] >= q[pi] else -1.0
    corr = (pen - SLOP) * 0.5
    p[pi] += sign * corr; q[pi] -= sign * corr          # positional split
    rv = p[vi] - q[vi]                                  # relative velocity along axis
    if rv * sign < 0:                                   # approaching
        jimp = -(1.0 + REST) * rv * 0.5
        p[vi] += jimp; q[vi] -= jimp

def digest(bodies):
    h = hashlib.sha256()
    for s in bodies:
        h.update(struct.pack(">6d", *s))
    return h.hexdigest()

def serialize(bodies):
    return struct.pack(">I", len(bodies)) + b"".join(struct.pack(">6d", *s) for s in bodies)

def deserialize(buf):
    n = struct.unpack(">I", buf[:4])[0]
    out = []
    off = 4
    for _ in range(n):
        out.append(struct.unpack(">6d", buf[off:off + 48])); off += 48
    return out

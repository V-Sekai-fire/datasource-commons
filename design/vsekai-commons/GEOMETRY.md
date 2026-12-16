# VSEKAI_geometry_csg_sdf (v1)

**Status:** Draft · **Contributors:** K. S. Ernest (iFire) Lee; V-Sekai

The geometric IR of V-Sekai Commons, written as a glTF 2.0 extension. It is **one op algebra** (CSG / SDF /
Slug / transform) plus **one factored primitive** (`loop × keyframes × basis`) over a **closed, append-only
basis enumeration** — the geometric parallel to the RISC-V computational IR: a small instruction set that
composes any shape (and any sampled scene), deterministic, re-evaluable at any resolution, content-addressed.
New representations — point clouds, Gaussian splats, **behaviour** — arrive as **bases, never new primitives**.

**glTF 2.0 is the bake/delivery target.** The op tree travels inside the GLB as `VSEKAI_geometry_csg_sdf`: a
vanilla glTF viewer sees the baked triangle mesh; a V-Sekai client re-evaluates the op tree at native
resolution. Graceful degradation, the glTF way.

## Dependencies

Written against glTF 2.0. Interacts with **VRM** (avatars), `KHR_mesh_quantization` (integer vertex
attributes — fits the int64-micrometre world frame), and meshopt/Draco for the baked mesh. Runtime transforms
come from the entity packet ([PROTOCOL.md → The entity packet](PROTOCOL.md#the-entity-packet)).

## Overview

A shape is not stored as triangles first; it is stored as the **ops that generate it**, and baked to
triangles (or 2D bands) for delivery. This keeps one representation for 3D solids, 2D vector/text, animation
and sampled scenes; keeps it resolution-independent; and keeps it deterministic, so the bake can face the
same gate the simulator does. The meshing pen emits this IR directly (SCULPT,
[CORE.md → SCULPT](CORE.md#sculpt-the-committed-action)).

Resolution-independence is also what the **concentric visibility halos** ride on: each outer ring re-evaluates
the same op tree at a coarser resolution, aggregating its contents to a bounded representation count — the
mechanism that lets visibility reach the ±61 AU frame edge at bounded cost
([CORE.md → What every player sees](CORE.md#what-every-player-sees)).

## The op set (closed, append-only)

Op codes and basis codes are a **closed enumeration** — an unlisted code is invalid — and **append-only**:
never reuse or renumber, only append. The same discipline as the entity packet's classes.

### 3D signed-distance primitives

`sphere`, `box`, `rounded_box`, `capsule`, `tapered_capsule`, `plane`, `torus` — each a signed distance
function. The `tapered_capsule` (two radii, a cone-and-sphere hull) is the body-approximation primitive the
anny→CSG work fits limbs with.

### CSG operations

`union`, `intersection`, `difference`, and `smooth_union(k)` (the k-smooth minimum). A build is a tree of
these over the primitives.

### 2D: Slug signed outlines

The 2D analogue of an SDF: **signed distance to Bézier glyph/path outlines**, in bands, for resolution-
independent vector art and text — Eric Lengyel's **Slug** algorithm (direct GPU rendering of signed Bézier
outlines). Lengyel dedicated the Slug patent (US 10,373,352) to the public domain in 2026 and publishes
MIT/Apache reference shaders, so we implement the algorithm directly, crediting Lengyel; the packaged
commercial Slug Library is a separate product we do not depend on.

### Transforms

Integer / quantized affine: int64-micrometre translation, swing-twist rotation (as the entity packet), and
scale. Keeping transforms integral keeps the op tree in the same deterministic, quantized world as the wire.

### The one factored primitive: `loop × keyframes × basis`

Time-varying, deformable, **or sampled** geometry is `Σ coefficients × basis`, over an optional looped
temporal structure. The **basis** names how its keyframe coefficients are evaluated — a linear expansion for
the field and temporal bases, the one RISC-V IR (GuestRV) for the `logic` basis below. The basis is the only
thing that varies, and the basis set is itself a **closed, append-only enumeration** — appending a basis is
not a new primitive:

| Basis                | Gives                                                         |
| -------------------- | ------------------------------------------------------------- |
| temporal             | motion (the temporal-basis case — not a primitive of its own) |
| morph / blendshape   | animated geometry (face, cloth)                               |
| skin                 | skeletal deformation                                          |
| sdf-coefficient      | a shape as coefficients over SDF primitives                   |
| point / impulse      | a **point cloud**                                             |
| anisotropic-gaussian | **Gaussian splats (3DGS)**                                    |
| logic                | behaviour — run as a guest on the one RISC-V IR               |

So the IR has two representations of one thing: the **static signed-distance op tree**, and the
**`loop × keyframes × basis`** expansion. The static tree is the no-loop, no-coefficient degenerate case.

**The loop is a phase, after WalkTheDog.** `loop` is a cyclic **phase** φ, not a frame counter. In WalkTheDog
([Li, Starke, Ye & Sorkine-Hornung, SIGGRAPH 2024](https://github.com/PeizhuoLi/walk-the-dog/), building on
DeepPhase, SIGGRAPH 2022) each phase channel carries a **frequency** `f` and a **start phase** `p`, so its
angle at tick `t` is `2π(f·t + p)` and the channel reads as `Ψ(A, φ) = A⁰ sin(2πφ) + A¹ cos(2πφ)`. The
amplitude `A = (A⁰, A¹)` is **vector-quantized against a shared codebook**, which is how WalkTheDog aligns
motion across different bodies with no paired data. In the integer world the phase wraps on `[0, 1)` and the
tick clock drives it — `period_ticks` the integer period, `p` the offset, φ = `frac(tick / period_ticks + p)`
— so the phase and the quantized amplitude codebook are deterministic data. **Open:** WalkTheDog reconstructs
the pose from the manifold with a *learned decoder*, so a deterministic decode — and how `f` / `p` / `A` sit
across this IR's `loop` and `keyframes` — is unsettled. The `logic` basis shares this same phase; what a guest
does with φ is open too.

**Point clouds and Gaussian splats add no new primitive.** A point cloud is coefficients over a point/impulse
basis; a splat scene is coefficients over an anisotropic-Gaussian basis. A sum of Gaussians is a smooth
density/SDF approximation and a point cloud its sparse limit, so they are the same "field as a basis
expansion" family as the SDF primitives — not a special case bolted on. Both are delivered as content
artifacts ([PROTOCOL.md](PROTOCOL.md#the-content-artifact-format)) and transformed by the entity packet.
Their **rendering** (a splat rasterizer, a point splatter) is a client/renderer concern, not an IR primitive;
glTF's splat-carrying extensions are the bake/transport path. They meet the determinism / vis-check gates
only where they feed authoritative state — normally they are appearance, extrapolated like other geometry.

**Behaviour adds no new primitive either.** A `logic`-basis term is the case where the keyframes carry a guest
and the basis's evaluator is **GuestRV — the one RISC-V computational IR**
([PROTOCOL.md → the ABI](PROTOCOL.md#the-guestrv-ecall-abi)) — the same shape as the `sdf-coefficient` basis
read by the SDF evaluator. The front-ends that author it (a glTF **`KHR_interactivity`** graph, C, Lean4-MicroC)
lower to that one IR; there is no second VM. Unlike point/splat appearance, a `logic` term always feeds
authoritative state: it runs as a guest on GuestRV, becomes durable only through the commit (op 32), and faces
the determinism gate like any other committed state.

## Determinism and closed-world

Evaluation is fixed-point / integer where it can be. The bake is deterministic — dual-contouring or marching
with fixed parameters for 3D, band tessellation for 2D — and must satisfy the vis-check and the BUGGIFY
determinism gate ([CORE.md → What CUA and the gate do](CORE.md#what-cua-and-the-gate-do)) wherever it feeds
authoritative state. Closed-world holds on this axis as on every other: an unlisted op code or basis code is
invalid.

## Two IRs, bridged by the `logic` basis, glTF the container

The geometric IR (this op algebra + the factored primitive) and the **one computational IR** (RISC-V) meet at
a single point — the `logic` basis — so there is no second VM and no second content type, and glTF is the
common container:

- **Geometry** authored as CSG / SDF / Slug (or a `loop × keyframes × basis` term) bakes to glTF; the op tree
  rides in this extension.
- **Behaviour** is the **`logic` basis** of that same factored primitive: its keyframes carry a guest that the
  **one RISC-V IR** evaluates ([PROTOCOL.md → The GuestRV ECALL ABI](PROTOCOL.md#the-guestrv-ecall-abi)). The
  front-ends — a glTF **`KHR_interactivity`** graph, C, Lean4-MicroC — lower to that IR. Not a second VM, and
  not a content type of its own: it rides in the op tree, in the GLB, like any other node.

So the minimize-primitives set is tight: **one computational IR** (RISC-V), **one geometric op algebra + one
`loop × keyframes × basis` primitive over a closed basis set** (behaviour included, as the `logic` basis), one
content primitive (OCI/casync), and glTF as the interchange both bake into.

## Baking to glTF

The op tree becomes a triangle-mesh primitive (3D) or tessellated bands (2D); the GLB carries **both** the
baked result and the `VSEKAI_geometry_csg_sdf` op tree, content-addressed (casync). A plain glTF client uses
the baked mesh; a V-Sekai client re-evaluates. A `logic`-basis term has no baked form and is not
client-evaluated: it rides in the op tree only, run on GuestRV by the authority.

## Known implementations

Godot-CSG with the UV/skinning patch is the meshing pen; the fork's CSG/SDF work supplies the evaluators and
bakers (`adaptive-manifold-sdf-solver`, `taubin-sdf-normalization`, `anny-to-csg`,
`superellipsoid-body-approximation`).

## Resources

- [PROTOCOL.md](PROTOCOL.md) — the entity packet (runtime transforms) and the content face (delivery).
- [CORE.md](CORE.md) — SCULPT, the vis-check, the gate.
- [`core.json`](core.json) `geometry` — the machine-readable pointer.
- **The loop/phase** follows [WalkTheDog](https://github.com/PeizhuoLi/walk-the-dog/) (Li, Starke, Ye &
  Sorkine-Hornung, SIGGRAPH 2024) and DeepPhase (SIGGRAPH 2022) — periodic phase manifolds. We adopt the phase
  representation (frequency, start phase, a vector-quantized amplitude codebook); a deterministic decode of
  pose from the manifold is an open question, since WalkTheDog's decoder is learned.

## Appendix: op/basis codes

The normative enumeration. Codes are **closed and append-only** — `0x00` is reserved (unset), an unlisted code
is invalid, and new entries only ever append. Codes are grouped by range for readability, not by any runtime
meaning.

**Op codes.**

| Code | Op | Params |
|---|---|---|
| `0x01` | `sphere` | radius |
| `0x02` | `box` | half-extents (x, y, z) |
| `0x03` | `rounded_box` | half-extents, corner radius |
| `0x04` | `capsule` | half-height, radius |
| `0x05` | `tapered_capsule` | half-height, radius a, radius b |
| `0x06` | `plane` | normal, offset |
| `0x07` | `torus` | major radius, minor radius |
| `0x10` | `union` | children |
| `0x11` | `intersection` | children |
| `0x12` | `difference` | children (a − rest) |
| `0x13` | `smooth_union` | children, blend k |
| `0x20` | `slug_outline` | signed Bézier glyph/path bands (2D) |
| `0x30` | `translate` | int64-µm offset |
| `0x31` | `rotate` | swing-twist (as the entity packet) |
| `0x32` | `scale` | per-axis factor |
| `0x40` | `loop_keyframes_basis` | basis code, loop, keyframe coefficients |

**Basis codes** (the `basis` of `0x40`):

| Code | Basis | Gives |
|---|---|---|
| `0x00` | `temporal` | motion |
| `0x01` | `morph` | blendshape deformation |
| `0x02` | `skin` | skeletal deformation |
| `0x03` | `sdf_coeff` | a shape as coefficients over SDF primitives |
| `0x04` | `point_impulse` | a point cloud |
| `0x05` | `anisotropic_gaussian` | Gaussian splats (3DGS) |
| `0x06` | `logic` | behaviour — keyframes carry a guest the one RISC-V IR evaluates |

**Op-tree node (JSON-schema sketch).**

```json
{
  "op": "0x12",
  "xform": { "t": [0, 0, 0], "r": [0, 0, 0], "s": [1, 1, 1] },
  "params": {},
  "children": [
    { "op": "0x02", "params": { "half": [1000000, 1000000, 1000000] } },
    { "op": "0x01", "params": { "radius": 1200000 } }
  ]
}
```

A `0x40` node carries `basis`, a `loop` descriptor, and `keyframes` (the coefficients) instead of `children`:

```json
{ "op": "0x40", "basis": "0x05", "loop": { "period_ticks": 0, "phase": 0 }, "keyframes": [ /* coefficients */ ] }
```

Transforms are int64 micrometre / swing-twist, matching the wire frame. The `loop` is a cyclic **phase**
(WalkTheDog, above): `period_ticks` 0 means no loop (a static expansion), otherwise φ = `frac(tick /
period_ticks + phase)`, where `phase` is the start offset `p`. The tables and schema are versioned by this
document's changelog; codes never change
meaning once assigned.

## Changelog

- **v1 (Draft)** — 2026-12-15: initial draft. One op algebra (CSG/SDF/Slug/transform) + one factored primitive
  (`loop × keyframes × basis`) over a closed basis enumeration; point clouds and Gaussian splats as bases;
  glTF 2.0 the bake target; behaviour as the `logic` basis (`KHR_interactivity` / C / Lean4-MicroC lower to
  the one RISC-V IR); the `loop` is a cyclic phase after WalkTheDog / DeepPhase (`Ψ(A, φ) = A⁰ sin(2πφ) +
  A¹ cos(2πφ)`, amplitude A vector-quantized), with a deterministic decode left open.

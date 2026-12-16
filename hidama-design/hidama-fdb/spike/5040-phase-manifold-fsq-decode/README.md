# Spike 5040: a deterministic decode of the phase manifold (FSQ; solve as reference)

## The question

In `datasource-foundationdb-layers/design/vsekai-commons/GEOMETRY.md`, the `loop` of the one
`loop × keyframes × basis` primitive is a cyclic phase after WalkTheDog and DeepPhase. WalkTheDog reconstructs
pose from the phase manifold with a learned decoder (`deconvs`, a `Conv1d` and ELU stack) over a
vector-quantized amplitude codebook. The gate requires a bit-identical replay, so two items were left open: a
deterministic decode, and the split of `f`, `p`, and `A` across `loop` and `keyframes`.

## Resolution

The basis stays a basis, and the decode becomes deterministic, through two changes.

1. FSQ replaces VQ. The amplitude `A` is quantized with Finite Scalar Quantization: each scalar is rounded to
   one of `L` fixed levels on `[-1, 1]`, with `L = 8` here. There is no learned codebook and no collapse, so
   the shared quantization is the implicit `L`-grid, identical on every node. Rounding is integer, so it is
   bit-exact by construction.
2. The learned decoder is frozen to fixed-point integer. The phase signal `Ψ(φ)` is the linear sin and cos
   expansion of the loop, which is the basis. WalkTheDog's decoder `deconvs`, a `Conv1d` and ELU stack, is the
   separate learned map from `Ψ` to joint parameters. Evaluating that decoder in integer fixed-point, rather than
   float, removes the only source of cross-node drift. The basis stays linear, and the decoder stays the
   learned nonlinearity, now deterministic.

[`sinew-mocap/solve`](https://github.com/sinew-mocap/solve) is kept as a reference, not as the decoder. It is
the forward-kinematics and linear-blend-skinning model of the ANNY body (`core/vk_lbs_host.cpp`,
`core/gen/pheno_*.gen.cpp`) that the geometric IR's `tapered_capsule` and anny-to-csg already target. That is
the downstream body stage, which turns joint parameters into skinned geometry, a stage distinct from the
manifold-to-pose decoder. The proof's miniature FK and LBS cite it as the reference for that stage.

The `0x40 loop_keyframes_basis` node therefore splits cleanly, which answers the second open item:

| Field | Carries | Why there |
|---|---|---|
| `loop` | `period_ticks` (`f = 1/period`), `phase` (`p`) | shared with the `logic` basis (spike 5041); one phase clock per node |
| `keyframes` | the FSQ codes of `A = (A0, A1)` per channel, and `L` | they are the per-keyframe payload, and keyframes commit only on a delta |

So `phi = frac(tick / period_ticks + p)`, `Psi_c = A0_c sin(2*pi*phi) + A1_c cos(2*pi*phi)`, with the sine a
frozen fixed-point Taylor reduction. That is the deterministic-trig role `PredictRot.lean`'s CORDIC plays on
the wire; either is bit-exact, and CORDIC is the drop-in when this lands.

## What the proof runs

`phase_decode.cpp` implements the decode twice: an all-integer Q30 form, which is the proposal, and the same
decode in `double` using `std::sin`, `std::cos`, and `std::exp`, which is the planted control. The decoder in
both is the `deconvs` shape: a conv over channels, a fixed-point or floating-point ELU, then a linear map to
joint angles, followed by a small FK and LBS body. `run.sh` builds both under `g++` and `clang++` at `-O0`,
`-O2`, and `-O3 -ffast-math`, and digests the decode over one full loop. The gate is the spike 5004 and 5009
bar: the integer form must be byte-identical across every build, and the float form must not be.

```
integer decode  FP  1baa69742adb193f   (all six builds)
float control   FLT b31f0e1b9f55a64e, 102416dda66139a0, eb53e8cfb2240f5d  (three distinct digests)
PASS: integer decode is build-invariant; float control diverges (control fails, as it must)
```

The float control agrees across `g++` and `clang++` at `-O0` and `-O2`, and diverges only under
`-O3 -ffast-math`, where reassociation and contraction change the result. Run `sh run.sh`. The evidence is in
`evidence/expected-run.txt`.

## Proven and assumed

Proven: the FSQ grid and the frozen-to-integer `deconvs`-shape decoder, through the FK and LBS body, are
deterministic across compilers and optimization levels, including `-ffast-math`, where the float form of the
same decode diverges. The ELU is the decoder's nonlinearity, and its float twin uses `exp`, so the control
exercises the decoder, not only the phase trig. The split of `f`, `p`, and `A` is consistent with "keyframes
commit only on a delta" and "`loop` is shared with the `logic` basis."

Assumed, and out of scope: pose fidelity to trained WalkTheDog motion. No checkpoint was reused; the decoder
weights and the rig here are a miniature stand-in. The open fidelity question is the decoder's form in detail,
its trained weights, and the choice of `L`, so the decode reproduces real motion. The downstream body stage is
`sinew-mocap/solve`, a reference, not the decoder. The proof reuses its FK and LBS formula for the body, not
its baked kernels, which need Vulkan and the baked `soma_pheno.h`.

Per the hidama rule, CI is the evidence; this `run.sh` PASS is a local run, and the differential is the gate
to wire into CI when the spike lands upstream.

## Implied doc edit (applied)

GEOMETRY.md's "two things are not yet settled" note is closed. The decoder is WalkTheDog's learned `deconvs`,
frozen to fixed-point integer and shown deterministic under the cross-compiler differential (spike 5040); the
`loop` carries `{period, p}` and the `keyframes` carry the FSQ codes of `A`. The remaining open item is
fidelity: the decoder's trained weights and the choice of `L`.

# vsrel and KHR_interactivity

vsrel is six primitives with tabling; its standard library provides KHR_interactivity's operations
(std/interactivity.vsrel declares the pure ones, and the words for the rest). This lists every operation of the KHR_interactivity specification
(extensions/2.0/Khronos/KHR_interactivity/Specification.adoc) with how vsrel writes it. A pure operation is a call by
its own name, its inputs in the specification's order or by socket (`name(socket: e)`); a name two categories share
(`eq`) is written in full (`math/eq`, `ref/eq`). There are no infix operators. 13 operations have no vsrel form yet.

vsrel's own forms, which are not operations: `var name = literal` declares a variable; `let name = e` names a node
that several sockets read; `ref "/nodes/5"`, `float3(-1.0, 1.0, 1.0)` and `-2` are inline values; `e.socket` reads
one output of a multi-output operation.

| Operation | vsrel |
|---|---|
| `math/E` | `E()` |
| `math/Pi` | `Pi()` |
| `math/Tau` | `Tau()` |
| `math/Inf` | `Inf()` |
| `math/NaN` | `NaN()` |
| `math/abs` | `abs(a)` |
| `math/sign` | `sign(a)` |
| `math/trunc` | `trunc(a)` |
| `math/floor` | `floor(a)` |
| `math/ceil` | `ceil(a)` |
| `math/round` | `round(a)` |
| `math/fract` | `fract(a)` |
| `math/neg` | `neg(a)` |
| `math/add` | `add(a, b)` |
| `math/sub` | `sub(a, b)` |
| `math/mul` | `mul(a, b)` |
| `math/div` | `div(a, b)` |
| `math/rem` | `rem(a, b)` |
| `math/min` | `min(a, b)` |
| `math/max` | `max(a, b)` |
| `math/clamp` | `clamp(a, b, c)` |
| `math/saturate` | `saturate(a)` |
| `math/mix` | `mix(a, b, c)` |
| `math/smoothStep` | `smoothStep(a, b, c)` |
| `math/eq` | `math/eq(a, b)` |
| `math/lt` | `lt(a, b)` |
| `math/le` | `le(a, b)` |
| `math/gt` | `gt(a, b)` |
| `math/ge` | `ge(a, b)` |
| `math/isNaN` | `isNaN(a)` |
| `math/isInf` | `isInf(a)` |
| `math/select` | `select(condition, a, b)` |
| `math/switch` | `math/switch(selection: s, default: d, 0: a, ...)` (cases from the numbered sockets) |
| `math/random` | `random()` |
| `math/rad` | `rad(a)` |
| `math/deg` | `deg(a)` |
| `math/sin` | `sin(a)` |
| `math/cos` | `cos(a)` |
| `math/tan` | `tan(a)` |
| `math/asin` | `asin(a)` |
| `math/acos` | `acos(a)` |
| `math/atan` | `atan(a)` |
| `math/atan2` | `atan2(a, b)` |
| `math/exp` | `exp(a)` |
| `math/log` | `log(a)` |
| `math/log2` | `log2(a)` |
| `math/log10` | `log10(a)` |
| `math/sqrt` | `sqrt(a)` |
| `math/cbrt` | `cbrt(a)` |
| `math/pow` | `pow(a, b)` |
| `math/length` | `length(a)` |
| `math/normalize` | `normalize(a)` with `.socket` for each output |
| `math/dot` | `dot(a, b)` |
| `math/cross` | `cross(a, b)` |
| `math/rotate2D` | `rotate2D(a, angle)` |
| `math/rotate3D` | `rotate3D(a, rotation)` |
| `math/transform` | `transform(a, b)` |
| `math/slerp` | `slerp(a, b, c)` |
| `math/transpose` | `transpose(a)` |
| `math/determinant` | `determinant(a)` |
| `math/inverse` | `inverse(a)` with `.socket` for each output |
| `math/matMul` | `matMul(a, b)` |
| `math/matCompose` | `matCompose(translation, rotation, scale)` |
| `math/matDecompose` | `matDecompose(a)` with `.socket` for each output |
| `math/quatConjugate` | `quatConjugate(a)` |
| `math/quatMul` | `quatMul(a, b)` |
| `math/quatAngleBetween` | `quatAngleBetween(a, b)` |
| `math/quatFromAxisAngle` | `quatFromAxisAngle(axis, angle)` |
| `math/quatToAxisAngle` | `quatToAxisAngle(a)` with `.socket` for each output |
| `math/quatFromDirections` | `quatFromDirections(a, b)` |
| `math/quatFromUpForward` | `quatFromUpForward(up, forward)` |
| `math/quatFromAngles` | none: its `order` configuration has no vsrel form |
| `math/quatSlerp` | `quatSlerp(a, b, c)` |
| `math/combine2` | `combine2(a, b)` |
| `math/combine3` | `combine3(a, b, c)` |
| `math/combine4` | `combine4(a, b, c, d)` |
| `math/combine2x2` | `combine2x2(a, b, c, d)` |
| `math/combine3x3` | `combine3x3(a, b, c, d, e, f, g, h, i)` |
| `math/combine4x4` | `combine4x4(a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p)` |
| `math/extract2` | `extract2(a)` with `.socket` for each output |
| `math/extract3` | `extract3(a)` with `.socket` for each output |
| `math/extract4` | `extract4(a)` with `.socket` for each output |
| `math/extract2x2` | `extract2x2(a)` with `.socket` for each output |
| `math/extract3x3` | `extract3x3(a)` with `.socket` for each output |
| `math/extract4x4` | `extract4x4(a)` with `.socket` for each output |
| `math/not` | `not(a)` |
| `math/and` | `and(a, b)` |
| `math/or` | `or(a, b)` |
| `math/xor` | `xor(a, b)` |
| `math/asr` | `asr(a, b)` |
| `math/lsl` | `lsl(a, b)` |
| `math/clz` | `clz(a)` |
| `math/ctz` | `ctz(a)` |
| `math/popcnt` | `popcnt(a)` |
| `math/rgbToOkLCh` | `rgbToOkLCh(a)` with `.socket` for each output |
| `math/rgbFromOkLCh` | `rgbFromOkLCh(a)` with `.socket` for each output |
| `ref/eq` | `ref/eq(a, b)` |
| `type/boolToInt` | `boolToInt(a)` |
| `type/boolToFloat` | `boolToFloat(a)` |
| `type/intToBool` | `intToBool(a)` |
| `type/intToFloat` | `intToFloat(a)` |
| `type/floatToBool` | `floatToBool(a)` |
| `type/floatToInt` | `floatToInt(a)` |
| `flow/sequence` | `sequence` with `| goals | goals ...` (the goals after it follow the last arm) |
| `flow/branch` | `branch c` with `| goals` (true) and `| goals` (false) |
| `flow/switch` | `switch s` with `| n: goals` and `| else: goals` |
| `flow/while` | `while c: goals` |
| `flow/for` | none |
| `flow/doN` | none |
| `flow/multiGate` | none |
| `flow/waitAll` | none |
| `flow/throttle` | none |
| `flow/setDelay` | `delay seconds` (its `done` flow; the goals after it) |
| `flow/cancelDelay` | none |
| `variable/get` | the variable's name |
| `variable/set` | `name := e` |
| `variable/interpolate` | none |
| `pointer/get` | `pointer type "/path/[int]/{ref}"` |
| `pointer/set` | `pointer type "/path" := e` |
| `pointer/interpolate` | none |
| `animation/start` | none |
| `animation/stop` | none |
| `animation/stopAt` | none |
| `event/onStart` | `on start:` |
| `event/onTick` | `on tick:` (`timeSinceStart`, `timeSinceLastTick`) |
| `event/stopPropagation` | none |
| `event/receive` | `on name(value type, ...):` |
| `event/send` | `name(a, ...)` as a goal |
| `debug/log` | `log("text {name}")` |
| `event/onSelect` (KHR_node_selectability) | `on select n:` (`selectedNode` in scope) |

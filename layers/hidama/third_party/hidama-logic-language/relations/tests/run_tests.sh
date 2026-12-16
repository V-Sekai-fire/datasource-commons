#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# run_tests.sh <build-dir>: every example from its canonical shrubbery source (examples/*.vsrel) through
# vsrel_to_json -> vkrc -> guest ELF -> FlowRV, compared with the native runtime, with the independent
# answers microKanren gives (examples/*.expected); the derived YAML-LD must read back
# as the same JSON; then the planted defects, each of which must change some output.
#
# <build-dir> holds: vsrel_to_json, yamlld_to_json, vkrc, vkr_native, vkr_flowrv, vkr_guest.elf, and the planted builds
# (compiled from the same sources with VKR_PLANT_NO_SWAP, VKR_PLANT_NO_GC, VKR_PLANT_GC_UNRESOLVED, VKR_PLANT_ANSWER_NEW, VKRC_PLANT_UNTABLED and
# VKRC_PLANT_EMPTY_CHOICE_SUCCEEDS):
# vkr_native_noswap (mplus without its swap), vkr_native_answernew (a stored answer never matches), vkr_native_nogc and vkr_native_gcunresolved (the depth-first search never
# collects; its collection drops bindings), vkrc_untabled (no relation tabled) and vkrc_noguard (an empty flow/choose succeeds, so a failed
# unification guard no longer fails).
set -u
B=$1
# Always test what the sources build now: a failed build is a failed test, never a stale binary.
"$(dirname "$0")/build.sh" "$B" "${FLOWRV_INCLUDE:?set FLOWRV_INCLUDE to hidama-flowrv/include}" "${RVGCC:?set RVGCC to a riscv64 gcc}" "${SLANG_INCLUDE:?set SLANG_INCLUDE to the Slang include directory}" || { echo "relations: the build failed"; exit 1; }
here=$(cd "$(dirname "$0")/.." && pwd); w=$(mktemp -d); fails=0
check() { if [ "$1" = ok ]; then echo "  ok: $2"; else echo "  FAIL: $2"; fails=$((fails + 1)); fi; }
# rejects <message> <command...>: the command fails and says <message>, so a source fails for the reason its check names.
rejects() { local message=$1 output; shift; output=$("$@" 2>&1) && return 1; grep -qF -- "$message" <<< "$output"; }
for y in "$here"/examples/*.vsrel; do
	e=$(basename "$y" .vsrel)
	"$B/vsrel_to_json" "$y" "$w/$e.json" || { check bad "$e: the shrubbery source reads"; continue; }
	"$B/yamlld_to_json" --render "$w/$e.json" "$w/$e.yamlld" && "$B/yamlld_to_json" "$w/$e.yamlld" "$w/$e.back.json"
	check "$(python3 -c 'import json,sys; sys.exit(json.load(open(sys.argv[1])) != json.load(open(sys.argv[2])))' "$w/$e.json" "$w/$e.back.json" && echo ok)" "$e: the derived YAML-LD reads back as the same graph"
	"$B/vkrc" "$w/$e.json" "$w/$e.vkr" && "$B/vkrc" "$w/$e.json" "$B/vkr_guest.elf" "$w/$e.elf" || { check bad "$e: compiles"; continue; }
	"$B/vkr_flowrv" "$w/$e.elf" > "$w/$e.flowrv"; check "$([ $? = 0 ] && echo ok)" "$e: the guest exits cleanly on FlowRV"
	"$B/vkr_native" "$w/$e.vkr" > "$w/$e.native"
	check "$(cmp -s "$w/$e.flowrv" "$w/$e.native" && echo ok)" "$e: FlowRV == native"
	# Compatibility: VSEKAI ops must be lowered or baked; a viewer with KHR_interactivity
	# alone must never be handed a raw relational graph.
	if ! grep -q VSEKAI_interactivity_relations "$w/$e.json"; then
		# A plain program (no VSEKAI ops) runs, unchanged, in a KHR-only viewer.
		"$B/vkrc" --khr-only "$w/$e.json" "$w/$e.khr.vkr" && "$B/vkr_native" "$w/$e.khr.vkr" > "$w/$e.khr"
		check "$([ $? = 0 ] && echo ok)" "$e: runs cleanly with KHR_interactivity alone"
		check "$(cmp -s "$w/$e.khr" "$w/$e.native" && echo ok)" "$e: the same answers as the full run"
	fi
	if grep -q VSEKAI_interactivity_relations "$w/$e.json"; then
		# A relational program must be baked (or lowered) before a KHR-only viewer can run it.
		"$B/vsrel_to_json" --bake "$w/$e.native" "$y" "$w/$e.profile.json" &&
			"$B/vkrc" --khr-only "$w/$e.profile.json" "$w/$e.fb.vkr" && "$B/vkr_native" "$w/$e.fb.vkr" > "$w/$e.fb" &&
			"$B/vkrc" "$w/$e.profile.json" "$w/$e.rel.vkr" && "$B/vkr_native" "$w/$e.rel.vkr" > "$w/$e.rel"
		{ grep -v '^--$' "$w/$e.native"; echo --; } > "$w/$e.fb.want"
		check "$(cmp -s "$w/$e.fb" "$w/$e.fb.want" && echo ok)" "$e: baked, the profile fallback logs the same answers"
		check "$(cmp -s "$w/$e.rel" "$w/$e.native" && echo ok)" "$e: baked, the relational graph runs as before"
	fi
	if [ -f "$here/examples/$e.expected" ]; then check "$(cmp -s "$w/$e.flowrv" "$here/examples/$e.expected" && echo ok)" "$e: the answers microKanren gives"; fi
done
# A tick entry is KHR_interactivity's event/onTick: an untabled resident relation with its outputs in name order
# (timeSinceLastTick, timeSinceStart) and persistent vars.
cat > "$w/tick.vsrel" <<'EOF'
on start:
  var count = 0

on tick:
  count := add(count, 1)
  log("tick {count} {timeSinceLastTick} {timeSinceStart}")
EOF
"$B/vsrel_to_json" "$w/tick.vsrel" "$w/tick.json" &&
	"$B/vkrc" "$w/tick.json" "$w/tick.vkr" &&
	"$B/vkr_native" "$w/tick.vkr" --ticks 4 > "$w/tick.out"
check "$([ $? = 0 ] && echo ok)" "on tick compiles and runs as a resident guest"
check "$(python3 -c '
import json
import struct
import sys

program = open(sys.argv[1], "rb").read()
words = struct.unpack_from("<5I", program)
rel_count, tick_rel = words[1], words[4]
if tick_rel == 0xffffffff or tick_rel == 0 or tick_rel >= rel_count:
    sys.exit(1)
if struct.unpack_from("<I", program, 20 + 12 * tick_rel)[0] & 0x80000000:
    sys.exit(1)
document = json.load(open(sys.argv[2]))
graph = document["extensions"]["KHR_interactivity"]["graphs"][0]
if [d["op"] for d in graph["declarations"]].count("event/onTick") != 1 or graph.get("events"):
    sys.exit(1)
if words[4] != 1 or "VSEKAI_interactivity_relations" in document["extensionsUsed"]:
    sys.exit(1)
print("ok")
' "$w/tick.vkr" "$w/tick.json")" "event/onTick is an untabled tick relation with float inputs, in plain KHR_interactivity"
check "$(python3 -c '
import math
import struct
import sys

def value(token):
    if not token.startswith("f:"):
        sys.exit(1)
    return struct.unpack("<d", struct.pack("<Q", int(token[2:], 16)))[0]

rows = [line.split() for line in open(sys.argv[1]) if line.startswith("tick ")]
if len(rows) != 4 or [int(row[1]) for row in rows] != [1, 2, 3, 4]:
    sys.exit(1)
if not math.isnan(value(rows[0][2])) or value(rows[0][3]) != 0.0:
    sys.exit(1)
for tick, row in enumerate(rows[1:], 1):
    if value(row[2]) != 1.0 / 64.0 or value(row[3]) != tick / 64.0:
        sys.exit(1)
print("ok")
' "$w/tick.out")" "on tick uses Khronos first-tick times and retains state"
"$B/vkrc" "$w/tick.json" "$B/vkr_guest.elf" "$w/tick.elf" && "$B/vkr_flowrv" "$w/tick.elf" --ticks 4 > "$w/tick.flowrv"
check "$(cmp -s "$w/tick.flowrv" "$w/tick.out" && echo ok)" "on tick: FlowRV == native"
# The tick relation follows every relation, even one declared after on tick.
cat > "$w/tick.order.vsrel" <<'EOF'
on start:
  log("start")

on tick:
  log("tick")

relation sample(x):
  x == 1
EOF
"$B/vsrel_to_json" "$w/tick.order.vsrel" "$w/tick.order.json" &&
	"$B/vkrc" "$w/tick.order.json" "$w/tick.order.vkr"
check "$([ $? = 0 ] && python3 -c 'import json,struct,sys; p=open(sys.argv[1],"rb").read(); w=struct.unpack_from("<5I",p); e=json.load(open(sys.argv[2]))["extensions"]["KHR_interactivity"]["graphs"][-1]["events"]; print("ok" if w[4] == len(e) + 1 and w[4] == 2 else "")' "$w/tick.order.vkr" "$w/tick.order.json")" \
	"the tick relation follows relations declared later"
# Planted: each must change an output, or the gate above could not have caught it.
"$B/vkr_native_noswap" "$w/interleave.vkr" > "$w/noswap" 2>&1
check "$(cmp -s "$w/noswap" "$w/interleave.native" || echo ok)" "planted: mplus without its swap changes interleave"
"$B/vkrc_noguard" "$w/appendo.json" "$w/appendo_noguard.vkr" && "$B/vkr_native" "$w/appendo_noguard.vkr" > "$w/noguard"
check "$(cmp -s "$w/noguard" "$w/appendo.native" || echo ok)" "planted: an empty flow/choose that succeeds changes appendo"
"$B/vkrc_untabled" "$w/path_tabled.json" "$w/path_untabled.vkr" && "$B/vkr_native" "$w/path_untabled.vkr" > "$w/untabled" 2>&1
check "$(cmp -s "$w/untabled" "$w/path_tabled.native" || echo ok)" "planted: without tabling, the left-recursive path does not reach its fixpoint"
"$B/vkr_native_answernew" "$w/path_tabled.vkr" > "$w/answernew" 2>&1
check "$(cmp -s "$w/answernew" "$w/path_tabled.native" || echo ok)" "planted: a table whose stored answers never match changes path_tabled"
"$B/vkr_flowrv" "$w/tick.elf" > "$w/tick.noticks"
check "$(cmp -s "$w/tick.noticks" "$w/tick.out" || echo ok)" "planted: a FlowRV host that gives no ticks changes the tick output"
# A loop runs in the memory it keeps: 200,000 iterations in under 2^17 heap words (each kept about 262 words before).
heap=$("$B/vkr_native" "$w/khr_long_loop.vkr" --stats 2>&1 >/dev/null | sed -n 's/.*heap_words \([0-9]*\).*/\1/p')
check "$([ -n "$heap" ] && [ "$heap" -lt 131072 ] && echo ok)" "khr_long_loop: 200,000 iterations in ${heap:-?} heap words, under 2^17"
# A switch in a loop of 400 iterations: about 9,800 heap words read whole, about 126,000 when one guard was read (a choice point left open).
heap=$("$B/vkr_native" "$w/khr_switch_loop.vkr" --stats 2>&1 >/dev/null | sed -n 's/.*heap_words \([0-9]*\).*/\1/p')
check "$([ -n "$heap" ] && [ "$heap" -lt 65536 ] && echo ok)" "khr_switch_loop: a switch's default arm leaves no choice point (${heap:-?} heap words, under 2^16)"
"$B/vkr_native_nogc" "$w/khr_long_loop.vkr" > "$w/nogc" 2>&1
check "$(cmp -s "$w/nogc" "$w/khr_long_loop.native" || echo ok)" "planted: a depth-first search that never collects runs out of heap on khr_long_loop"
"$B/vkr_native_gcunresolved" "$w/khr_long_loop.vkr" > "$w/gcunresolved" 2>&1
check "$(cmp -s "$w/gcunresolved" "$w/khr_long_loop.native" || echo ok)" "planted: a collection that drops bindings changes khr_long_loop"
# The kernel's unify (Lean -> Slang -> C++) against microKanren's recursive unify, and its planted defect.
g++ -std=c++17 -O2 -w -I"$SLANG_INCLUDE" "$here/tests/unify_differential.cpp" -o "$w/unify_diff"
check "$("$w/unify_diff" > /dev/null && echo ok)" "the kernel's unify agrees with microKanren's unify"
check "$("$w/unify_diff" --plant > /dev/null || echo ok)" "planted: unify taking a pair's rest first changes the substitution"
# The differential search over random programs (relations/witness, built with `lake build` there), when built.
if [ -x "$here/witness/.lake/build/bin/relations_witness" ]; then
	check "$("$here/witness/.lake/build/bin/relations_witness" differential "$B" > "$w/witness" 2>&1 && echo ok)" "plausible-witness-dag finds no program where native and FlowRV differ"
fi
	# The language restriction: a switch must cover the no-matching case with | else.
	src="$w/switch.vsrel"
	{ echo "on start:"; echo "  var i = 1"; echo "  switch i"; 	echo "  | 1: log(\"one\")"; echo "  | else: log(\"other\")"; } > "$src"
		check "$("$B/vsrel_to_json" "$src" "$w/switch.json" >/dev/null 2>&1 && echo ok)" "switch with | else compiles"
	{ echo "on start:"; echo "  var i = 1"; echo "  switch i"; 	echo "  | 1: log(\"one\")"; } > "$w/switch.noelse.vsrel"
		check "$(rejects "a switch must have | else" "$B/vsrel_to_json" "$w/switch.noelse.vsrel" "$w/noelse.json" && echo ok)" "switch without | else fails"
# --- distinct names (gate: each must be unique in its scope)
	# a relation's parameter names must be distinct
	{ echo "relation f(a, a):"; echo "  conde"; echo "  | a == 1"; echo ""; 	echo "run (q):"; echo "  f(q, q)"; } > "$w/dupparam.vsrel"
		check "$(rejects "parameter names in a relation must be distinct" "$B/vsrel_to_json" "$w/dupparam.vsrel" "$w/dupparam.json" && echo ok)" "relation duplicate parameter fails"
	# run's query variable names must be distinct
	{ echo "relation g(q):"; echo "  q == 1"; echo ""; echo "run (x, x):"; echo "  g(x)"; } > "$w/dupquery.vsrel"
	check "$(rejects "query variable names in run must be distinct" "$B/vsrel_to_json" "$w/dupquery.vsrel" "$w/dupquery.json" && echo ok)" "run duplicate query variable fails"
	# a KHR var must be declared once
	{ echo "on start:"; echo "  var i = 1"; 	echo "  var i = 2"; echo "  log(\"i = {i}\")"; } > "$w/dupvar.vsrel"
		check "$(rejects "var i is declared twice" "$B/vsrel_to_json" "$w/dupvar.vsrel" "$w/dupvar.json" && echo ok)" "var declared twice fails"
	# a fresh name must not shadow a parameter or a KHR var
	{ echo "relation g(p):"; echo "  conde"; echo "  | fresh (p):"; echo "      g2(p)"; echo ""; echo "relation g2(p):"; echo "  conde"; echo "  | p == 1"; echo ""; echo "run (q):"; echo "  g(q)"; } > "$w/shadowp.vsrel"
	check "$(rejects "fresh variable p shadows a parameter or KHR variable" "$B/vsrel_to_json" "$w/shadowp.vsrel" "$w/shadowp.json" && echo ok)" "fresh shadowing a parameter fails"
	{ echo "on start:"; echo "  var i = 1"; echo "  conde"; 	echo "  | fresh (i):"; echo "      log(\"i = {i}\")"; } > "$w/shadowv.vsrel"
		check "$(rejects "fresh variable i shadows a parameter or KHR variable" "$B/vsrel_to_json" "$w/shadowv.vsrel" "$w/shadowv.json" && echo ok)" "fresh shadowing a KHR var fails"
	# a switch case label must be distinct
	{ echo "on start:"; echo "  var i = 1"; echo "  switch i"; 	echo "  | 1: log(\"a\")"; echo "  | 1: log(\"b\")"; echo "  | else: log(\"c\")"; } > "$w/dupcase.vsrel"
		check "$(rejects "case 1 is defined twice" "$B/vsrel_to_json" "$w/dupcase.vsrel" "$w/dupcase.json" && echo ok)" "switch duplicate case label fails"
	# a switch may have at most one else
	{ echo "on start:"; echo "  var i = 1"; echo "  switch i"; 	echo "  | 1: log(\"a\")"; echo "  | else: log(\"b\")"; echo "  | else: log(\"c\")"; } > "$w/dupelse.vsrel"
		check "$(rejects "a switch has at most one else" "$B/vsrel_to_json" "$w/dupelse.vsrel" "$w/dupelse.json" && echo ok)" "switch two | else fails"
	# Purity: a relation must be pure (no side effects), since every relation is tabled.
	{ echo "relation g(a):"; echo "  conde"; echo "  | log(\"x\")"; echo ""; echo "run (q):"; echo "  g(q)"; } > "$w/impure.vsrel"
	"$B/vsrel_to_json" "$w/impure.vsrel" "$w/impure.json" >/dev/null 2>&1
	check "$(rejects "a relation must be pure" "$B/vkrc" "$w/impure.json" "$w/impure.vkr" && echo ok)" "a relation reaching log() is rejected (purity)"
	# And a pure relation must pass.
	{ echo "relation g(a):"; echo "  conde"; echo "  | a == 1"; echo ""; echo "run (q):"; echo "  g(q)"; } > "$w/pure.vsrel"
	"$B/vsrel_to_json" "$w/pure.vsrel" "$w/pure.json" >/dev/null 2>&1
	check "$("$B/vkrc" "$w/pure.json" "$w/pure.vkr" >/dev/null 2>&1 && echo ok)" "a pure relation compiles"
rm -rf "$w"
[ $fails = 0 ] && echo "relations: all checks passed" || { echo "relations: $fails failed"; exit 1; }

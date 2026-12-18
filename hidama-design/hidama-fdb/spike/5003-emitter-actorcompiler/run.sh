#!/usr/bin/env bash
# RFD66606-5003 (U2) apparatus. Validates that the Flow actor compiler accepts the four
# emitter-output "sugars" (await->wait, retry->status loop, choose->select, handle-FFI), and
# that the fork's PYTHON compiler (flow/actorcompiler_py) is at parity with its C# compiler
# (flow/actorcompiler). The port's own parity.sh is the CI oracle over the whole tree; this
# is the spike-scale version over the probes here, and -- like parity.sh -- it takes BOTH
# compilers from the SAME ref so the comparison is honest.
#
#   FORK : datasource-foundationdb fork checkout (any branch; we read a ref, not the worktree)
#          default: $HOME/fire/1-transport/meshing-pen/6-datasource/foundationdb
#   REF  : the ref carrying flow/actorcompiler_py. default: v-sekai-fire/main (>= 865819b29)
# Needs: git, mono+mcs, python3. No FDB build required.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FORK="${FORK:-$HOME/fire/1-transport/meshing-pen/6-datasource/foundationdb}"
REF="${REF:-v-sekai-fire/main}"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT

echo "== extract both compilers from $REF =="
git -C "$FORK" archive "$REF" flow/actorcompiler flow/actorcompiler_py | tar -x -C "$work" || exit 1

echo "== build the C# actorcompiler (parity reference) with mcs =="
mcs -out:"$work/actorcompiler.exe" "$work"/flow/actorcompiler/{ActorCompiler,ActorParser,ParseTree,Program}.cs || exit 1

cs(){ mono "$work/actorcompiler.exe" "$1" "$2"; }                  # C# compiler
py(){ ( cd "$work" && python3 -m flow.actorcompiler_py "$1" "$2" ); } # Python port
# strip the output path that `#line N "path"` legitimately embeds, so same content / different name matches
norm(){ sed -E 's/#line ([0-9]+) ".*"/#line \1 "OUT"/' "$1"; }

fail=0
echo; echo "== parity on the good probes (expect byte-identical after #line normalization) =="
for p in emit_ok emit_return_in_loop; do
  cs "$here/$p.actor.cpp" "$work/$p.cs.g.cpp" >/dev/null 2>&1; e1=$?
  py "$here/$p.actor.cpp" "$work/$p.py.g.cpp" >/dev/null 2>&1; e2=$?
  d=$(diff <(norm "$work/$p.cs.g.cpp") <(norm "$work/$p.py.g.cpp") 2>/dev/null | grep -cE '^[<>]')
  if [ "$e1" = 0 ] && [ "$e2" = 0 ] && [ "$d" = 0 ]; then echo "  [PASS] $p: C# exit=$e1 Python exit=$e2, outputs byte-identical";
  else echo "  [FAIL] $p: C# exit=$e1 Python exit=$e2, real diff lines=$d"; fail=1; fi
done

echo; echo "== both compilers reject the malformed probe with FAC1000 =="
cs "$here/emit_bad.actor.cpp" "$work/emit_bad.cs.g.cpp" >"$work/cs.err" 2>&1; e1=$?
py "$here/emit_bad.actor.cpp" "$work/emit_bad.py.g.cpp" >"$work/py.err" 2>&1; e2=$?
if [ "$e1" != 0 ] && [ "$e2" != 0 ] && grep -q 'FAC1000' "$work/cs.err" && grep -q 'FAC1000' "$work/py.err"; then
  echo "  [PASS] emit_bad: both exit non-zero with FAC1000"
  echo "    C#    : $(grep -o 'error FAC1000:.*' "$work/cs.err")"
  echo "    Python: $(grep -o 'error FAC1000:.*' "$work/py.err")"
else echo "  [FAIL] emit_bad: C# exit=$e1 Python exit=$e2 (expected both non-zero + FAC1000)"; fail=1; fi

echo; [ "$fail" = 0 ] && echo "U2 SPIKE PASSED" || echo "U2 SPIKE FAILED"
exit "$fail"

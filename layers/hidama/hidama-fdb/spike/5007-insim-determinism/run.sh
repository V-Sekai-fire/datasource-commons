#!/usr/bin/env bash
# RFD66606-5007 — in-sim BUGGIFY determinism. The FoundationDB simulator runs HidamaWorkload
# bit-deterministically per seed: the Unseed reproduces across two runs of a seed and differs
# across seeds. This is the foundation the whole architecture rests on (the engine runs under
# fdbserver -r simulation), re-validated on a locally built fdbserver.
#
#   FDBSERVER : a fdbserver built from the fork with HidamaWorkload (fdbserver/workloads/Hidama.actor.cpp).
#               default: $HOME/fire/1-transport/meshing-pen/6-datasource/foundationdb/build/bin/fdbserver
#   TOML      : the test spec (testName must equal the workload NAME). default: this repo's docs/sim/Hidama.toml
# Build recipe for the fdbserver (FDB 7.3 on Fedora 44 / clang 22), see README.md.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FDBSERVER="${FDBSERVER:-$HOME/fire/1-transport/meshing-pen/6-datasource/foundationdb/build/bin/fdbserver}"
TOML="${TOML:-$here/../../docs/sim/Hidama.toml}"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
[ -x "$FDBSERVER" ] || { echo "no fdbserver at $FDBSERVER (build it first, see README)"; exit 2; }

run(){ local seed=$1 d="$work/$2"; mkdir -p "$d"; ( cd "$d" && "$FDBSERVER" -r simulation -f "$TOML" -s "$seed" -b on >out.txt 2>&1 ); grep -oE 'Unseed: *-?[0-9]+' "$d/out.txt" | head -1 | grep -oE '\-?[0-9]+'; }
fail=0; declare -A U
for seed in 12345 99999; do
  a=$(run "$seed" "s${seed}a"); b=$(run "$seed" "s${seed}b"); U[$seed]=$a
  if [ -n "$a" ] && [ "$a" = "$b" ]; then echo "  [PASS] seed $seed -> Unseed $a (reproduced across two runs)";
  else echo "  [FAIL] seed $seed -> run1='$a' run2='$b'"; fail=1; fi
done
if [ -n "${U[12345]:-}" ] && [ "${U[12345]:-}" != "${U[99999]:-}" ]; then echo "  [PASS] different seeds -> different interleaving (${U[12345]} vs ${U[99999]})";
else echo "  [FAIL] seeds did not diverge"; fail=1; fi
echo; [ "$fail" = 0 ] && echo "IN-SIM DETERMINISM PASSED" || echo "IN-SIM DETERMINISM FAILED"
exit "$fail"

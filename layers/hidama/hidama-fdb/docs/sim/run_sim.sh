#!/usr/bin/env bash
# Run HidamaWorkload under the deterministic simulator for a (label, seed).
# Usage: run_sim.sh <label> <seed>
set -uo pipefail
SP=/tmp/claude-1000/-home-fire/06711441-e508-42fb-a4fc-879770e84fd5/scratchpad/hidama-spike
FDBSERVER=$SP/bld/bin/fdbserver
TOML=$SP/Hidama.toml
label=$1; seed=$2
dir=$SP/sim_$label
rm -rf "$dir"; mkdir -p "$dir"
cd "$dir"
"$FDBSERVER" -r simulation -f "$TOML" -s "$seed" -b on > "$dir/out.txt" 2>&1
echo "exit=$? label=$label seed=$seed"
grep -E 'Unseed:|tests passed|tests failed' "$dir/out.txt" | sed "s/^/[$label] /"
grep -c 'HidamaChecked' "$dir"/trace.*.xml 2>/dev/null | head -1 | sed "s/^/[$label] HidamaChecked trace events: /"

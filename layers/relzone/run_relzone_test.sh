#!/usr/bin/env bash
# RZ.0 gate: compile and run the RelZone causal-provenance core in isolation
# (VClock, RelReplica, the data-driven owner-range authority). No FDB, no
# cluster, seconds to run. PASS = the test exits 0 with its planted controls all
# firing; a control that cannot fail would make the gate blind, so the test
# asserts each one in the same run.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
out="$(mktemp -d)/relzone_test"
cxx="${CXX:-g++}"

"$cxx" -std=c++20 -Wall -Wextra -Werror -O2 "$here/relzone_test.cpp" -o "$out"
"$out"

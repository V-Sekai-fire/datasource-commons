#!/usr/bin/env bash
# build.sh <out-dir> -- build the spike-5035 harnesses with the compiler and libc netphysd is built
# with (Nix GCC 16.2.0 over glibc 2.44; a musl build of tick_cost ran 10-15 % faster, so the glibc one
# is the faithful one). tick_cost and seed_players include the fork's headers; commit_ceiling and
# seed_players link the fork's libfdb_c 8.0 (API 800).
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
out="${1:?usage: build.sh <out-dir>}"
fork="${FORK:?set FORK to a V-Sekai-fire/datasource-foundationdb checkout at 9bae96a or later}"
gcc_bin="${GCC_BIN:-/nix/store/ifybrwbk9v444cbc1nw2w40l7dfkxpjd-gcc-wrapper-16.2.0/bin}"
fdb_c="${FDB_C:-/nix/store/qj0wrsv1523h4h5x1a3sspd6v3k2f4c3-foundationdb-vsekai-8.0.1}"
mkdir -p "$out"
"$gcc_bin/g++" -O3 -DNDEBUG -std=c++20 -I"$fork" -I"$fork/contrib/fz/src/transport" \
	-o "$out/tick_cost" "$here/tick_cost.cpp"
"$gcc_bin/gcc" -O2 -std=c11 -Wall -Wextra -D_GNU_SOURCE -I"$fdb_c/include" \
	-o "$out/commit_ceiling" "$here/commit_ceiling.c" -L"$fdb_c/lib" -lfdb_c -lpthread -Wl,-rpath,"$fdb_c/lib"
"$gcc_bin/g++" -O2 -std=c++20 -I"$fork" -I"$fdb_c/include" \
	-o "$out/seed_players" "$here/seed_players.cpp" -L"$fdb_c/lib" -lfdb_c -lpthread -Wl,-rpath,"$fdb_c/lib"
echo "built tick_cost, commit_ceiling and seed_players in $out"

#!/bin/sh
# Fetch the netphysd headers the kernel hosts include, at the pinned datasource-foundationdb commit, into <dir>.
#   fetch-netphys-headers.sh <dir>
# Follows each header's own quoted includes, so only the files the guest reads come down.
set -eu
COMMIT=2ba4f95d61ae5bc328d233955c81becee62fc7ff
BASE=https://raw.githubusercontent.com/V-Sekai-fire/datasource-foundationdb/$COMMIT
DIR=$1
ROOT=$(cd "$(dirname "$0")/.." && pwd)
todo=$(grep -ho '"fdbserver/netphys/[^"]*"' "$ROOT"/guest/*.cpp "$ROOT"/guest/*.h | tr -d '"' | sort -u)
seen=""
while [ -n "$todo" ]; do
  next=""
  for h in $todo; do
    case " $seen " in *" $h "*) continue ;; esac
    seen="$seen $h"
    mkdir -p "$DIR/$(dirname "$h")"
    curl -fsSL "$BASE/$h" -o "$DIR/$h"
    # quoted includes: rooted at fdbserver/, or relative to the header's own directory
    for i in $(sed -n 's/^[[:space:]]*#[[:space:]]*include[[:space:]]*"\([^"]*\)".*/\1/p' "$DIR/$h"); do
      case $i in fdbserver/*) next="$next $i" ;; *) next="$next $(dirname "$h")/$i" ;; esac
    done
  done
  todo=$(echo $next | tr ' ' '\n' | sort -u)
done
echo "netphys headers at $COMMIT:$seen"

#!/usr/bin/env bash
# Hands the programs corpus's large blob to desync itself. `desync make` must cut it at the spec's
# boundaries and write the spec's caibx byte for byte; desync must read the spec's chunk store; and it
# must refuse the planted caibx, whose first end offset is one byte late.
set -euo pipefail
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
(cd domain/spec && lake exe store-desync-export "$work")
cd "$work"
sizes=$(cat chunk-sizes)

mkdir made store
desync make -m "$sizes" -s made made.caibx content.bin
cmp made.caibx spec.caibx

# desync's local store path rule: <first 4 hex digits of id>/<id>.cacnk, zstd-compressed.
for plain in plain/*/*; do
  id=$(basename "$plain")
  mkdir -p "store/${id:0:4}"
  zstd -q -3 "$plain" -o "store/${id:0:4}/$id.cacnk"
done
diff <(cd made && find . -name '*.cacnk' | sort) <(cd store && find . -name '*.cacnk' | sort)

desync verify -s store
desync extract -s store spec.caibx extracted.bin
cmp extracted.bin content.bin
if desync extract -s store planted.caibx planted.bin 2> planted.log; then
  echo "::error::desync accepted the planted caibx with an end offset one byte late"
  exit 1
fi
grep -q "unexpected size for chunk" planted.log || { cat planted.log; echo "::error::desync refused the planted caibx for another reason"; exit 1; }
echo "desync $(desync --version | awk '{print $3}'): spec caibx matches desync make, the spec's chunk store extracts, the planted offset is refused"

# Vendored MMO-challenge rules — provenance

These four files are the exact competition rules, copied **byte-for-byte** so the tidepool-fire
referee has a committed oracle that cannot drift from under it. They are the authority; our
interpretation of them is in [`../INTERPRETATIONS.md`](../INTERPRETATIONS.md).

## Source

- Challenge: `arjaythedev/mmo-server-challenge` ("the MMO server challenge").
- Vendored from our fork **`V-Sekai-fire/mmo-server-challenge`**
  (`https://github.com/V-Sekai-fire/mmo-server-challenge`).
- Commit **`1201febe3a1dcc83c35cb13dd482b8b046c80fa4`** (`1201feb`), authored 2026-12-11.

## Files

| Vendored file | Upstream path | Bytes | SHA-256 |
|---|---|---|---|
| `CORE.md`     | `docs/CORE.md`     | 23028 | `e8332894a6d83706635c6e743c9f774d42d55d9746b809924425196f7a6a3f0b` |
| `PROTOCOL.md` | `docs/PROTOCOL.md` | 13689 | `39892f48fba4fb8557c417c0aaa1455ccfb07ec3d51ed1ceb11e75870daa4cdd` |
| `core.json`   | `data/core.json`   | 1145  | `1e2ecbd5955cc4b29caa7d219a117cf4cfc2b0f934b2e777f0ecc61ba676e3f8` |
| `PRD.md`      | `PRD.md`           | 25997 | `16cfd609b349961c7385faae2074a97ef0118f34760795c3df73206ec5382d7c` |

`core.json` is the USE-odds oracle; it is byte-identical to `tidepool-fire/data/core.json`, which the
server and the `tidepool_bot` referee load at runtime.

## Licence

Upstream is **MIT**, Copyright (c) 2026 Arjay McCandless. These four files keep that licence and that
copyright; they are third-party content vendored for reference and are **not** covered by the
FoundationDB fork's Apache-2.0 header convention. Do not edit them — to update, re-copy from a newer
upstream commit and bump the table above.

## Regenerate / re-verify

From a checkout of the challenge at the pinned commit (here `/home/setup/src/mmo-server-challenge`):

```bash
SRC=/home/setup/src/mmo-server-challenge
DST=design/tidepool-fire/rules
cp -p "$SRC/docs/CORE.md" "$SRC/docs/PROTOCOL.md" "$DST"/
cp -p "$SRC/data/core.json" "$DST"/
cp -p "$SRC/PRD.md" "$DST"/

# verify against the pinned commit (prints OK for each)
for p in docs/CORE.md:CORE.md docs/PROTOCOL.md:PROTOCOL.md data/core.json:core.json PRD.md:PRD.md; do
  git -C "$SRC" show "1201feb:${p%%:*}" | cmp -s - "$DST/${p##*:}" && echo "OK ${p##*:}" || echo "DIFF ${p##*:}"
done
```

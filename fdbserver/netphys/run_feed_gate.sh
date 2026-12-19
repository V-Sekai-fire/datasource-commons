#!/usr/bin/env bash
# run_feed_gate.sh -- the island feed gate: prove that netphysd's EntityPacket STATE feed reaches a
# connected WebTransport client, and that the client's GRAB commits to the authority. This is the one
# end-to-end check that runs a live netphysd and a live client together; every other netphys CI step
# either boot-tests netphysd alone or self-tests a client against a loopback stub, so the island->client
# WebTransport loop is otherwise unproven.
#
# The stack, all on loopback, the way run_local.sh brings it up but from the flake's hermetic outputs:
#   1. a fresh single-node fork-8.0 FoundationDB cluster (a NON-weftspun port; 4700 is the live cluster).
#   2. seed.cpp: the content-addressed AVBD guest ELF, one island's 16-cube world, and the REBAC grab
#      grants (players 101 and 202 may_grab cube in the seeded zone).
#   3. netphysd: loads+steps the real world from FDB and serves WebTransport on :7443 (MTLS=0, the
#      browser-facing pin-only path -- the client pins the server leaf from the shared cert dir).
#   4. netphys_loadclient run: one granted bot (player 101) GRABs cubes, streams their poses, and counts
#      the feed. The feed's cube packets (classOwner high byte == CLASS_PROP, heartbeats excluded) are
#      what the authority broadcast back over the edge.
#
# PASS: the granted bot commits its grabs AND sees its own cubes fed back --
#   grabs_committed > 0  (the GRAB reached the authority and committed to FDB)
#   held_entities  > 0   (the bot holds cubes the authority acknowledged)
#   held_feed_hz_mean > 0 (those held cubes' authoritative STATE came back over WebTransport)
#
# PLANTED CONTROL (must fail in the same run): the SAME live stack, same transport, an UNGRANTED player
# (--player-base 1000, which seed.cpp grants nothing). Its grabs are refused, so grabs_committed == 0 and
# held_entities == 0: the assertion must not pass. A control that passed would mean the check was reading
# mere connectivity (or heartbeats, or other cubes falling under gravity), not the grab-commit-and-feed
# loop it claims to prove.
#
# Binaries come from the flake by default; override any of FDB_SERVER/FDB_CLI/SEED/NETPHYSD/LOADCLIENT/
# GUEST_ELF with a path (CI points them at its result-* symlinks so it does not build twice). The work
# dir is the first argument (CI passes "$RUNNER_TEMP/feed-gate"); it defaults under this job's tmp.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
WORK="${1:-${CLAUDE_JOB_DIR:-/tmp}/tmp/feed-gate}"
FDB_PORT="${FDB_PORT:-4803}" # NOT 4700 (weftspun), 4801 (run_local), 4802 (routing gate), 8200 (bao)
NETPHYSD_UDP_PORT="${NETPHYSD_UDP_PORT:-7443}"
NETPHYSD_HASH_PORT_="${NETPHYSD_HASH_PORT_:-7444}"
ZONE="${ZONE:-7777}"
GRANTED_PLAYER="${GRANTED_PLAYER:-101}"   # seed.cpp grants may_grab to 101 and 202
UNGRANTED_PLAYER="${UNGRANTED_PLAYER:-1000}" # the control: seed.cpp grants this nothing
ENTITIES="${ENTITIES:-8}"                 # <= the 16 seeded cubes, grabbed from --first-gid 1
RUN_SECONDS="${RUN_SECONDS:-20}"

# Resolve a flake output to its store path once, unless the caller overrode the binary with a path.
nf() { nix build --extra-experimental-features 'nix-command flakes' --no-link --print-out-paths "$REPO#$1" 2>/dev/null; }
FDB_SERVER="${FDB_SERVER:-$(nf fdbserver)/bin/fdbserver}"
FDB_CLI="${FDB_CLI:-$(nf fdbcli)/bin/fdbcli}"
SEED="${SEED:-$(nf seed)/bin/seed}"
NETPHYSD="${NETPHYSD:-$(nf netphysd)/bin/netphysd}"
LOADCLIENT="${LOADCLIENT:-$(nf netphys-loadclient)/bin/netphys_loadclient}"
GUEST_ELF="${GUEST_ELF:-$(nf avbd-guest)/share/cube.elf}"
for bin in "$FDB_SERVER" "$FDB_CLI" "$SEED" "$NETPHYSD" "$LOADCLIENT"; do
	[ -x "$bin" ] || { echo "FEED_GATE_FAIL (not executable: $bin)" >&2; exit 2; }
done
[ -f "$GUEST_ELF" ] || { echo "FEED_GATE_FAIL (no guest ELF: $GUEST_ELF)" >&2; exit 2; }

# The fork's 8.0 binaries, not an upstream fdbcli on PATH: the protocol is B080.
case "$("$FDB_SERVER" --version)" in *"FoundationDB 8.0"*) ;; *) echo "FEED_GATE_FAIL (fdbserver is not 8.0)" >&2; exit 1 ;; esac
case "$("$FDB_CLI" --version)" in *"FoundationDB CLI 8.0"*) ;; *) echo "FEED_GATE_FAIL (fdbcli is not 8.0)" >&2; exit 1 ;; esac

CLUSTER="$WORK/fdb.cluster"
FDB_PID=""
NETPHYSD_PID=""
cleanup() {
	local status=$?
	trap - EXIT INT TERM
	[ -n "$NETPHYSD_PID" ] && kill -0 "$NETPHYSD_PID" 2>/dev/null && kill "$NETPHYSD_PID" 2>/dev/null || true
	[ -n "$FDB_PID" ] && kill -0 "$FDB_PID" 2>/dev/null && kill "$FDB_PID" 2>/dev/null || true
	[ -n "$NETPHYSD_PID" ] && wait "$NETPHYSD_PID" 2>/dev/null || true
	[ -n "$FDB_PID" ] && wait "$FDB_PID" 2>/dev/null || true
	exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

rm -rf "$WORK"
mkdir -p "$WORK/data" "$WORK/logs" "$WORK/certs"
chmod 700 "$WORK/certs"

# 1. a fresh single-node fork-8.0 cluster.
echo "cube:cubeworld@127.0.0.1:$FDB_PORT" > "$CLUSTER"
"$FDB_SERVER" -p "127.0.0.1:$FDB_PORT" -C "$CLUSTER" -d "$WORK/data" -L "$WORK/logs" > "$WORK/fdbserver.out" 2>&1 &
FDB_PID=$!
sleep 3
"$FDB_CLI" -C "$CLUSTER" --exec 'configure new single ssd' --timeout 30
sleep 2

# 2. seed the island: guest ELF (content-addressed), the 16-cube world, the REBAC grab grants.
SEED_ZONES="$ZONE" "$SEED" "$CLUSTER" "$GUEST_ELF"

# 3. netphysd: eagerly owns the single zone (LEASE=0), steps the real world, serves WebTransport.
head -c32 /dev/urandom | base64 -w0 > "$WORK/certs/ca-seed.b64"
chmod 600 "$WORK/certs/ca-seed.b64"
NETPHYSD_CLUSTER_FILE="$CLUSTER" \
NETPHYSD_GUEST_SHA="$(sha256sum "$GUEST_ELF" | cut -d' ' -f1)" \
NETPHYSD_CERT_DIR="$WORK/certs" NETPHYSD_CA_SEED_FILE="$WORK/certs/ca-seed.b64" \
NETPHYSD_ZONE="$ZONE" NETPHYSD_PORT="$NETPHYSD_UDP_PORT" NETPHYSD_HASH_PORT="$NETPHYSD_HASH_PORT_" \
NETPHYSD_MTLS=0 \
	"$NETPHYSD" > "$WORK/netphysd.out" 2>&1 &
NETPHYSD_PID=$!
for attempt in $(seq 1 30); do
	grep -Fqs 'serving WebTransport' "$WORK/netphysd.out" && break
	kill -0 "$NETPHYSD_PID" 2>/dev/null || { echo "FEED_GATE_FAIL (netphysd exited early)"; cat "$WORK/netphysd.out"; exit 1; }
	[ "$attempt" -eq 30 ] && { echo "FEED_GATE_FAIL (netphysd never served WebTransport)"; cat "$WORK/netphysd.out"; exit 1; }
	sleep 1
done

# A loadclient run prints one JSON line on stdout; parse the fields, do not trust its exit code alone.
run_client() { # player-base -> prints the JSON summary line
	# The ungranted control exits non-zero (its grabs are refused) but still prints its JSON summary
	# first; the verdict is read from that summary, not the exit code, so do not let set -e / pipefail
	# abort the run here.
	{ "$LOADCLIENT" run --cert-dir "$WORK/certs" --port "$NETPHYSD_UDP_PORT" --zone "$ZONE" \
		--sessions 1 --entities "$ENTITIES" --player-base "$1" --seconds "$RUN_SECONDS" \
		--server-name server.fdb.fabric.internal || true; } | tail -n 1
}
# field <json> <name> -> the numeric value (0 if absent), via a strict stdlib-only parse.
field() { printf '%s' "$1" | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get(sys.argv[1],0))' "$2"; }

echo "== PASS run: granted player $GRANTED_PLAYER =="
pass_json="$(run_client "$GRANTED_PLAYER")"
echo "$pass_json"
pass_grabs="$(field "$pass_json" grabs_committed)"
pass_held="$(field "$pass_json" held_entities)"
pass_hz="$(field "$pass_json" held_feed_hz_mean)"

echo "== CONTROL run (must fail the same assertion): ungranted player $UNGRANTED_PLAYER =="
ctrl_json="$(run_client "$UNGRANTED_PLAYER")"
echo "$ctrl_json"
ctrl_grabs="$(field "$ctrl_json" grabs_committed)"
ctrl_held="$(field "$ctrl_json" held_entities)"

assert_pos() { awk -v v="$1" 'BEGIN{exit !(v+0 > 0)}'; }
assert_zero() { awk -v v="$1" 'BEGIN{exit !(v+0 == 0)}'; }

ok=1
assert_pos "$pass_grabs" || { echo "FAIL: granted player committed no grabs ($pass_grabs)"; ok=0; }
assert_pos "$pass_held"  || { echo "FAIL: granted player held no entities ($pass_held)"; ok=0; }
assert_pos "$pass_hz"    || { echo "FAIL: granted player's held cubes were not fed back ($pass_hz Hz)"; ok=0; }
# The control proves the assertion is not reading mere connectivity: an ungranted player must not pass it.
assert_zero "$ctrl_grabs" || { echo "CONTROL LEAK: ungranted player committed grabs ($ctrl_grabs)"; ok=0; }
assert_zero "$ctrl_held"  || { echo "CONTROL LEAK: ungranted player held entities ($ctrl_held)"; ok=0; }

if [ "$ok" = 1 ]; then
	echo "FEED_GATE_PASS (granted bot grabbed, committed and saw its cubes fed back over WebTransport; ungranted control saw none)"
	exit 0
fi
echo "FEED_GATE_FAIL"
exit 1

#!/usr/bin/env bash
# node_under_test.sh start <zone> <cubes> <one|two|shared> | stop | pid
# One netphysd (the lab's pinned binary, fork 9bae96a) on 127.0.0.1:7483 (WebTransport) and :7484
# (discovery), serving one zone against the lab's FDB, with netphysd's lab environment (lease, ghost op
# log, debug log) as lab/node.sh sets it. Sizes: one = taskset to one core, two = two cores, shared = one
# core under CPUQuota=6.25% with CPUQuotaPeriodSec=80ms (models the host's shared-cpu-1x; its burst is not emulated).
# Runs as the user unit t5-netphysd; its stderr is in the journal.
set -euo pipefail
state="${T5_STATE:-$HOME/.local/state/t5-sizing}"
netphysd="${T5_NETPHYSD:-/nix/store/idpcwkydxz34lh74df57lz3cnncpna6f-foundationdb-vsekai-netphysd-8.0.1/bin/netphysd}"
guest="${T5_GUEST:-$HOME/.local/state/hidama-lab/pinned/mjc_world_guest.elf}"
lab_cluster="${T5_LAB_CLUSTER:-$HOME/.local/state/hidama-lab/tools/fdb.cluster}"
unit=t5-netphysd
one_core="${T5_ONE_CORE:-7}"
two_cores="${T5_TWO_CORES:-6,7}"

case "${1:?usage: node_under_test.sh start <zone> <cubes> <one|two|shared> | stop | pid}" in
start)
	zone="${2:?zone}"
	cubes="${3:?cubes}"
	size="${4:?size}"
	mkdir -p "$state/certs"
	chmod 700 "$state/certs"
	cp "$lab_cluster" "$state/fdb.cluster"
	[ -s "$state/ca-seed.b64" ] || head -c32 /dev/urandom | base64 -w0 >"$state/ca-seed.b64"
	chmod 600 "$state/ca-seed.b64"
	properties=(--nice=10 -p CPUWeight=20)
	case "$size" in
	one) cpus="$one_core" ;;
	two) cpus="$two_cores" ;;
	shared)
		cpus="$one_core"
		properties+=(-p CPUQuota=6.25% -p CPUQuotaPeriodSec=80ms)
		;;
	*)
		echo "node_under_test.sh: size must be one, two or shared" >&2
		exit 64
		;;
	esac
	systemctl --user reset-failed "$unit" 2>/dev/null || true
	systemd-run --user --quiet --unit="$unit" "${properties[@]}" --working-directory="$state" \
		-E NETPHYSD_CLUSTER_FILE="$state/fdb.cluster" \
		-E NETPHYSD_GUEST_SHA="$(sha256sum "$guest" | cut -d' ' -f1)" \
		-E NETPHYSD_CERT_DIR="$state/certs" \
		-E NETPHYSD_CA_SEED_FILE="$state/ca-seed.b64" \
		-E NETPHYSD_ZONES="$zone" \
		-E NETPHYSD_CUBE_COUNT="$cubes" \
		-E NETPHYSD_LEASE=1 \
		-E NETPHYSD_NODE_ID=41 \
		-E NETPHYSD_NODE_INDEX=0 \
		-E NETPHYSD_NODE_COUNT=1 \
		-E NETPHYSD_ADVERTISE_HOST=127.0.0.1 \
		-E NETPHYSD_BIND=127.0.0.1 \
		-E NETPHYSD_PORT=7483 \
		-E NETPHYSD_HASH_PORT=7484 \
		-E NETPHYSD_MTLS=0 \
		-E NETPHYS_GHOST= \
		-E NETPHYS_GHOST_OPLOG=1 \
		-E NETPHYSD_MERGE=0 \
		-E NETPHYSD_DEBUG=1 \
		taskset -c "$cpus" "$netphysd"
	echo "t5-netphysd: zone $zone, $cubes cubes, size $size on cpus $cpus"
	;;
stop)
	systemctl --user stop "$unit" 2>/dev/null || true
	systemctl --user reset-failed "$unit" 2>/dev/null || true
	;;
pid)
	systemctl --user show -p MainPID --value "$unit"
	;;
esac

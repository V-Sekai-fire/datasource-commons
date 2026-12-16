#!/usr/bin/env bash
# node.sh <role> <node> [args...] -- the single launcher for one lab process, in a bubblewrap sandbox.
# Every systemd unit is a thin wrapper over this script; the deploy recipe and CI reuse the script, not the units.
#
# Roles started by the units:
#   fdb N        fdbserver on 127.0.0.1:450(1+N), locality zoneid = machineid = nodeN
#   netphysd S   netphysd slot S (0-3) in lease + ghost + routing mode (merge per LAB_MERGE), on the
#                node LAB_NETPHYSD_NODES[S] names; slot S takes ports 7443+10S and 7444+10S, node ID S+1
#   page N       the cube-sandbox page on 127.0.0.1:8080 (N is ignored)
# One-shot roles run by lab.sh:
#   fdbcli N ARGS...         fdbcli 8.0 against the lab cluster
#   seed N                   seed the space (zones, origins, guest ELF): once per cluster
#   observe N ARGS...        poll every island's lease, tick, digest and pose rows
#   wtclient S ARGS...       netphys_wtclient against netphysd slot S's WebTransport port
#
# The sandbox sees read-only /nix/store, the read-only pinned files, its own data dir at /data and a
# private /tmp, and nothing else of the desk: no weftspun cluster file, data or Bao credentials.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source-path=SCRIPTDIR source=lab.env
source "$here/lab.env"

usage="usage: node.sh <role> <node|slot> [args...]"
role="${1:?$usage}"
node="${2:?$usage}"
shift 2
slot=""
case "$role" in
netphysd | wtclient) # these take a netphysd slot; LAB_NETPHYSD_NODES names the node each slot runs on
	slot="$node"
	case "$slot" in
	[0-3]) node="${LAB_NETPHYSD_NODES[$slot]:-none}" ;; # slot 4 would take T5's ports 7483/7484
	*) node=none ;;
	esac
	;;
esac
case "$node" in
0 | 1 | 2) ;;
*)
	echo "node.sh: node must be 0, 1 or 2, not '$node'${slot:+ (netphysd slot $slot)}" >&2
	exit 64
	;;
esac

store_exe() { # store_exe <gcroot> <exe>: the executable inside the store path that gcroot pins
	local target
	target="$(readlink -f "$LAB_STATE/gcroots/$1")"
	if [ ! -x "$target/bin/$2" ]; then
		echo "node.sh: $LAB_STATE/gcroots/$1 does not pin bin/$2; run lab.sh prefetch" >&2
		exit 66
	fi
	echo "$target/bin/$2"
}

bwrap="$(store_exe bwrap bwrap)"
sandbox=(
	--unshare-pid --unshare-ipc --unshare-uts --die-with-parent --new-session
	--clearenv --setenv PATH /nonexistent --setenv HOME /data --setenv LANG C.UTF-8
	--ro-bind /nix/store /nix/store
	--ro-bind "$LAB_STATE/pinned" /lab/pinned
	--proc /proc --dev /dev --tmpfs /tmp
	--hostname "node$node"
)

discovery_urls() { # every netphysd slot's discovery, in slot order, for the page server's front
	local slot urls=()
	for slot in "${!LAB_NETPHYSD_NODES[@]}"; do urls+=("http://127.0.0.1:$(lab_hash_port "$slot")"); done
	local IFS=,
	echo "${urls[*]}"
}

slot_data() { # a slot's data dir: node N's own slot keeps node<N>/netphysd, an extra slot gets its own
	local home="${LAB_NETPHYSD_NODES[$1]}"
	if [ "$1" = "$home" ]; then echo "$LAB_STATE/node$home/netphysd"; else echo "$LAB_STATE/node$home/netphysd-$1"; fi
}

ensure_cluster_file() { # each process keeps its own writable copy; FDB rewrites it on coordinator moves
	mkdir -p "$1"
	[ ! -s "$1/fdb.cluster" ] || return 0
	if [ -s "$LAB_STATE/fdb.cluster" ]; then # the string after the last coordinators change (lab.sh grow)
		cp "$LAB_STATE/fdb.cluster" "$1/fdb.cluster"
	else
		printf '%s\n' "$LAB_CLUSTER_STRING" >"$1/fdb.cluster"
	fi
}

case "$role" in
fdb)
	data="$LAB_STATE/node$node/fdb"
	ensure_cluster_file "$data"
	mkdir -p "$data/data" "$data/logs"
	port="$(lab_fdb_port "$node")"
	exec "$bwrap" "${sandbox[@]}" --bind "$data" /data --chdir /data -- \
		"$(store_exe fdbserver fdbserver)" \
		--public-address "127.0.0.1:$port" --listen-address "127.0.0.1:$port" \
		--cluster-file /data/fdb.cluster --datadir /data/data --logdir /data/logs \
		--locality-zoneid "node$node" --locality-machineid "node$node" \
		--maxlogssize 256MiB "$@"
	;;
netphysd)
	data="$(slot_data "$slot")"
	ensure_cluster_file "$data"
	mkdir -p "$data/certs"
	chmod 700 "$data/certs"
	[ -s "$data/ca-seed.b64" ] || head -c32 /dev/urandom | base64 -w0 >"$data/ca-seed.b64"
	chmod 600 "$data/ca-seed.b64"
	guest_sha="$(sha256sum "$LAB_STATE/pinned/mjc_world_guest.elf" | cut -d' ' -f1)"
	ghost=""
	if [ -s "$LAB_STATE/topology.env" ]; then
		# shellcheck source=/dev/null
		source "$LAB_STATE/topology.env" # written by lab.sh seed: LAB_GHOST_<node>
		ghost_var="LAB_GHOST_$slot"
		ghost="${!ghost_var:-}"
	fi
	[ "${LAB_GHOSTS:-1}" = 1 ] || ghost=""
	exec "$bwrap" "${sandbox[@]}" --bind "$data" /data --chdir /data \
		--setenv NETPHYSD_CLUSTER_FILE /data/fdb.cluster \
		--setenv NETPHYSD_GUEST_SHA "$guest_sha" \
		--setenv NETPHYSD_CERT_DIR /data/certs \
		--setenv NETPHYSD_CA_SEED_FILE /data/ca-seed.b64 \
		--setenv NETPHYSD_ZONES "$LAB_ZONES" \
		--setenv NETPHYSD_CUBE_COUNT "$LAB_CUBE_COUNT" \
		--setenv NETPHYSD_LEASE 1 \
		--setenv NETPHYSD_NODE_ID "$(lab_node_id "$slot")" \
		--setenv NETPHYSD_NODE_INDEX "$slot" \
		--setenv NETPHYSD_NODE_COUNT "${#LAB_NETPHYSD_NODES[@]}" \
		--setenv NETPHYSD_ADVERTISE_HOST 127.0.0.1 \
		--setenv NETPHYSD_BIND 127.0.0.1 \
		--setenv NETPHYSD_PORT "$(lab_udp_port "$slot")" \
		--setenv NETPHYSD_HASH_PORT "$(lab_hash_port "$slot")" \
		--setenv NETPHYSD_MTLS 0 \
		--setenv NETPHYS_GHOST "$ghost" \
		--setenv NETPHYS_GHOST_OPLOG 1 \
		--setenv NETPHYSD_MERGE "$LAB_MERGE" \
		--setenv NETPHYSD_DEBUG "$LAB_DEBUG" \
		-- "$(store_exe netphysd netphysd)" "$@"
	;;
page) # Node from pixi links the desk's glibc, so this role alone also sees /usr read-only
	exec "$bwrap" "${sandbox[@]}" --ro-bind /usr /usr --symlink usr/lib /lib --symlink usr/lib64 /lib64 \
		--ro-bind "$LAB_STATE/page" /page \
		--ro-bind "$LAB_STATE/bin" /lab/bin --ro-bind "$LAB_NODE_ENV" "$LAB_NODE_ENV" \
		--tmpfs /data --chdir /page -- \
		"$LAB_NODE_ENV/bin/node" /lab/bin/serve.mjs /page 127.0.0.1 "$LAB_PAGE_PORT" "$(discovery_urls)"
	;;
fdbcli | seed | observe | wtclient)
	data="$LAB_STATE/tools"
	ensure_cluster_file "$data"
	extra=()
	case "$role" in
	fdbcli)
		exe="/lab/pinned/fdbcli"
		set -- -C /data/fdb.cluster "$@"
		;;
	seed)
		exe="$(store_exe seed seed)"
		extra=(--setenv SEED_ZONES "$LAB_ZONES" --setenv SEED_ORIGINS "$LAB_ORIGINS")
		set -- /data/fdb.cluster /lab/pinned/mjc_world_guest.elf
		;;
	observe)
		exe="/lab/pinned/lab-observe"
		set -- /data/fdb.cluster "$LAB_ZONES" "$@"
		;;
	wtclient) # presents the client leaf netphysd minted into that slot's cert dir
		exe="$(store_exe netphys_wtclient netphys_wtclient)"
		extra=(--ro-bind "$(slot_data "$slot")/certs" /certs)
		set -- /certs "$(lab_udp_port "$slot")" "$@"
		;;
	esac
	exec "$bwrap" "${sandbox[@]}" --bind "$data" /data --chdir /data "${extra[@]}" -- "$exe" "$@"
	;;
*)
	echo "node.sh: unknown role '$role'" >&2
	exit 64
	;;
esac

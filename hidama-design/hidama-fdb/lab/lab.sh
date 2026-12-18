#!/usr/bin/env bash
# lab.sh <command> [args] -- drive the local hidama lab: FoundationDB nodes, netphysd nodes and the page,
# each a systemd user unit over node.sh in a bubblewrap sandbox. Faults act on a node's slice cgroup,
# never through systemctl stop (its SIGTERM would let netphysd release its lease gracefully).
#
#   prefetch [page-dir]   online, once: root every store path, copy the pinned files, cache the vendor files
#   pin                   write lab/offline.lock: every pinned path with its hash
#   install               copy the scripts into the lab state and the units into ~/.config/systemd/user
#   mode single|fdb3 [zones] | three | one | four   pick the topology (single: one fdbserver and one
#                         netphysd on node 0; fdb3: three fdbservers, netphysd on node 0 alone; three: a
#                         netphysd per node with the ghost ring; one: one netphysd hosts every island;
#                         four: four netphysd, one island each, no ghosts)
#   up [N...]             start the nodes (configure and seed a fresh cluster once); N revives one node
#   grow                  evolve a running one-node cluster into three nodes, with no wipe
#   fresh-space           clear this lab's zones on the running cluster, reseed them, derive the ghost ring
#   fdb-ladder | probe | wait-healthy [s]   the FDB-only kill ladder | one status line | wait for tolerance 1
#   down | wipe --yes     stop every lab unit | and delete the lab's cluster data
#   kill N | freeze N | thaw N    SIGKILL, freeze or thaw every process of node N at once
#   kill-netphysd S       SIGKILL netphysd slot S alone
#   status | owners | seed | fdbcli ARGS... | page <dir> | check-offline | observe ARGS... | proof ARGS...
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source-path=SCRIPTDIR source=lab.env
source "$here/lab.env"

units_dir="$HOME/.config/systemd/user"
node_sh="$here/node.sh"

say() { printf '%s lab: %s\n' "$(date -u +%H:%M:%S.%3N)" "$*" >&2; }
die() {
	say "$*"
	exit 1
}
event() { # one timestamped line per fault or phase, the clock every measurement is read against
	mkdir -p "$LAB_STATE/runs"
	printf '%s\t%s\t%s\n' "$(date +%s%3N)" "$(date -u +%FT%T.%3NZ)" "$*" | tee -a "$LAB_STATE/runs/events.tsv" >&2
}
fdbcli() { "$node_sh" fdbcli "${LAB_NODES[0]}" --timeout 10 --exec "$*"; }
units() { systemctl --user "$@"; }
slice_cgroup() {
	local cgroup
	cgroup="$(systemctl --user show -p ControlGroup --value "hidama-lab-node$1.slice")"
	[ -n "$cgroup" ] || die "node $1 has no running slice"
	echo "/sys/fs/cgroup$cgroup"
}
check_node() {
	case "${1:-}" in
	0 | 1 | 2) ;;
	*) die "node must be 0, 1 or 2" ;;
	esac
}

prefetch() {
	mkdir -p "$LAB_STATE/gcroots" "$LAB_STATE/pinned" "$LAB_STATE/vendor-cache"
	local name path
	for name in fdbserver netphysd seed netphys_wtclient bwrap shellcheck playwright playwright_browsers; do
		path="LAB_STORE_$name"
		nix-store --add-root "$LAB_STATE/gcroots/$name" --indirect --realise "${!path}" >/dev/null
	done
	if [ ! -x "$LAB_STATE/pinned/fdbcli" ]; then
		local container
		: "${LAB_FDBCLI_IMAGE:?set LAB_FDBCLI_IMAGE to the fdbcli image the deploy recipe names}"
		container="$(podman create "$LAB_FDBCLI_IMAGE" /bin/true)"
		podman cp "$container:/opt/netphys/bin/fdbcli" "$LAB_STATE/pinned/fdbcli"
		podman rm "$container" >/dev/null
	fi
	"$LAB_STATE/pinned/fdbcli" --version | grep -q 'protocol fdb00b080000000' || die "fdbcli is not 8.0 (B080)"
	[ -s "$LAB_STATE/pinned/mjc_world_guest.elf" ] || cp "$LAB_GUEST_SOURCE" "$LAB_STATE/pinned/mjc_world_guest.elf"
	[ -z "${1:-}" ] || prefetch_vendor "$1"
}

prefetch_vendor() { # read the page's own manifest (<sha256> <path> <url>); cache each file by its hash
	local manifest="$1/vendor/manifest.txt" sha relative url cached
	[ -f "$manifest" ] || die "no vendor manifest at $manifest"
	while read -r sha relative url; do
		case "$sha" in '#'* | '') continue ;; esac
		cached="$LAB_STATE/vendor-cache/$sha"
		if [ ! -s "$cached" ]; then
			curl -fsSL --max-time 120 -o "$cached.part" "$url"
			mv "$cached.part" "$cached"
		fi
		[ "$(sha256sum "$cached" | cut -d' ' -f1)" = "$sha" ] || die "vendor $relative: SHA-256 mismatch"
	done <"$manifest"
}

pin() { # kind name path hash: the NAR hash of a store path, or the SHA-256 of a file
	local lock="$here/offline.lock" name target
	{
		echo "# hidama lab offline lock: written by lab.sh pin, checked by lab.sh check-offline"
		echo "# kind name path hash"
		for name in fdbserver netphysd seed netphys_wtclient bwrap shellcheck playwright playwright_browsers; do
			target="$(readlink -f "$LAB_STATE/gcroots/$name")"
			echo "store $name $target $(nix-store --query --hash "$target")"
		done
		for name in fdbcli mjc_world_guest.elf; do
			echo "file $name pinned/$name sha256:$(sha256sum "$LAB_STATE/pinned/$name" | cut -d' ' -f1)"
		done
		echo "file node $LAB_NODE_ENV/bin/node sha256:$(sha256sum "$LAB_NODE_ENV/bin/node" | cut -d' ' -f1)"
		for target in "$LAB_STATE"/vendor-cache/*; do
			[ -f "$target" ] || continue
			echo "file vendor vendor-cache/${target##*/} sha256:${target##*/}"
		done
	} >"$lock"
	cp "$lock" "$LAB_STATE/offline.lock"
	say "wrote $lock"
}

install_lab() {
	mkdir -p "$LAB_STATE/bin" "$units_dir"
	cp "$here/node.sh" "$here/lab.sh" "$here/lab.env" "$here/serve.mjs" "$LAB_STATE/bin/"
	[ ! -f "$here/proof.mjs" ] || cp "$here/proof.mjs" "$LAB_STATE/bin/"
	cp "$here"/units/* "$units_dir/"
	units daemon-reload 2>/dev/null || say "no systemd user manager here: the units are installed, not loaded"
	say "installed node.sh into $LAB_STATE/bin and the units into $units_dir"
}

set_mode() {
	case "${1:-}" in
	single)
		cat >"$LAB_STATE/mode.env" <<-EOF
			LAB_NODES=(0)
			LAB_NETPHYSD_NODES=(0)
			LAB_CLUSTER_STRING="hidama:lab@127.0.0.1:4501"
			LAB_REDUNDANCY=single
			LAB_ZONES="${2:-7777}"
		EOF
		rm -f "$LAB_STATE/topology.env"
		;;
	fdb3) # three fdbservers, netphysd still on node 0 alone
		cat >"$LAB_STATE/mode.env" <<-EOF
			LAB_NETPHYSD_NODES=(0)
			LAB_ZONES="${2:-7777}"
		EOF
		rm -f "$LAB_STATE/topology.env"
		;;
	three) rm -f "$LAB_STATE/mode.env" ;;
	one) # three fdbservers; one netphysd (slot 0, node 0) hosts every island
		echo "LAB_NETPHYSD_NODES=(0)" >"$LAB_STATE/mode.env"
		rm -f "$LAB_STATE/topology.env"
		;;
	four) # three fdbservers; four netphysd, one island each (slot 3 runs on node 1), no ghosts
		printf '%s\n' "LAB_NETPHYSD_NODES=(0 1 2 1)" "LAB_GHOSTS=0" >"$LAB_STATE/mode.env"
		rm -f "$LAB_STATE/topology.env"
		;;
	*) die "mode single [zones] | fdb3 [zones] | three | one | four" ;;
	esac
	say "mode $1 ${2:-}"
}

wait_available() {
	local deadline=$((SECONDS + ${1:-120}))
	until fdbcli 'status minimal' 2>/dev/null | grep -q 'The database is available'; do
		[ "$SECONDS" -lt "$deadline" ] || die "FDB not available after ${1:-120} s"
		sleep 1
	done
}

configure_once() {
	[ ! -f "$LAB_STATE/configured" ] || return 0
	local out tries=0
	until out="$(fdbcli "configure new $LAB_REDUNDANCY $LAB_STORAGE" 2>&1)" ||
		grep -qiE 'Database created|already exists' <<<"$out"; do
		tries=$((tries + 1))
		[ "$tries" -lt 30 ] || die "configure new failed: $out"
		sleep 2
	done
	event "configured new $LAB_REDUNDANCY $LAB_STORAGE"
	touch "$LAB_STATE/configured"
}

seed_once() { # seed once per cluster, then derive the placement and the ghost ring from seed's codes
	[ ! -f "$LAB_STATE/seeded" ] || return 0
	"$node_sh" seed "${LAB_NODES[0]}" | tee "$LAB_STATE/seed.log" >&2
	grep -q 'SEED OK' "$LAB_STATE/seed.log" || die "seed failed"
	# netphysd places an island on slot (code * slots) >> 30 (NetphysMorton.h); slot i ghosts slot i+1's islands
	local count=${#LAB_NETPHYSD_NODES[@]} zone code index
	declare -A placed=()
	while read -r zone code; do
		index=$(((code * count) >> 30))
		placed[$index]="${placed[$index]:+${placed[$index]},}$zone"
		say "zone $zone: Morton code $code -> netphysd slot $index on node ${LAB_NETPHYSD_NODES[$index]}"
	done < <(sed -n 's/^seeded placement: zone \([0-9]*\) .*Morton code \([0-9]*\)$/\1 \2/p' "$LAB_STATE/seed.log")
	{
		for ((index = 0; index < count; index++)); do
			[ -n "${placed[$index]:-}" ] || die "netphysd slot $index owns no island: choose other LAB_ORIGINS"
			echo "LAB_OWNS_$index=${placed[$index]}"
			[ "$count" -lt 2 ] || echo "LAB_GHOST_$index=${placed[$(((index + 1) % count))]}"
		done
	} >"$LAB_STATE/topology.env"
	event "seeded zones $LAB_ZONES"
	touch "$LAB_STATE/seeded"
}

up() {
	local nodes=("$@")
	[ "${#nodes[@]}" -gt 0 ] || nodes=("${LAB_NODES[@]}")
	local node
	for node in "${nodes[@]}"; do units start "hidama-lab-fdb@$node.service"; done
	configure_once
	wait_available 180
	seed_once
	local slot
	for ((slot = 0; slot < ${#LAB_NETPHYSD_NODES[@]}; slot++)); do
		[[ " ${nodes[*]} " != *" ${LAB_NETPHYSD_NODES[$slot]} "* ]] || start_slot "$slot"
	done
	event "up ${nodes[*]}"
}

slot_unit() { # the unit of netphysd slot S: node S's own slot is a template instance, an extra slot transient
	if [ "$1" = "${LAB_NETPHYSD_NODES[$1]}" ]; then echo "hidama-lab-netphysd@$1.service"; else echo "hidama-lab-netphysd-slot$1.service"; fi
}

start_slot() { # an extra slot runs as a transient unit in its node's slice, so a node fault still takes it
	local slot="$1" node="${LAB_NETPHYSD_NODES[$1]}"
	if [ "$slot" = "$node" ]; then
		units start "$(slot_unit "$slot")"
	else
		systemd-run --user --quiet --collect --unit="$(slot_unit "$slot")" --slice="hidama-lab-node$node.slice" \
			-p Restart=on-failure -p RestartSec=3 -p RestartPreventExitStatus=SIGKILL \
			--description="hidama lab: netphysd slot $slot on node $node" "$LAB_STATE/bin/node.sh" netphysd "$slot"
	fi
}

grow() { # evolve the running one-node cluster into three: new nodes join through node 0's cluster file
	local node coordinators=()
	for node in 1 2; do
		mkdir -p "$LAB_STATE/node$node/fdb"
		cp "$LAB_STATE/node0/fdb/fdb.cluster" "$LAB_STATE/node$node/fdb/fdb.cluster"
		units start "hidama-lab-fdb@$node.service"
	done
	for node in 0 1 2; do coordinators+=("127.0.0.1:$(lab_fdb_port "$node")"); done
	local tries=0
	until fdbcli "configure $LAB_REDUNDANCY" >/dev/null 2>&1; do # the new processes take a moment to register
		tries=$((tries + 1))
		[ "$tries" -lt 30 ] || die "configure $LAB_REDUNDANCY kept failing"
		sleep 1
	done
	event "configured $LAB_REDUNDANCY"
	fdbcli "coordinators ${coordinators[*]}"
	event "coordinators ${coordinators[*]}"
	cp "$LAB_STATE/tools/fdb.cluster" "$LAB_STATE/fdb.cluster" # new processes start from the new string
	wait_available 180
}

key_prefix() { # key_prefix <tag> <zone>: the fdbcli literal of an authority key's first 5 bytes
	printf '"\\x%02x\\x%02x\\x%02x\\x%02x\\x%02x"' "$1" $((($2 >> 24) & 255)) $((($2 >> 16) & 255)) \
		$((($2 >> 8) & 255)) $(($2 & 255))
}

fresh_space() { # a fresh space on the running cluster: clear this lab's zones, reseed, derive the ring again
	# The FDB cluster stays: other agents' zones live in it. Every authority tag is zone-scoped
	# (tag | zone | gid) except the node directory (16), which netphysd republishes when it starts.
	units stop 'hidama-lab-netphysd*.service' || true
	local zone tag commands="writemode on"
	for zone in ${LAB_ZONES//,/ }; do
		for tag in 2 4 5 9 10 11 12 13 14 15 17; do
			commands+="; clearrange $(key_prefix "$tag" "$zone") $(key_prefix "$tag" $((zone + 1)))"
		done
	done
	fdbcli "$commands" >/dev/null
	rm -f "$LAB_STATE/seeded" "$LAB_STATE/topology.env" "$LAB_STATE/seed.log"
	event "cleared zones $LAB_ZONES"
	seed_once
}

fdb_probe() { # one line: available availability-tolerance data-tolerance master-zone (- when unknown)
	if ! "$node_sh" fdbcli "${LAB_NODES[0]}" --timeout 3 --exec 'status minimal' 2>/dev/null |
		grep -q 'The database is available'; then
		echo "0 - - -"
		return 0
	fi
	"$node_sh" fdbcli "${LAB_NODES[0]}" --timeout 10 --exec 'status json' 2>/dev/null |
		"$LAB_NODE_ENV/bin/node" -e '
		let text = ""; process.stdin.on("data", (d) => (text += d)).on("end", () => {
			try {
				const j = JSON.parse(text), c = j.cluster ?? {}, f = c.fault_tolerance ?? {};
				const master = Object.values(c.processes ?? {}).find((p) => (p.roles ?? []).some((r) => r.role === "master"));
				console.log(1, f.max_zone_failures_without_losing_availability ?? "-",
					f.max_zone_failures_without_losing_data ?? "-", master?.locality?.zoneid ?? "-");
			} catch { console.log("1 - - -"); }
		});' || echo "1 - - -"
}

wait_for() { # wait_for <label> <timeout-s> <predicate on "available avail-tol data-tol master">
	local label="$1" deadline=$((SECONDS + $2)) state start
	start="$(date +%s%3N)"
	shift 2
	while :; do
		state="$(fdb_probe || echo "0 - - -")" # fdbcli fails while the database is unavailable
		local fields
		read -r -a fields <<<"$state"
		if "$@" "${fields[@]}"; then
			event "$label after $(($(date +%s%3N) - start)) ms ($state)"
			return 0
		fi
		[ "$SECONDS" -lt "$deadline" ] || {
			event "$label NOT reached ($state)"
			return 1
		}
		sleep 0.25
	done
}
is_available() { [ "$1" = 1 ]; }
is_unavailable() { [ "$1" = 0 ]; }
is_tolerant() { [ "$1" = 1 ] && [ "$2" = 1 ] && [ "$3" = 1 ]; }

fdb_ladder() { # kill one node (the master's, when it is not node 0), revive it, then kill two, revive both
	local victim
	victim="$(fdb_probe | awk '{print $4}' || true)"
	victim="${victim#node}"
	case "$victim" in 1 | 2) ;; *) victim=2 ;; esac
	local other=$((3 - victim))
	wait_for "tolerance 1 before the ladder" 300 is_tolerant
	fault kill "$victim"
	wait_for "available after killing node $victim" 120 is_available
	fdb_probe | sed 's/^/state after kill: /' >&2
	sleep 10
	fdb_probe | sed 's/^/state 10 s after kill: /' >&2
	up "$victim"
	wait_for "tolerance 1 after reviving node $victim" 300 is_tolerant
	fault kill "$victim"
	fault kill "$other"
	wait_for "unavailable after killing nodes $victim and $other" 60 is_unavailable
	sleep 10
	units start "hidama-lab-fdb@$victim.service" "hidama-lab-fdb@$other.service"
	event "revive nodes $victim and $other"
	wait_for "available after reviving nodes $victim and $other" 300 is_available
	wait_for "tolerance 1 after reviving nodes $victim and $other" 300 is_tolerant
}

down() {
	units stop 'hidama-lab-netphysd*.service' 'hidama-lab-fdb@*.service' hidama-lab-page.service || true
	local node
	for node in 0 1 2; do units reset-failed "hidama-lab-netphysd@$node.service" "hidama-lab-fdb@$node.service" 2>/dev/null || true; done
	event "down"
}

wipe() {
	[ "${1:-}" = "--yes" ] || die "wipe deletes the lab cluster: pass --yes"
	down
	rm -rf "$LAB_STATE"/node0 "$LAB_STATE"/node1 "$LAB_STATE"/node2 "$LAB_STATE/tools/fdb.cluster"
	rm -f "$LAB_STATE/configured" "$LAB_STATE/seeded" "$LAB_STATE/topology.env" "$LAB_STATE/seed.log" \
		"$LAB_STATE/fdb.cluster"
	event "wiped"
}

fault() { # fault kill|freeze|thaw N | fault kill-netphysd S
	local cgroup
	case "$1" in
	kill-netphysd) # netphysd slot S alone, its fdbserver untouched: the takeover with no FDB recovery
		cgroup="/sys/fs/cgroup$(systemctl --user show -p ControlGroup --value "$(slot_unit "$2")")"
		[ "$cgroup" != /sys/fs/cgroup ] || die "netphysd slot $2 is not running"
		echo 1 >"$cgroup/cgroup.kill"
		event "kill-netphysd slot $2"
		return 0
		;;
	esac
	check_node "$2"
	cgroup="$(slice_cgroup "$2")"
	case "$1" in
	kill) echo 1 >"$cgroup/cgroup.kill" ;;
	freeze) echo 1 >"$cgroup/cgroup.freeze" ;;
	thaw) echo 0 >"$cgroup/cgroup.freeze" ;;
	esac
	event "$1 node $2"
}

owners() {
	local zone node hash
	for zone in ${LAB_ZONES//,/ }; do
		for node in "${LAB_NODES[@]}"; do
			hash="$(lab_hash_port "$node")"
			printf 'zone %s via node %s: %s\n' "$zone" "$node" \
				"$(curl -fsS --max-time 2 "http://127.0.0.1:$hash/owner?zone=$zone" 2>&1 || true)"
		done
	done
}

status() {
	units list-units --all --no-pager --plain 'hidama-lab*' | grep -E 'service|slice' || true
	fdbcli 'status minimal' || true
	owners
}

page() { # copy a page tree into the lab state; fill vendor/ from the cache, offline
	local source="${1:?page <page-dir>}" sha relative url
	[ -f "$source/index.html" ] || die "$source has no index.html"
	rm -rf "$LAB_STATE/page.new"
	cp -r "$source" "$LAB_STATE/page.new"
	if [ -f "$source/vendor/manifest.txt" ]; then
		while read -r sha relative url; do
			case "$sha" in '#'* | '') continue ;; esac
			mkdir -p "$(dirname "$LAB_STATE/page.new/$relative")"
			cp "$LAB_STATE/vendor-cache/$sha" "$LAB_STATE/page.new/$relative" || die "vendor $relative ($url) not cached"
		done <"$source/vendor/manifest.txt"
	fi
	rm -rf "$LAB_STATE/page"
	mv "$LAB_STATE/page.new" "$LAB_STATE/page"
	units try-restart hidama-lab-page.service || true # its sandbox binds the directory, not the path
	event "page from $source"
}

check_offline() { # rerun the gates with no network at all: a hidden fetch fails loudly
	# nix takes a lock file in its fetcher cache even for a cached input, so that cache stays writable.
	mkdir -p "$HOME/.cache/nix"
	"$(readlink -f "$LAB_STATE/gcroots/bwrap")/bin/bwrap" --unshare-net --unshare-pid --die-with-parent \
		--ro-bind / / --dev /dev --proc /proc --tmpfs /tmp --bind "$LAB_STATE" "$LAB_STATE" \
		--bind "$HOME/.cache/nix" "$HOME/.cache/nix" \
		-- "$here/lab.sh" offline-gates
}

offline_gates() {
	local failed=0 kind name path hash actual
	if getent hosts github.com >/dev/null 2>&1; then
		say "FAIL: DNS resolves inside the sandbox"
		failed=1
	fi
	while read -r kind name path hash; do
		case "$kind" in '#'* | '') continue ;; esac
		case "$kind" in
		store) actual="$(nix-store --query --hash "$path" 2>/dev/null || echo missing)" ;;
		file)
			[ "${path#/}" != "$path" ] || path="$LAB_STATE/$path"
			actual="sha256:$(sha256sum "$path" 2>/dev/null | cut -d' ' -f1)"
			;;
		esac
		if [ "$actual" != "$hash" ]; then
			say "FAIL: $name $path: $actual, lock says $hash"
			failed=1
		fi
	done <"$here/offline.lock"
	if [ -d "${LAB_FORK_WORKTREE:-/mnt/fire/1-transport/meshing-pen/6-datasource/foundationdb-wt-lab}" ]; then
		local flake="git+file://${LAB_FORK_WORKTREE:-/mnt/fire/1-transport/meshing-pen/6-datasource/foundationdb-wt-lab}?rev=$LAB_FORK_REV"
		local built
		built="$(nix --extra-experimental-features 'nix-command flakes' build --offline --option substituters '' \
			--no-link --print-out-paths "$flake#netphysd")" || failed=1
		[ "$built" = "$LAB_STORE_netphysd" ] || {
			say "FAIL: offline build gives $built, lock pins $LAB_STORE_netphysd"
			failed=1
		}
	else
		say "skip: the fork worktree is not mounted, so the offline flake build is not rerun"
	fi
	"$node_sh" fdbcli "${LAB_NODES[0]}" --version | grep -q 'protocol fdb00b080000000' || failed=1
	"$(readlink -f "$LAB_STATE/gcroots/shellcheck")/bin/shellcheck" -x "$here"/*.sh || failed=1
	[ "$failed" -eq 0 ] || die "check-offline: FAILED"
	say "check-offline: every pinned path matches its lock, the netphysd build and the gates ran offline"
}

command="${1:-status}"
shift || true
case "$command" in
prefetch) prefetch "$@" ;;
pin) pin ;;
install) install_lab ;;
mode) set_mode "$@" ;;
up) up "$@" ;;
grow) grow ;;
fresh-space) fresh_space ;;
fdb-ladder) fdb_ladder ;;
wait-healthy) wait_for "tolerance 1" "${1:-300}" is_tolerant ;;
probe) fdb_probe ;;
down) down ;;
wipe) wipe "$@" ;;
kill | freeze | thaw | kill-netphysd) fault "$command" "${1:-}" ;;
status) status ;;
owners) owners ;;
seed) seed_once ;;
fdbcli) "$node_sh" fdbcli "${LAB_NODES[0]}" "$@" ;;
page) page "$@" ;;
check-offline) check_offline ;;
offline-gates) offline_gates ;;
observe) "$node_sh" observe "${LAB_NODES[0]}" "$@" ;;
proof)
	LAB_PLAYWRIGHT_CORE="$(readlink -f "$LAB_STATE/gcroots/playwright")/lib/node_modules/playwright-core" \
		PLAYWRIGHT_BROWSERS_PATH="$(readlink -f "$LAB_STATE/gcroots/playwright_browsers")" \
		"$LAB_NODE_ENV/bin/node" "$here/proof.mjs" "$@"
	;;
*) die "unknown command '$command'" ;;
esac

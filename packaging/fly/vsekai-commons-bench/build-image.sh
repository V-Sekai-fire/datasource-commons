#!/usr/bin/env bash
# Build the one-node vsekai-commons-bench authority image from the freshly-cached fork 8.0 binaries + the
# on-drive MuJoCo guest. Adapted from hidama-fly-one-node/cube-sandbox-one-node/{stage.sh,Dockerfile};
# drops fdbmonitor (the entrypoint never calls it) and uses cached store paths instead of the WSL lab pins.
set -euo pipefail
LOG=/tmp/claude-1000/s/126684384935/scratchpad/vsekai-commons-image-build.log
exec > >(tee -a "$LOG") 2>&1
echo "=== vsekai-commons image build started $(date -Is) ==="

CTX=/tmp/claude-1000/s/126684384935/scratchpad/vsekai-commons-image-ctx
IMAGE=registry.fly.io/vsekai-commons-bench:one-node-cached-20261214
FDBSERVER=/nix/store/4slsazihakfkml0z8rk52ws661bbzjas-foundationdb-vsekai-fdbserver-8.0.1
FDBCLI=/nix/store/widyclx40xbaqm6i1rxc8c31xfdsbb3j-foundationdb-vsekai-fdbcli-8.0.1
NETPHYSD=/nix/store/qn9ys61kr242j8gnz6lb6rr6zc8a7d1c-foundationdb-vsekai-netphysd-8.0.1
SEED=/nix/store/lpqk520f77r92rp9igyy9cb10pf1qkdz-foundationdb-vsekai-seed-8.0.1
GUEST=/mnt/fire/5-repository/netphys-guests/mjc_world_guest.elf
ONENODE=/mnt/fire/5-repository/hidama-fly-one-node/cube-sandbox-one-node

rm -rf "$CTX"
mkdir -p "$CTX/rootfs/opt/netphys/bin" "$CTX/rootfs/opt/netphys/guest" "$CTX/rootfs/nix/store"
ln -s "$FDBSERVER/bin/fdbserver" "$CTX/rootfs/opt/netphys/bin/fdbserver"
ln -s "$NETPHYSD/bin/netphysd"   "$CTX/rootfs/opt/netphys/bin/netphysd"
ln -s "$SEED/bin/seed"           "$CTX/rootfs/opt/netphys/bin/seed"
ln -s "$FDBCLI/bin/fdbcli"       "$CTX/rootfs/opt/netphys/bin/fdbcli"
cp "$GUEST" "$CTX/rootfs/opt/netphys/guest/mjc_world_guest.elf"
: > "$CTX/rootfs/opt/netphys/scene.rows"
printf 'fork cached-2026-12-14\nnetphysd %s\nseed %s\nfdbserver %s\nfdbcli %s\nguest %s\n' \
  "$NETPHYSD" "$SEED" "$FDBSERVER" "$FDBCLI" "$(sha256sum "$GUEST" | cut -d' ' -f1)" \
  > "$CTX/rootfs/opt/netphys/BUILD"

echo "=== copying runtime closure ==="
nix-store -qR "$FDBSERVER" "$NETPHYSD" "$SEED" "$FDBCLI" | sort -u |
  while IFS= read -r p; do cp -a -- "$p" "$CTX/rootfs/nix/store/"; done

cp "$ONENODE/entrypoint.sh" "$CTX/entrypoint.sh"
cat > "$CTX/Dockerfile" <<'DOCKER'
FROM debian:bookworm-slim
RUN apt-get update \
 && apt-get install -y --no-install-recommends bash ca-certificates procps dumb-init \
 && apt-get clean && rm -rf /var/lib/apt/lists/*
COPY rootfs/ /
COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh \
 && /opt/netphys/bin/fdbserver --version \
 && /opt/netphys/bin/fdbcli --version \
 && /opt/netphys/bin/netphysd --help >/dev/null 2>&1 || true
EXPOSE 443/udp 443/tcp
ENTRYPOINT ["/usr/bin/dumb-init", "--", "/entrypoint.sh"]
DOCKER

echo "=== staged $(du -sh "$CTX" | cut -f1) into $CTX; building $IMAGE ==="
sudo -n "$(command -v podman)" build --format docker --platform linux/amd64 -t "$IMAGE" "$CTX"
echo "=== BUILT $IMAGE @ $(date -Is) ==="
sudo -n "$(command -v podman)" image inspect --format '{{.Id}} {{.Size}}' "$IMAGE"

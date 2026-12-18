# Dockerfile
#
# Build the fork's FoundationDB 8.0 outputs on Docker by running the flake inside a Nix
# builder stage, then ship the result in a slim Debian runtime that carries only the Nix
# runtime closure. This mirrors packaging/fly/vsekai-commons-bench/build-image.sh.
#
# The Dockerfile drives `nix build .#<output>` unchanged. It doesn't reimplement the
# build, so the gcc-16 standard environment, the boost, fmt, msgpack, and toml11 pins,
# and the postPatch rewrites in flake.nix all apply exactly as they do on a NixOS host.
# Nix's sandbox is off inside an unprivileged container, so you use this image to produce
# and run binaries. It isn't the basis for the reproducibility or BUGGIFY determinism
# claim, which still comes from a sandboxed `nix build` on a Nix host.
#
# To build an image, run `docker build` from the repository root with BuildKit enabled:
#   DOCKER_BUILDKIT=1 docker build --platform=linux/amd64 \
#     -f packaging/nix-docker/Dockerfile -t fdb-vsekai:fdbserver .
#   docker run --rm fdb-vsekai:fdbserver fdbserver --version
#
# To build a different output, set the OUTPUT build argument:
#   fdbserver (default), libfdb_c, fdbcli, netphysd, seed, fdbserver-lib, and others.
# For the full list, see `packages.x86_64-linux` in flake.nix. The *-windows cross
# outputs don't yet produce binaries. For details, see the Plan C/D note in flake.nix.

# ---------------------------------------------------------------------------
# Builder stage: run the flake. The nixos/nix image ships Nix, and git comes from
# nixpkgs on demand. Pin a digest or tag of your choice for reproducibility.
# ---------------------------------------------------------------------------
FROM --platform=linux/amd64 nixos/nix:latest AS builder

# Enable flakes and the modern command-line interface for every nix call in this stage.
ENV NIX_CONFIG="experimental-features = nix-command flakes"

# The flake output to build.
ARG OUTPUT=fdbserver

# The build context contains only the repository's .git directory, as set by
# Dockerfile.dockerignore. The builder clones that directory to restore the committed
# tree with line-feed (LF) endings, so the Windows working tree's carriage-return
# line-feed (CRLF) endings never reach the store. CRLF endings break the multi-line
# --replace-fail patches, the shell gates, and the byte-for-byte corpora, and they
# cause the build to miss the cache.
COPY . /ctx

# Add the project's public binary cache to turn the roughly 40-minute gcc-16 compile
# into a download. `cachix use` writes the cache and its public key into
# /etc/nix/nix.conf, and does no harm when the cache is unreachable. A clean clone of a
# cached commit produces the same hash as continuous integration, so the build reuses
# the cached store paths.
RUN nix run nixpkgs#cachix -- use v-sekai-fire || true

# Clone the committed tree, then build. The flags hold the compiler to a width that
# suits a small machine. Raise them with --build-arg, or drop them on a large host.
RUN nix shell nixpkgs#git -c git clone /ctx /build \
 && nix build "/build#${OUTPUT}" --out-link /result \
      --cores 2 --max-jobs 1 --print-build-logs

# Assemble a minimal root filesystem: the output's runtime closure, which is its store
# paths and everything they reference, plus a stable /opt/fdb symlink to the output.
RUN set -eu; \
    out="$(readlink -f /result)"; \
    mkdir -p /rootfs/nix/store /rootfs/opt; \
    for path in $(nix-store -qR "$out"); do cp -a "$path" /rootfs/nix/store/; done; \
    ln -s "$out" /rootfs/opt/fdb

# ---------------------------------------------------------------------------
# Runtime stage: slim Debian that carries the closure. This mirrors the fly
# one-node image.
# ---------------------------------------------------------------------------
FROM --platform=linux/amd64 debian:bookworm-slim AS runtime

RUN apt-get update \
 && apt-get install -y --no-install-recommends bash ca-certificates procps dumb-init \
 && apt-get clean && rm -rf /var/lib/apt/lists/*

# Copy the closure under /nix/store and the /opt/fdb symlink to the built output.
COPY --from=builder /rootfs/ /

# The binaries carry a RUNPATH into /nix/store, so the client library needs no
# LD_LIBRARY_PATH. Expose both the output's bin directory, which holds fdbserver,
# fdbcli, netphysd, and the others, and its lib directory, which holds libfdb_c.so.
ENV PATH="/opt/fdb/bin:${PATH}"
ENV LD_LIBRARY_PATH="/opt/fdb/lib"

ENTRYPOINT ["/usr/bin/dumb-init", "--"]
CMD ["bash"]

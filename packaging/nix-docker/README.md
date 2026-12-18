# Build the fork on Docker with Nix

Build the fork's FoundationDB 8.0 outputs on Docker by running the flake inside a Nix
builder stage, then ship the result in a slim Debian runtime that carries only the Nix
runtime closure.

## Overview

The `Dockerfile` in this directory runs `nix build .#<output>` unchanged. It doesn't
reimplement the build, so the gcc-16 standard environment, the boost, fmt, msgpack, and
toml11 pins, and the `postPatch` rewrites in `flake.nix` all apply exactly as they do on
a NixOS host.

The build runs in two stages:

- The builder stage, based on `nixos/nix`, clones the repository inside the container,
  runs `nix build`, and assembles the output's Nix runtime closure into a root
  filesystem.
- The runtime stage, based on `debian:bookworm-slim`, copies that closure and exposes
  the binaries. This mirrors the image in `packaging/fly/vsekai-commons-bench`.

## Build an image

Run `docker build` from the repository root, and enable BuildKit so Docker reads the
`Dockerfile.dockerignore` file in this directory:

```sh
DOCKER_BUILDKIT=1 docker build --platform=linux/amd64 \
  -f packaging/nix-docker/Dockerfile -t fdb-vsekai:fdbserver .
```

Run a binary from the image to confirm the build:

```sh
docker run --rm fdb-vsekai:fdbserver fdbserver --version
```

## Choose a flake output

The image builds `fdbserver` by default. To build a different output, set the `OUTPUT`
build argument:

```sh
DOCKER_BUILDKIT=1 docker build --platform=linux/amd64 \
  --build-arg OUTPUT=libfdb_c \
  -f packaging/nix-docker/Dockerfile -t fdb-vsekai:libfdb_c .
```

The valid values are the attribute names under `packages.x86_64-linux` in `flake.nix`,
such as `fdbserver`, `libfdb_c`, `fdbcli`, `netphysd`, `seed`, and `fdbserver-lib`. The
`*-windows` cross outputs don't yet produce binaries. For details, see the Plan C/D note
in `flake.nix`.

## How the build stays correct on a Windows checkout

The build context contains only the `.git` directory, as set by
`Dockerfile.dockerignore`. The builder stage clones that directory into a fresh checkout,
which restores the committed tree with line-feed (LF) line endings. As a result, the
Windows working tree's carriage-return line-feed (CRLF) endings never reach the Nix
store. CRLF endings break the multi-line `--replace-fail` patches, the shell gates, and
the byte-for-byte corpora, and they cause the build to miss the binary cache.

The image builds your current `HEAD`. To include local edits, commit them first, or point
the clone at the branch you want.

To turn the roughly 40-minute gcc-16 compile into a download, the builder runs
`cachix use v-sekai-fire` to add the project's public binary cache. A clean clone of a
cached commit produces the same hash as continuous integration, so the build reuses the
cached store paths. This directory is excluded from the flake's `src` fileset, so adding
it doesn't change any derivation hash.

## What this image isn't

Nix's sandbox is off inside an unprivileged container. Use this image to produce and run
binaries. It isn't the basis for the reproducibility or BUGGIFY determinism claim, which
still comes from a sandboxed `nix build .#fdbserver` on a Nix host. For details, see
`nix-dev.md`.

## Build an image directly from the flake

On a host that already has Nix, you don't need Docker to build an image. Nix produces one
with `dockerTools` — for example, a `packages.x86_64-linux.dockerImage` attribute that
uses `pkgs.dockerTools.buildLayeredImage` over `fdbserverDrv`. You then load it with
`docker load < result`.

This directory leaves that attribute out so that the only entry point is a plain
`docker build` that needs no Nix on the host. Add the attribute to `flake.nix` when you
want an image built by the flake itself.

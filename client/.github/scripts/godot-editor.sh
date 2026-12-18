#!/bin/bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 K. S. Ernest (iFire) Lee
# Downloads the double-precision editor of the pinned engine release and the libfdb_c.so it links,
# checks both against the release's SHA256SUMS, and sets GODOT, ENGINE_RELEASE and LD_LIBRARY_PATH for
# the steps after it. The one place that names the engine release.
set -euo pipefail
ENGINE_RELEASE=v0.0.0-20261113200510-2bb0aa62247c
GODOT_BIN=godot.linuxbsd.editor.double.x86_64
cd "$RUNNER_TEMP"
base="https://github.com/V-Sekai-fire/entities-zone/releases/download/$ENGINE_RELEASE"
curl -sSfL -O "$base/$GODOT_BIN" -O "$base/libfdb_c.so" -O "$base/SHA256SUMS"
grep -E "  ($GODOT_BIN|libfdb_c\.so)\$" SHA256SUMS | sha256sum -c -
chmod +x "$GODOT_BIN"
{
	echo "GODOT=$RUNNER_TEMP/$GODOT_BIN"
	echo "ENGINE_RELEASE=$ENGINE_RELEASE"
	echo "LD_LIBRARY_PATH=$RUNNER_TEMP"
} >> "$GITHUB_ENV"

# Cube Sandbox: hidama

A networked-physics cube sandbox over the hidama authoritative store.

Grab and throw the cubes; ownership/authority ricochets on contact and is arbitrated inside a
strict-serializable commit: the store is the referee, so every client converges on one authoritative state.

The client is a native Godot build for Windows (Forward+ on Vulkan), fed live EntityPackets from the
authority over HTTP/3 WebTransport. Drag the cubes with the mouse. Download it from
[itch.io](https://ifiregames.itch.io/hidama).

- `godot/`: the Godot project and its headless tests.
- `flake.nix`: the Windows export (the entities-godot engine release, pinned by hash) and its push to itch.io.
- `docs/the-cube-sandbox.md`: the design.

The Babylon.js web client was removed on 2026-12-08; it is in git history.

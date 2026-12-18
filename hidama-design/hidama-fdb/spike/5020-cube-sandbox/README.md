# Cube Sandbox — hidama

A networked-physics cube sandbox (Babylon.js + WebXR) over the hidama authoritative store. Grab and
throw the cubes; in the full build, ownership/authority ricochets on contact and is arbitrated inside a
strict-serializable commit — the store is the referee, so every client converges on one authoritative state.

This is the **self-contained static demo**: a local deterministic cube sim (64 Hz, `v·k + ½·a·k²`), no
server required. The next step swaps the local sim for the live EntityPacket feed from the live gateway
over WebTransport.

- **VR**: open on a WebXR headset (e.g. the Steam Frame's on-device browser) and press **Enter VR** —
  squeeze a controller near a cube to grab, release to throw. On desktop, drag the cubes with the mouse.
- **Design system**: [V-Sekai-fire/contract-design-chibifire](https://github.com/V-Sekai-fire/contract-design-chibifire)
  (DTCG, OKLab) — three schemes on one token set: Paper-and-ink, Observatory (default here), Blueprint.
  `tokens.css` is bundled verbatim; switch schemes from the panel.

Spike RFD66606-5014 (netphys authority in REBAC).

# The second port: client-facing HTTP/3

**Status:** Open, a later phase out of the current authority work · **Tag:** `[design]` · **Contributors:** K. S. Ernest (iFire) Lee; V-Sekai

The client-facing HTTP/3 (QUIC) WebTransport port. Raw UDP is the only transport now: the WebSocket-to-UDP
bridge was unshipped, so the browser has no transport until this port lands. The fz QUIC crypto is aligned to
OpenSSL and gated.

Remaining work: the tidepool WebTransport wiring. This is the server connection demultiplexer, the reliable
and unreliable datagram lanes, and the browser client (`web/app.js`, which still speaks WebSocket) and the bot
client.

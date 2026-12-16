#!/usr/bin/env python3
# TRANSITIONAL SCAFFOLD — not a destination FDB layer, built to evaporate.
#
# The browser client (app.js) speaks the plain tidepool frame stream over a WebSocket to /ws; the authority
# speaks a small reliable-UDP transport (docs/PROTOCOL.md "UDP transport"): a stateless cookie handshake,
# then DATA datagrams with a reliable lane (seq'd, acked, reordered) and an unreliable tail (STATE/TICK_END).
# This dev server is the simplest-working piece that lets a real browser reach today's UDP server so the
# end-to-end (CUA) gate can run: it serves web/ statically and, per /ws connection, runs the transport CLIENT
# (ported from the reference client in bot/tidepool_bot.cpp) and hands the browser only the plain frame
# stream. It disappears once the transport layer speaks WebTransport/QUIC to the browser directly.
#
# Usage: python3 serve.py [--http-port 8787] [--udp-host 127.0.0.1] [--udp-port 7000]
import argparse
import asyncio
import json
import os
import socket
import struct
import time

import websockets
from websockets.http11 import Response
from websockets.datastructures import Headers

HERE = os.path.dirname(os.path.abspath(__file__))
TIDECALLER = os.path.dirname(HERE)

# Transport constants (bot/tidepool_bot.cpp, server/udp.cpp).
K_HELLO, K_CHALLENGE, K_CONNECT, K_ACCEPT, K_DATA = 1, 2, 3, 4, 5
DGRAM_MAX, DATA_HDR, HELLO_MIN = 1400, 21, 32
RESEND_NS = 250_000_000
TICK_END_OP, EXT_FIRST = 0x87, 0xA0

STATIC_ALIASES = {
    "/data/tidepool_terrain.txt": os.path.join(TIDECALLER, "terrain.txt"),
    "/data/game_data.json": os.path.join(TIDECALLER, "data", "game_data.json"),
    "/data/core.json": os.path.join(TIDECALLER, "data", "core.json"),
}
CONTENT_TYPES = {".html": "text/html; charset=utf-8", ".js": "text/javascript; charset=utf-8",
                 ".mjs": "text/javascript; charset=utf-8", ".css": "text/css; charset=utf-8",
                 ".json": "application/json", ".svg": "image/svg+xml", ".txt": "text/plain; charset=utf-8",
                 ".png": "image/png", ".ico": "image/x-icon"}
STATS = {"tick_end": 0, "ws_conns": 0, "frames": 0, "move": {"tick": 0, "seq": 0, "x": 0.0, "y": 0.0}}
ARGS = None


# ---- static ----
def _resolve(path):
    path = path.split("?", 1)[0]
    if path == "/":
        path = "/index.html"
    if path in STATIC_ALIASES:
        return STATIC_ALIASES[path]
    candidate = os.path.normpath(os.path.join(HERE, path.lstrip("/")))
    if candidate.startswith(HERE + os.sep) or candidate == HERE:
        return candidate
    return None


def process_request(connection, request):
    path = request.path.split("?", 1)[0]
    if path == "/ws":
        return None
    if path == "/stats":
        body = json.dumps(STATS).encode()
        return Response(200, "OK", Headers({"Content-Type": "application/json",
                                            "Content-Length": str(len(body))}), body)
    disk = _resolve(request.path)
    if not disk or not os.path.isfile(disk):
        return Response(404, "Not Found", Headers({"Content-Length": "0"}), b"")
    with open(disk, "rb") as handle:
        body = handle.read()
    ctype = CONTENT_TYPES.get(os.path.splitext(disk)[1], "application/octet-stream")
    return Response(200, "OK", Headers({"Content-Type": ctype, "Content-Length": str(len(body))}), body)


# ---- transport client (one per /ws connection) ----
class Transport:
    def __init__(self, sock):
        self.sock = sock
        self.nonce = os.urandom(8)
        self.session = None
        self.accepted = False
        self.recv_next = 1          # next reliable seq we expect from the server
        self.next_seq = 1           # next reliable seq we will send
        self.ack = 0                # highest contiguous server seq we have delivered + 1
        self.outgoing = []          # [seq, frames_bytes, sent_at_ns]
        self.ooo = {}               # seq -> payload bytes (server reliable, out of order)
        self.last_hello = 0

    def send_hello(self, now):
        d = bytearray(HELLO_MIN)
        d[0] = K_HELLO
        d[1:9] = self.nonce
        self.sock.send(d)
        self.last_hello = now

    def queue_frame(self, frame):
        self.outgoing.append([self.next_seq, bytes(frame), 0])
        self.next_seq += 1

    def flush(self, now):
        d = bytearray(DATA_HDR)
        d[0] = K_DATA
        struct.pack_into("<I", d, 1, self.session)
        struct.pack_into("<I", d, 5, self.recv_next)   # ack of server's reliable lane
        struct.pack_into("<I", d, 13, self.next_seq)   # rel_next
        d[17], d[18] = 0, 1                            # seg 0 of 1
        count = 0
        for m in self.outgoing:
            if m[2] and now - m[2] < RESEND_NS:
                continue
            if len(d) + 6 + len(m[1]) > DGRAM_MAX:
                break
            d += struct.pack("<IH", m[0], len(m[1])) + m[1]
            m[2] = now
            count += 1
        struct.pack_into("<H", d, 19, count)
        self.sock.send(d)


def _collect_frames(buf):
    # Plain frames [u16 len incl. opcode][payload]; stop at zero padding. Returns real-frame bytes, counts TICK_END.
    out = bytearray()
    p, n = 0, len(buf)
    while p + 3 <= n:
        length = buf[p] | (buf[p + 1] << 8)
        if length == 0:
            break
        if p + 2 + length > n:
            break
        if buf[p + 2] == TICK_END_OP:
            STATS["tick_end"] += 1
            # S_TICK_END payload: tick(u32), lastMoveSequence(u32), x(f32), y(f32), ... — this
            # connection is one player, so it is our avatar's position; the gate asserts it advances.
            if length >= 17:
                tk, sq, x, y = struct.unpack_from("<IIff", buf, p + 3)
                STATS["move"] = {"tick": tk, "seq": sq, "x": round(x, 3), "y": round(y, 3)}
        STATS["frames"] += 1
        out += buf[p:p + 2 + length]
        p += 2 + length
    return bytes(out)


async def ws_handler(connection):
    if connection.request.path.split("?", 1)[0] != "/ws":
        return
    loop = asyncio.get_running_loop()
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.connect((ARGS.udp_host, ARGS.udp_port))
    sock.setblocking(False)
    STATS["ws_conns"] += 1
    tp = Transport(sock)
    tp.send_hello(time.monotonic_ns())

    async def forward(buf):
        frames = _collect_frames(buf)
        if frames:
            await connection.send(frames)

    def on_datagram(data):
        if not data:
            return None
        kind = data[0]
        if kind == K_CHALLENGE and len(data) >= 17 and not tp.accepted:
            tp.sock.send(bytes([K_CONNECT]) + data[1:17])
        elif kind == K_ACCEPT and len(data) >= 13 and not tp.accepted:
            tp.session = struct.unpack_from("<I", data, 9)[0]
            tp.accepted = True
            tp.flush(time.monotonic_ns())
        elif kind == K_DATA and len(data) >= DATA_HDR and tp.accepted:
            acked = struct.unpack_from("<I", data, 5)[0]
            while tp.outgoing and tp.outgoing[0][0] < acked:
                tp.outgoing.pop(0)
            rel = struct.unpack_from("<H", data, 19)[0]
            pos = DATA_HDR
            deliver = bytearray()
            for _ in range(rel):
                if pos + 6 > len(data):
                    break
                seq, length = struct.unpack_from("<IH", data, pos)
                pos += 6
                if pos + length > len(data):
                    return None
                if seq >= tp.recv_next:
                    tp.ooo[seq] = bytes(data[pos:pos + length])
                pos += length
            while tp.recv_next in tp.ooo:
                deliver += tp.ooo.pop(tp.recv_next)
                tp.recv_next += 1
            tail = bytes(data[pos:])
            return bytes(deliver), tail
        return None

    async def recv_task():
        while True:
            data = await loop.sock_recv(sock, 65535)
            if not data:
                break
            res = on_datagram(data)
            if res:
                reliable, tail = res
                if reliable:
                    await forward(reliable)
                if tail:
                    await forward(tail)

    async def flush_task():
        while True:
            await asyncio.sleep(0.05)
            now = time.monotonic_ns()
            if not tp.accepted:
                if now - tp.last_hello > RESEND_NS:
                    tp.send_hello(now)
            else:
                tp.flush(now)

    async def ws_task():
        async for message in connection:
            if isinstance(message, str):
                message = message.encode()
            tp.queue_frame(message)
            if tp.accepted:
                tp.flush(time.monotonic_ns())

    tasks = [asyncio.ensure_future(t()) for t in (recv_task, flush_task, ws_task)]
    try:
        await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
    except (websockets.ConnectionClosed, ConnectionError):
        pass
    finally:
        for t in tasks:
            t.cancel()
        sock.close()
        STATS["ws_conns"] -= 1


async def main():
    global ARGS
    parser = argparse.ArgumentParser()
    parser.add_argument("--http-port", type=int, default=8787)
    parser.add_argument("--udp-host", default="127.0.0.1")
    parser.add_argument("--udp-port", type=int, default=7000)
    ARGS = parser.parse_args()
    async with websockets.serve(ws_handler, "127.0.0.1", ARGS.http_port, process_request=process_request):
        print(f"serve.py: http+ws on http://127.0.0.1:{ARGS.http_port}  ->  udp {ARGS.udp_host}:{ARGS.udp_port}", flush=True)
        await asyncio.Future()


if __name__ == "__main__":
    asyncio.run(main())

/*
 * ws_bridge.cpp
 *
 * This source file is part of the FoundationDB open source project
 *
 * Copyright 2013-2026 Apple Inc. and the FoundationDB project authors
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

// The browser's line to the Commons world: WebSocket in, UDP out.
//
// The authority (server/tidepool_server) is a UDP server whose rows live in FoundationDB. A browser
// cannot speak UDP, and the ws-to-UDP bridge that used to sit here was unshipped, so the web client had
// no way in. This is that bridge, as a Flow process: it terminates WebSocket on one TCP port through
// Net2's listener and connections, and forwards the plain frame stream — u16 little-endian length, u8
// opcode, payload — both ways, untouched. It does not parse the game protocol; a frame is a frame.
//
// One UDP socket per browser, to the authority's first port. The client's HELLO is the first datagram,
// and whatever the authority answers comes back as a binary frame.
//
// On the same port it also serves the client's static files, so the page and the /ws socket share one
// origin (a page served elsewhere cannot open the socket). A request with a WebSocket key is upgraded; any
// other GET is a file from the web root, with the client's data/ fetches coming from the data root.
//
//   ws_bridge --ws-port 8080 --udp-port 7000 --web-root game/web --data-root game/data
//
// The handshake is RFC 6455: Sec-WebSocket-Accept is base64(SHA1(key + the fixed GUID)). The client's
// frames are masked and the server's are not. A bridge that drops a connection without saying so looks
// like a dead server, so every connection logs what it carried.
#include "fdbclient/NativeAPI.h"
#include "flow/flow.h"
#include "flow/Platform.h"
#include "flow/genericactors.h"
#include "flow/IConnection.h"
#include "flow/IUDPSocket.h"
#include "flow/NetworkAddress.h"
#include "flow/serialize.h"
#include "flow/Trace.h"

#include <openssl/sha.h>

#include <algorithm>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iterator>
#include <string>
#include <vector>

namespace {

const char* WEBSOCKET_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
constexpr uint8_t OP_CONT = 0x0, OP_TEXT = 0x1, OP_BIN = 0x2, OP_CLOSE = 0x8, OP_PING = 0x9, OP_PONG = 0xA;

std::string argumentValue(int argc, char** argv, const char* name, const char* fallback) {
	for (int i = 1; i + 1 < argc; i++) {
		if (std::strcmp(argv[i], name) == 0) {
			return argv[i + 1];
		}
	}
	return fallback;
}

std::string acceptKey(const std::string& key) {
	std::string material = key + WEBSOCKET_GUID;
	unsigned char digest[SHA_DIGEST_LENGTH];
	SHA1(reinterpret_cast<const unsigned char*>(material.data()), material.size(), digest);
	const char* table = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
	std::string out;
	for (size_t i = 0; i < sizeof(digest); i += 3) {
		uint64_t bits = static_cast<uint64_t>(digest[i]) << 16;
		if (i + 1 < sizeof(digest)) {
			bits |= static_cast<uint64_t>(digest[i + 1]) << 8;
		}
		if (i + 2 < sizeof(digest)) {
			bits |= digest[i + 2];
		}
		out += table[(bits >> 18) & 63];
		out += table[(bits >> 12) & 63];
		out += i + 1 < sizeof(digest) ? table[(bits >> 6) & 63] : '=';
		out += i + 2 < sizeof(digest) ? table[bits & 63] : '=';
	}
	return out;
}

// The request head, or "" when it is not finished, or nullptr when it is not an upgrade.
std::string::size_type findHeadEnd(const std::string& buffer) {
	return buffer.find("\r\n\r\n");
}

struct Frame {
	uint8_t opcode;
	std::vector<uint8_t> payload;
};

// Client frames: masked, as a browser sends. Returns the frames complete in the buffer and how much of
// it was consumed, so the caller keeps the rest for the next read.
std::vector<Frame> decodeFrames(const std::string& buffer, size_t& consumed) {
	std::vector<Frame> frames;
	size_t offset = 0;
	while (buffer.size() - offset >= 2) {
		uint8_t first = static_cast<uint8_t>(buffer[offset]);
		uint8_t second = static_cast<uint8_t>(buffer[offset + 1]);
		uint8_t opcode = first & 0x0F;
		bool masked = (second & 0x80) != 0;
		uint64_t length = second & 0x7F;
		size_t head = 2;
		if (length == 126) {
			if (buffer.size() - offset < 4) {
				break;
			}
			length = (static_cast<uint8_t>(buffer[offset + 2]) << 8) | static_cast<uint8_t>(buffer[offset + 3]);
			head = 4;
		} else if (length == 127) {
			if (buffer.size() - offset < 10) {
				break;
			}
			length = 0;
			for (int i = 0; i < 8; i++) {
				length = (length << 8) | static_cast<uint8_t>(buffer[offset + 2 + i]);
			}
			head = 10;
		}
		uint8_t mask[4] = { 0, 0, 0, 0 };
		if (masked) {
			if (buffer.size() - offset < head + 4) {
				break;
			}
			for (int i = 0; i < 4; i++) {
				mask[i] = static_cast<uint8_t>(buffer[offset + head + i]);
			}
			head += 4;
		}
		if (buffer.size() - offset < head + length) {
			break;
		}
		Frame frame;
		frame.opcode = opcode;
		frame.payload.resize(length);
		for (uint64_t i = 0; i < length; i++) {
			uint8_t byte = static_cast<uint8_t>(buffer[offset + head + i]);
			frame.payload[i] = masked ? static_cast<uint8_t>(byte ^ mask[i % 4]) : byte;
		}
		frames.push_back(std::move(frame));
		offset += head + length;
	}
	consumed = offset;
	return frames;
}

// A server frame: unmasked, as a server sends.
std::string encodeFrame(uint8_t opcode, const uint8_t* begin, size_t length) {
	std::string out;
	out += static_cast<char>(0x80 | opcode);
	if (length < 126) {
		out += static_cast<char>(length);
	} else if (length < 65536) {
		out += static_cast<char>(126);
		out += static_cast<char>((length >> 8) & 0xFF);
		out += static_cast<char>(length & 0xFF);
	} else {
		out += static_cast<char>(127);
		for (int i = 7; i >= 0; i--) {
			out += static_cast<char>((length >> (i * 8)) & 0xFF);
		}
	}
	out.append(reinterpret_cast<const char*>(begin), length);
	return out;
}

// A SendBuffer over bytes we own: IConnection::write consumes a SendBuffer chain, so the frame is
// handed to the connection's own write path rather than to a socket written around it.
struct OwnedBuffer : SendBuffer {
	std::string bytes;
	OwnedBuffer(std::string data) : bytes(std::move(data)) {
		_data = reinterpret_cast<uint8_t*>(&bytes[0]);
		bytes_written = static_cast<int>(bytes.size());
		bytes_sent = 0;
		next = nullptr;
	}
};

// Write the whole frame through the connection, waiting for it to drain. Net2 writes as much as its
// buffer takes per call, so one write is not one frame.
Future<Void> writeFrame(Reference<IConnection> connection, std::string frame) {
	OwnedBuffer buffer(frame);
	while (true) {
		int written = connection->write(&buffer);
		if (buffer.bytes_unsent() <= 0) {
			co_return;
		}
		co_await connection->onWritable();
	}
}

// The content type for the handful of extensions the tidepool client asks for. A nullptr is the closed-world
// refusal: an extension not listed here is not served.
const char* contentType(const std::string& name) {
	auto ends = [&](const char* suffix) {
		size_t length = std::strlen(suffix);
		return name.size() >= length && name.compare(name.size() - length, length, suffix) == 0;
	};
	if (ends(".html")) {
		return "text/html; charset=utf-8";
	}
	if (ends(".js")) {
		return "text/javascript; charset=utf-8";
	}
	if (ends(".css")) {
		return "text/css; charset=utf-8";
	}
	if (ends(".json")) {
		return "application/json";
	}
	if (ends(".txt")) {
		return "text/plain; charset=utf-8";
	}
	return nullptr;
}

// Serve the tidepool client's static files on the same listener as /ws, so the page and the socket it opens
// share one origin — without that, a page served from anywhere cannot open the socket. The client's assets
// live in two source dirs: the client itself under webRoot, and the data/ files it fetch()es under dataRoot.
// This is a dev front door, not a web server: GET only, a closed set of extensions, no "..", and nothing
// outside the two roots is reachable. The whole file goes back in one HTTP/1.1 reply and the connection then
// closes.
Future<Void> serveStatic(Reference<IConnection> connection,
                         std::string head,
                         std::string webRoot,
                         std::string dataRoot,
                         UID id) {
	std::string notFound = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";

	// The request line is METHOD SP target SP HTTP/x.y, on the first line of the head.
	size_t methodEnd = head.find(' ');
	size_t targetEnd = methodEnd == std::string::npos ? std::string::npos : head.find(' ', methodEnd + 1);
	std::string method = methodEnd == std::string::npos ? std::string() : head.substr(0, methodEnd);
	std::string target = methodEnd == std::string::npos || targetEnd == std::string::npos
	                         ? std::string()
	                         : head.substr(methodEnd + 1, targetEnd - methodEnd - 1);
	size_t query = target.find('?');
	if (query != std::string::npos) {
		target.erase(query);
	}
	std::string name = target == "/" || target.empty() ? std::string("index.html")
	                                                    : target.substr(target[0] == '/' ? 1 : 0);

	const char* type = contentType(name);
	if (method != "GET" || type == nullptr || name.find("..") != std::string::npos) {
		TraceEvent("WsBridgeStatic", id).detail("Target", target).detail("Status", 404);
		co_await writeFrame(connection, notFound);
		co_return;
	}

	// data/* is the client's fetch() tree (dataRoot); everything else is the client itself (webRoot).
	std::string path =
	    name.rfind("data/", 0) == 0 ? dataRoot + "/" + name.substr(std::strlen("data/")) : webRoot + "/" + name;
	std::ifstream file(path, std::ios::binary);
	if (!file) {
		TraceEvent("WsBridgeStatic", id).detail("Name", name).detail("Status", 404);
		co_await writeFrame(connection, notFound);
		co_return;
	}
	std::string body((std::istreambuf_iterator<char>(file)), std::istreambuf_iterator<char>());
	std::string response = "HTTP/1.1 200 OK\r\nContent-Type: " + std::string(type) +
	                       "\r\nContent-Length: " + std::to_string(body.size()) +
	                       "\r\nConnection: close\r\n\r\n" + body;
	TraceEvent("WsBridgeStatic", id).detail("Name", name).detail("Bytes", body.size()).detail("Status", 200);
	co_await writeFrame(connection, response);
	co_return;
}

Future<Void> serveConnection(Reference<IConnection> connection,
                             uint16_t udpPort,
                             UID id,
                             std::string webRoot,
                             std::string dataRoot) {
	std::string buffer;
	bool upgraded = false;
	uint64_t sent = 0, received = 0;

	// The upgrade request arrives before anything else on the line. Read into a scratch buffer and append:
	// reading into the string's own storage would have to guess how much room the next read needs, and a
	// std::string that grows while you hold a pointer into it is a bug waiting for the first real request.
	uint8_t scratch[4096];
	while (!upgraded) {
		int n = connection->read(scratch, scratch + sizeof(scratch));
		if (n <= 0) {
			TraceEvent("WsBridgeClosed", id)
			    .detail("Phase", "Handshake")
			    .detail("Sent", sent)
			    .detail("Received", received);
			co_return;
		}
		buffer.append(reinterpret_cast<const char*>(scratch), n);
		auto end = findHeadEnd(buffer);
		if (end == std::string::npos) {
			if (buffer.size() > (64 << 10)) {
				TraceEvent(SevWarnAlways, "WsBridgeNoUpgrade", id).detail("Bytes", buffer.size());
				co_return;
			}
			continue;
		}
		std::string head = buffer.substr(0, end);
		buffer.erase(0, end + 4);
		auto keyAt = head.find("Sec-WebSocket-Key:");
		if (keyAt == std::string::npos) {
			// Not a WebSocket upgrade: a plain browser GET for the page or one of its assets. Serve it on
			// this same port so the page and /ws share one origin, then close.
			co_await serveStatic(connection, head, webRoot, dataRoot, id);
			co_return;
		}
		size_t keyStart = head.find(':', keyAt) + 2;
		size_t keyEnd = head.find("\r\n", keyStart);
		std::string key = head.substr(keyStart, keyEnd - keyStart);
		std::string response = "HTTP/1.1 101 Switching Protocols\r\n"
		                       "Upgrade: websocket\r\n"
		                       "Connection: Upgrade\r\n"
		                       "Sec-WebSocket-Accept: " +
		                       acceptKey(key) + "\r\n\r\n";
		co_await writeFrame(connection, response);
		upgraded = true;
		TraceEvent("WsBridgeOpen", id)
		    .detail("Peer", connection->getPeerAddress().toString())
		    .detail("UdpPort", udpPort);
	}

	Reference<IUDPSocket> udp = co_await INetworkConnections::net()->createUDPSocket(
	    NetworkAddress(IPAddress(0x7F000001), udpPort, false, false));
	uint8_t dgram[65536];

	// Both directions at once: the browser's frames to the authority, the authority's datagrams back.
	Future<Void> toAuthority = [&, udp]() -> Future<Void> {
		while (true) {
			co_await connection->onReadable();
			int n = connection->read(dgram, dgram + sizeof(dgram));
			if (n <= 0) {
				co_return;
			}
			std::string chunk(reinterpret_cast<const char*>(dgram), n);
			buffer += chunk;
			size_t consumed = 0;
			for (Frame& frame : decodeFrames(buffer, consumed)) {
				buffer.erase(0, consumed);
				consumed = 0;
				if (frame.opcode == OP_CLOSE) {
					co_return;
				}
				if (frame.opcode == OP_PING) {
					co_await writeFrame(connection, encodeFrame(OP_PONG, frame.payload.data(), frame.payload.size()));
					continue;
				}
				co_await udp->sendTo(frame.payload.data(),
				                     frame.payload.data() + frame.payload.size(),
				                     NetworkAddress(IPAddress(0x7F000001), udpPort, false, false));
				sent += frame.payload.size();
			}
			if (consumed > 0) {
				buffer.erase(0, consumed);
			}
		}
	}();

	Future<Void> toBrowser = [&, udp]() -> Future<Void> {
		while (true) {
			NetworkAddress sender;
			int n = co_await udp->receiveFrom(dgram, dgram + sizeof(dgram), &sender);
			if (n <= 0) {
				co_return;
			}
			co_await writeFrame(connection, encodeFrame(OP_BIN, dgram, n));
			received += n;
		}
	}();

	co_await waitForAll(std::vector<Future<Void>>{ toAuthority, toBrowser });
	TraceEvent("WsBridgeClosed", id).detail("Sent", sent).detail("Received", received);
	co_return;
}

Future<Void> serve(uint16_t wsPort, uint16_t udpPort, std::string webRoot, std::string dataRoot) {
	Reference<IListener> listener =
	    INetworkConnections::net()->listen(NetworkAddress(IPAddress(0), wsPort, false, false));
	TraceEvent("WsBridgeListen")
	    .detail("WebSocketPort", wsPort)
	    .detail("UdpPort", udpPort)
	    .detail("WebRoot", webRoot)
	    .detail("DataRoot", dataRoot);
	UID id = deterministicRandom()->randomUniqueID();
	// Connections run concurrently: a browser opens many short HTTP connections to load the page (and keeps
	// one long WebSocket open), so serving them one at a time stalls after the first. Each connection's future
	// is held here so Flow does not cancel it the moment it is created; finished ones are pruned so the list
	// does not grow without bound.
	std::vector<Future<Void>> inFlight;
	while (true) {
		Reference<IConnection> connection = co_await listener->accept();
		inFlight.erase(std::remove_if(inFlight.begin(),
		                              inFlight.end(),
		                              [](const Future<Void>& f) { return f.isReady(); }),
		               inFlight.end());
		inFlight.push_back(serveConnection(connection, udpPort, id, webRoot, dataRoot));
	}
}

} // namespace

int main(int argc, char** argv) {
	platformInit();
	uint16_t wsPort = static_cast<uint16_t>(std::atoi(argumentValue(argc, argv, "--ws-port", "8080").c_str()));
	uint16_t udpPort = static_cast<uint16_t>(std::atoi(argumentValue(argc, argv, "--udp-port", "7000").c_str()));
	std::string webRoot = argumentValue(argc, argv, "--web-root", "game/web");
	std::string dataRoot = argumentValue(argc, argv, "--data-root", "game/data");
	setupNetwork();
	// runNetwork() turns the network thread and returns; the actor it runs is the future handed to it, so
	// the bridge is started as a Future and the process leaves when the network does.
	Future<Void> bridge = serve(wsPort, udpPort, webRoot, dataRoot);
	runNetwork();
	flushAndExit(0);
	return 0;
}

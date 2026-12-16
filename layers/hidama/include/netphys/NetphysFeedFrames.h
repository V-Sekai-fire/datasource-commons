/*
 * NetphysFeedFrames.h
 *
 * Copyright 2026 K. S. Ernest (iFire) Lee
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

// The space feed carries opaque datagrams; the game wire's STATE frame is the server's, so the server
// encodes it before the feed publishes it.
#ifndef FDBSERVER_NETPHYS_NETPHYSFEEDFRAMES_H
#define FDBSERVER_NETPHYS_NETPHYSFEEDFRAMES_H
#pragma once

#include "wt/NetphysFeed.h"
#include "netphys/NetphysWire.h"

#include <cstdint>

namespace netphys {

// To every session that is up.
inline void publishPacket(SpaceFeed& p_feed, EntityPacket const& p_packet, uint64_t p_nowUs) {
	uint8_t bytes[ENTITY_PACKET_BYTES];
	encodeEntityPacket(p_packet, bytes);
	p_feed.publish(bytes, ENTITY_PACKET_BYTES, p_nowUs);
}

} // namespace netphys

#endif // FDBSERVER_NETPHYS_NETPHYSFEEDFRAMES_H

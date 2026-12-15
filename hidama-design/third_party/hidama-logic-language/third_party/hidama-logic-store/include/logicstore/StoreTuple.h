/*
 * StoreTuple.h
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

// The logic store's key codec: FDB string tuples (0x02, the bytes with 0x00 escaped as 0x00 0xff, 0x00),
// so any FDB client can read the store's keys. Header-only and flow-free.
#ifndef FDBSERVER_NETPHYS_STORETUPLE_H
#define FDBSERVER_NETPHYS_STORETUPLE_H
#pragma once

#include "logicstore/INetphysTxn.h"

#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

namespace netphys {
namespace store {

inline void encodeElement(std::string& out, ByteView element) {
	out.push_back('\x02');
	for (size_t i = 0; i < element.size(); i++) {
		out.push_back((char)element[i]);
		if (element[i] == 0)
			out.push_back('\xff');
	}
	out.push_back('\x00');
}
inline ByteString encodeTuple(std::vector<ByteView> const& elements) {
	std::string encoded;
	for (ByteView element : elements)
		encodeElement(encoded, element);
	return encoded;
}
// The lexicographic successor of `prefix`, so [prefix, strinc(prefix)) is the prefix range (FDB strinc).
inline ByteString strinc(ByteView prefix) {
	ByteString out(prefix);
	while (!out.empty() && (uint8_t)out.back() == 0xff)
		out.pop_back();
	if (!out.empty())
		out.back() = (char)((uint8_t)out.back() + 1);
	return out;
}
// Decode the one string tuple element that `key` adds after `prefix` (reverses encodeElement).
inline ByteString decodeTrailingElement(ByteView key, ByteView prefix) {
	if (key.size() < prefix.size() + 1 || key[prefix.size()] != '\x02')
		return ByteString();
	std::string out;
	for (size_t i = prefix.size() + 1; i < key.size();) {
		uint8_t byte = (uint8_t)key[i];
		if (byte == 0x00) {
			if (i + 1 < key.size() && (uint8_t)key[i + 1] == 0xff) {
				out.push_back('\x00');
				i += 2;
				continue;
			}
			break; // terminator
		}
		out.push_back((char)byte);
		i++;
	}
	return out;
}

} // namespace store
} // namespace netphys

#endif // FDBSERVER_NETPHYS_STORETUPLE_H

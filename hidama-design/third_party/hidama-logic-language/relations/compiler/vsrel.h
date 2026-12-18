// SPDX-License-Identifier: Apache-2.0
// vsrel.h - the canonical text form of VSEKAI_interactivity_relations: shrubbery notation (Racket Rhombus,
// read here from its published description, not from its code), translated to KHR_interactivity graph JSON.
//
//   relation appendo(l, s, out):          relation path(x, y):       run 4 (q):
//     conde                                 conde                             fives(q)
//     | l == []                             | edge(x, y)
//       s == out                            | fresh (z):                    on start:
//     | fresh (a, d, res):                      path(x, z)                    var v = 40
//         [a, & d] == l                         edge(z, y)                    v := add(v, 2)
//         [a, & res] == out                                                 branch lt(v, 41)
//         appendo(d, s, res)                                                  | log("small {v}")
//                                                                             | log("large {v}")
#pragma once
#include "vkr_core.h"
// The graph JSON of a .vsrel source. On an error it returns false with "line:col: message" in r_error, and
// r_json is untouched; the text of the result lives in the arena until vkr_arena_reset().
// With p_baked (the program's answer lines), graph 0 is the compatibility profile's plain KHR fallback.
bool vsrel_to_json(const String &p_source, String &r_json, VkrErrorText &r_error, const LocalVector<String> *p_baked = nullptr);

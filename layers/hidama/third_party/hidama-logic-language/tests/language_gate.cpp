/*
 * language_gate.cpp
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

// The answers the FlowRVStore query, ctype and REBAC guests check in simulation, asked of the engine over
// MemTxn with the same facts and rules: mime(html) is exactly text/html; ctype(/index.html) derives exactly
// text/html; alice is in exactly admins, staff and everyone over a cyclic subgroup graph; alice can read
// /secret and carol cannot.
#include "logicstore/MemTxn.h"
#include "logicstore/StoreRelations.h"
#include "relengine/RelEngine.h"

#include <algorithm>
#include <cstdio>
#include <map>
#include <optional>
#include <string>
#include <vector>

namespace {

using netphys::ByteString;
using netphys::releng::Literal;
using netphys::releng::Rule;
using netphys::releng::Term;

int failures = 0;

void expect(bool p_holds, const char* p_what) {
	std::printf("%s %s\n", p_holds ? "ok  " : "FAIL", p_what);
	failures += p_holds ? 0 : 1;
}

Literal variables(const char* p_predicate, std::vector<int> p_variableIndices) {
	Literal literal;
	literal.predicate = p_predicate;
	for (int variableIndex : p_variableIndices) {
		Term term;
		term.isVariable = true;
		term.variableIndex = variableIndex;
		literal.arguments.push_back(term);
	}
	return literal;
}

// head :- first, second, over variables only.
ByteString rule(Literal p_head, Literal p_first, Literal p_second) {
	Rule built;
	built.head = p_head;
	built.body = { p_first, p_second };
	return netphys::releng::serializeRule(built);
}

// The second column of every answer to predicate(subject, ?), in answer order.
std::vector<ByteString> answers(std::map<std::string, std::string>& r_rows,
                                const char* p_predicate,
                                const char* p_subject) {
	MemTxn reader(&r_rows);
	std::vector<std::vector<ByteString>> solutions;
	netphys::RelEngine<MemTxn>::query(reader, p_predicate, { ByteString(p_subject), std::nullopt }, solutions).get();
	std::vector<ByteString> objects;
	for (std::vector<ByteString> const& solution : solutions) {
		objects.push_back(solution.size() == 2 ? solution[1] : ByteString("<malformed>"));
	}
	return objects;
}

bool contains(std::vector<ByteString> const& p_values, const char* p_value) {
	return std::find(p_values.begin(), p_values.end(), ByteString(p_value)) != p_values.end();
}

} // namespace

int main() {
	namespace store = netphys::store;
	std::map<std::string, std::string> rows;
	MemTxn seed(&rows);
	// FlowRVStore's seedMimeTable.
	store::writeFact(seed, "mime", "html", "text/html");
	store::writeFact(seed, "mime", "css", "text/css");
	store::writeFact(seed, "mime", "mjs", "application/javascript");
	store::writeRule(seed,
	                 "ctype",
	                 "0",
	                 rule(variables("ctype", { 0, 1 }), variables("ext_of", { 0, 2 }), variables("mime", { 2, 1 })));
	// FlowRVStore's seedRebacGraph: the subgroup chain closes a cycle back to admins.
	store::writeFact(seed, "member", "alice", "admins");
	store::writeFact(seed, "member", "carol", "guests");
	store::writeFact(seed, "subgroup", "admins", "staff");
	store::writeFact(seed, "subgroup", "staff", "everyone");
	store::writeFact(seed, "subgroup", "everyone", "admins");
	store::writeFact(seed, "grant", "everyone", "/secret");
	store::writeRule(
	    seed,
	    "member",
	    "0",
	    rule(variables("member", { 0, 1 }), variables("member", { 0, 2 }), variables("subgroup", { 2, 1 })));
	store::writeRule(
	    seed,
	    "can_read",
	    "0",
	    rule(variables("can_read", { 0, 1 }), variables("member", { 0, 2 }), variables("grant", { 2, 1 })));
	seed.commit().get();

	Rule parsed;
	ByteString ctypeRule =
	    rule(variables("ctype", { 0, 1 }), variables("ext_of", { 0, 2 }), variables("mime", { 2, 1 }));
	expect(netphys::releng::deserializeRule(ctypeRule, parsed) && parsed.body.size() == 2 && parsed.variableCount == 3,
	       "serializeRule writes what deserializeRule reads");

	expect(answers(rows, "mime", "html") == std::vector<ByteString>{ "text/html" },
	       "query: mime(html) is exactly text/html");
	expect(answers(rows, "ctype", "/index.html") == std::vector<ByteString>{ "text/html" },
	       "ctype: ctype(/index.html) derives exactly text/html");
	std::vector<ByteString> groups = answers(rows, "member", "alice");
	expect(groups.size() == 3 && contains(groups, "admins") && contains(groups, "staff") &&
	           contains(groups, "everyone"),
	       "REBAC: alice is in exactly admins, staff and everyone, and the cyclic closure ends");
	expect(contains(answers(rows, "can_read", "alice"), "/secret"), "REBAC: alice can read /secret");
	expect(!contains(answers(rows, "can_read", "carol"), "/secret"), "REBAC: carol cannot read /secret");

	std::printf("%s\n", failures == 0 ? "language_gate: PASS" : "language_gate: FAIL");
	return failures == 0 ? 0 : 1;
}

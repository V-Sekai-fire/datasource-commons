// schema_as_logic_spike.cpp — RFD66606 Plan E spike: "storage schema uses the logic language."
//
// Claim to prove: the PHYSICAL storage layout of every relation (which columns are the key, which are
// the value, the key encoding) is DATA — a `schema` relation — not per-relation C++. The irreducible
// C++ is only: (1) an untyped byte key-value primitive (here a std::map; in prod the FDB get/set/range),
// (2) ONE generic, schema-driven tuple codec, and (3) ONE bootstrap: the meta-schema (the schema of the
// `schema` relation itself). Everything else — including each relation's key layout — is read as data
// through that bootstrap. Adding a relation with a DIFFERENT physical shape must need only new data.
//
// Build/run:  g++ -std=c++20 schema_as_logic_spike.cpp -o spike && ./spike

#include <cassert>
#include <cstdint>
#include <iostream>
#include <map>
#include <sstream>
#include <string>
#include <vector>

// (1) The untyped byte key-value primitive — the ENTIRE storage substrate C++ is allowed to know about.
//     Ordered (std::map) = key-ordered range semantics, like an FDB getRange; deterministic.
using ByteStore = std::map<std::string, std::string>;

// (2) The one generic tuple codec: a list of byte-string elements <-> one byte string. Length-prefixed
//     (4-byte big-endian length + bytes). Not relation-specific; the only encoder in the system.
static std::string packElements(const std::vector<std::string>& elements) {
	std::string encoded;
	for (const std::string& element : elements) {
		uint32_t length = (uint32_t)element.size();
		encoded.push_back((char)(length >> 24));
		encoded.push_back((char)(length >> 16));
		encoded.push_back((char)(length >> 8));
		encoded.push_back((char)length);
		encoded += element;
	}
	return encoded;
}
static std::vector<std::string> unpackElements(const std::string& encoded) {
	std::vector<std::string> elements;
	size_t offset = 0;
	while (offset + 4 <= encoded.size()) {
		uint32_t length = ((uint8_t)encoded[offset] << 24) | ((uint8_t)encoded[offset + 1] << 16) |
		                  ((uint8_t)encoded[offset + 2] << 8) | (uint8_t)encoded[offset + 3];
		offset += 4;
		elements.push_back(encoded.substr(offset, length));
		offset += length;
	}
	return elements;
}

static std::vector<int> parseColumnList(const std::string& commaSeparated) {
	std::vector<int> columns;
	std::stringstream stream(commaSeparated);
	std::string token;
	while (std::getline(stream, token, ','))
		if (!token.empty())
			columns.push_back(std::stoi(token));
	return columns;
}

// A schema descriptor is DATA: how a relation's columns split into key vs value. No encoding field here
// for the spike (one codec), but it would live here too — the point is the layout is data, not code.
struct Schema {
	int arity;
	std::vector<int> keyColumns;
	std::vector<int> valueColumns;
};

// (3) THE ONE BOOTSTRAP — the meta-schema: the schema of the `schema` relation itself, the one thing
//     C++ hardcodes (a system catalog's root). schema(rel, arity, keyCSV, valCSV): key=[rel], val=rest.
static const Schema metaSchema{ 4, { 0 }, { 1, 2, 3 } };

// Generic, schema-driven physical encode — identical for EVERY relation, including `schema`.
static std::string physicalKey(const std::string& relation, const Schema& schema, const std::vector<std::string>& row) {
	std::vector<std::string> keyElements{ relation };
	for (int column : schema.keyColumns)
		keyElements.push_back(row[column]);
	return packElements(keyElements);
}
static std::string physicalValue(const Schema& schema, const std::vector<std::string>& row) {
	std::vector<std::string> valueElements;
	for (int column : schema.valueColumns)
		valueElements.push_back(row[column]);
	return packElements(valueElements);
}
static void storeRow(ByteStore& store, const std::string& relation, const Schema& schema,
                     const std::vector<std::string>& row) {
	store[physicalKey(relation, schema, row)] = physicalValue(schema, row);
}
// Query by bound key-column values -> full rows (spike: functional lookup by exact key).
static std::vector<std::vector<std::string>> queryRow(ByteStore& store, const std::string& relation,
                                                      const Schema& schema,
                                                      const std::vector<std::string>& keyValues) {
	std::vector<std::string> keyElements{ relation };
	for (const std::string& value : keyValues)
		keyElements.push_back(value);
	ByteStore::iterator found = store.find(packElements(keyElements));
	if (found == store.end())
		return {};
	std::vector<std::string> values = unpackElements(found->second);
	std::vector<std::string> row(schema.arity);
	for (size_t i = 0; i < schema.keyColumns.size(); i++)
		row[schema.keyColumns[i]] = keyValues[i];
	for (size_t i = 0; i < schema.valueColumns.size() && i < values.size(); i++)
		row[schema.valueColumns[i]] = values[i];
	return { row };
}

// Read a relation's schema BY QUERYING the `schema` relation through the meta-schema bootstrap. THIS is
// where "storage schema is logic" lives: a relation's layout is data, fetched like any other row.
static Schema readSchema(ByteStore& store, const std::string& relation) {
	std::vector<std::vector<std::string>> rows = queryRow(store, "schema", metaSchema, { relation });
	assert(!rows.empty() && "schema not registered");
	std::vector<std::string>& schemaRow = rows[0]; // [rel, arity, keyCSV, valCSV]
	return Schema{ std::stoi(schemaRow[1]), parseColumnList(schemaRow[2]), parseColumnList(schemaRow[3]) };
}
// Register a relation = store a row in `schema`. Pure DATA; no code is written per relation.
static void registerSchema(ByteStore& store, const std::string& relation, int arity,
                           const std::string& keyColumns, const std::string& valueColumns) {
	storeRow(store, "schema", metaSchema, { relation, std::to_string(arity), keyColumns, valueColumns });
}

int main() {
	ByteStore store;
	int checks = 0;

	// Relation A: mime(ext, type) — key=[ext] (1 col), val=[type]. Registered as DATA only.
	registerSchema(store, "mime", 2, "0", "1");
	storeRow(store, "mime", readSchema(store, "mime"), { "html", "text/html" });
	std::vector<std::vector<std::string>> mimeRows = queryRow(store, "mime", readSchema(store, "mime"), { "html" });
	assert(mimeRows.size() == 1 && mimeRows[0][1] == "text/html");
	checks++;

	// Relation B: a DIFFERENT physical shape — holds(zone, gid, player), key=[zone,gid] (2 cols),
	// val=[player]. Added with NEW DATA ONLY; not one new line of relation-specific C++.
	registerSchema(store, "holds", 3, "0,1", "2");
	storeRow(store, "holds", readSchema(store, "holds"), { "7", "42", "101" });
	std::vector<std::vector<std::string>> holdsRows = queryRow(store, "holds", readSchema(store, "holds"), { "7", "42" });
	assert(holdsRows.size() == 1 && holdsRows[0][0] == "7" && holdsRows[0][1] == "42" && holdsRows[0][2] == "101");
	checks++;

	// Relation C: a value-heavy shape — asset(path, ctype, body), key=[path], val=[ctype,body].
	registerSchema(store, "asset", 3, "0", "1,2");
	storeRow(store, "asset", readSchema(store, "asset"), { "/i.html", "text/html", "<!doctype html>" });
	std::vector<std::vector<std::string>> assetRows = queryRow(store, "asset", readSchema(store, "asset"), { "/i.html" });
	assert(assetRows.size() == 1 && assetRows[0][1] == "text/html" && assetRows[0][2] == "<!doctype html>");
	checks++;

	// The schema relation is itself readable as data through the meta-schema (self-describing catalog).
	std::vector<std::vector<std::string>> schemaRows = queryRow(store, "schema", metaSchema, { "holds" });
	assert(schemaRows.size() == 1 && schemaRows[0][2] == "0,1");
	checks++;

	std::cout << "SPIKE PASS (" << checks << " checks): three relations of different physical shape "
	             "stored/queried with ZERO relation-specific C++ — layout is data, read through one "
	             "meta-schema; C++ = byte-KV + one generic codec.\n";
	return 0;
}

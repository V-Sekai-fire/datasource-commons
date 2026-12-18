// SPDX-License-Identifier: Apache-2.0
// vsrel.cpp - shrubbery reader and the translation to graph JSON. See vsrel.h and
// extension/VSEKAI_interactivity_relations/README.md.
#include "vsrel.h"

#include "std_interactivity.inc"
#include "vkr_core.h"

#include <cctype>
#include <cstdio>
#include <cstring>

namespace {
[[noreturn]] void fail(int p_line, int p_col, const String &p_m) {
	vkr_fail((itos(p_line) + ":" + itos(p_col) + ": " + p_m).get_data());
}
inline bool has(const LocalVector<String> &p_v, const String &p_k) {
	for (const String &p_x : p_v) {
		if (p_x == p_k) {
			return true;
		}
	}
	return false;
}

// ---- tokens ----
struct Tok {
	enum K { ID,
		NUM,
		STR,
		OP,
		OPEN,
		CLOSE,
		COMMA,
		COLON,
		BAR,
		END } k;
	String t;
	int line, col;
	bool bol;
};
LocalVector<Tok> lex(const String &p_s) {
	LocalVector<Tok> out;
	int line = 1, col = 1;
	int i = 0;
	bool bol = true;
	auto adv = [&](size_t p_n) {
		while (p_n--) {
			if (p_s[i] == '\n') {
				line++;
				col = 1;
				bol = true;
			} else {
				col++;
			}
			i++;
		}
	};
	auto push = [&](Tok::K p_k, String p_t, int p_l, int p_c) {
		out.push_back({ p_k, (p_t), p_l, p_c, bol });
		bol = false;
	};
	while (i < p_s.length()) {
		const char c = p_s[i];
		if (c == '\t') {
			fail(line, col, "tabs are not shrubbery indentation; use spaces");
		}
		if (c == ' ' || c == '\n' || c == '\r') {
			adv(1);
			continue;
		}
		if (p_s.matches_at(i, "//")) {
			while (i < p_s.length() && p_s[i] != '\n') {
				adv(1);
			}
			continue;
		}
		const int l = line, cc = col;
		if (isalpha((unsigned char)c) || c == '_') {
			size_t j = i;
			while (j < p_s.length() && (isalnum((unsigned char)p_s[j]) || p_s[j] == '_')) {
				j++;
			}
			push(Tok::ID, p_s.substr(i, j - i), l, cc);
			adv(j - i);
			continue;
		}
		// A number, signed as shrubbery's are: a '-' right before a digit is its sign unless it follows a term.
		const bool after_term = !out.is_empty() && (out[out.size() - 1].k == Tok::ID || out[out.size() - 1].k == Tok::NUM || out[out.size() - 1].k == Tok::STR || out[out.size() - 1].k == Tok::CLOSE);
		if (isdigit((unsigned char)c) || (c == '-' && i + 1 < p_s.length() && isdigit((unsigned char)p_s[i + 1]) && !after_term)) {
			size_t j = i + 1;
			while (j < p_s.length() && (isdigit((unsigned char)p_s[j]) || p_s[j] == '.')) {
				j++;
			}
			push(Tok::NUM, p_s.substr(i, j - i), l, cc);
			adv(j - i);
			continue;
		}
		if (c == '"') {
			size_t j = i + 1;
			String v;
			while (j < p_s.length() && p_s[j] != '"') {
				if (p_s[j] == '\n') {
					fail(l, cc, "unterminated string");
				}
				if (p_s[j] == '\\' && j + 1 < p_s.length()) {
					j++;
				}
				v += p_s[j++];
			}
			if (j >= p_s.length()) {
				fail(l, cc, "unterminated string");
			}
			push(Tok::STR, v, l, cc);
			adv(j + 1 - i);
			continue;
		}
		if (strchr("([{", c)) {
			push(Tok::OPEN, String::chr(c), l, cc);
			adv(1);
			continue;
		}
		if (strchr(")]}", c)) {
			push(Tok::CLOSE, String::chr(c), l, cc);
			adv(1);
			continue;
		}
		if (c == ',') {
			push(Tok::COMMA, ",", l, cc);
			adv(1);
			continue;
		}
		const char *opch = "!#$%&*+-./<=>?@^~:|'";
		if (strchr(opch, c)) {
			size_t j = i;
			while (j < p_s.length() && strchr(opch, p_s[j]) && !p_s.matches_at(j, "//")) {
				j++;
			}
			String o = p_s.substr(i, j - i);
			if (o == ":") {
				push(Tok::COLON, o, l, cc);
			} else if (o == "|") {
				push(Tok::BAR, o, l, cc);
			} else {
				push(Tok::OP, o, l, cc);
			}
			adv(j - i);
			continue;
		}
		fail(l, cc, String("unexpected character '") + c + "'");
	}
	out.push_back({ Tok::END, "", line, 1, true });
	return out;
}

// ---- the parsed representation: (group item ...), (block group ...), (alts block ...), (parens group ...) ----
struct Node {
	enum K { GROUP,
		BLOCK,
		ALTS,
		PARENS,
		BRACKETS,
		BRACES,
		ID,
		NUM,
		STR,
		OP } k;
	String t;
	int line = 0, col = 0;
	LocalVector<Node *> kids;
};
using P = Node *;
#include "sexp.h"
P mk(Node::K p_k, const Tok &p_t, String p_text = "") {
	auto n = memnew(Node);
	n->k = p_k;
	n->t = (p_text);
	n->line = p_t.line;
	n->col = p_t.col;
	return n;
}

struct Reader {
	LocalVector<Tok> t;
	int i = 0;
	explicit Reader(const String &p_s) :
			t(lex(p_s)) {}
	const Tok &cur() { return t[i]; }
	// Groups of one sequence: each starts on a new line at column `col` (the first group's), or after a comma
	// inside an opener-closer pair.
	LocalVector<P> seq(int p_col, bool p_in_pair) {
		LocalVector<P> gs;
		for (;;) {
			const Tok &t = cur();
			if (t.k == Tok::END || t.k == Tok::CLOSE) {
				break;
			}
			if (t.k == Tok::COMMA) {
				if (!p_in_pair) {
					fail(t.line, t.col, "',' separates groups only inside (), [] or {}");
				}
				i++;
				continue;
			}
			if (t.bol && !gs.is_empty() && t.col < p_col) {
				break;
			}
			if (t.bol && !gs.is_empty() && t.col > p_col && !p_in_pair) {
				fail(t.line, t.col, "this line is indented more than the group above it");
			}
			if (t.k == Tok::BAR) {
				break;
			}
			gs.push_back(group(t.col, p_in_pair));
		}
		return gs;
	}
	// A block's groups after ':' or '|': on the same line they start at the next token's column; on later
	// lines they must be indented more than `outer`.
	P block_after(const Tok &p_opener, int p_outer) {
		P b = mk(Node::BLOCK, p_opener);
		const Tok &t = cur();
		if (t.k == Tok::END || t.k == Tok::CLOSE || (t.bol && t.col <= p_outer)) {
			fail(p_opener.line, p_opener.col, "an empty block after '" + p_opener.t + "'");
		}
		b->kids = seq(t.col, false);
		return b;
	}
	P group(int p_gcol, bool p_in_pair) {
		P g = mk(Node::GROUP, cur());
		bool first = true;
		for (;;) {
			const Tok &t = cur();
			if (t.k == Tok::END || t.k == Tok::CLOSE || t.k == Tok::COMMA) {
				break;
			}
			if (t.bol && !first && t.k != Tok::BAR) {
				break;
			}
			if (t.k == Tok::BAR) {
				if (t.bol && t.col != p_gcol) {
					break;
				}
				P alts = mk(Node::ALTS, t);
				int barcol = t.col;
				while (cur().k == Tok::BAR && (!cur().bol || cur().col == barcol)) {
					const Tok bar = cur();
					i++;
					alts->kids.push_back(block_after(bar, bar.col));
				}
				g->kids.push_back(alts);
				break;
			}
			first = false;
			if (t.k == Tok::COLON) {
				const Tok colon = t;
				i++;
				if (p_in_pair) {
					// inside (), [] or {}, `name: e` is one group: its block ends at the next ',' or the close
					P b = mk(Node::BLOCK, colon);
					b->kids.push_back(group(cur().col, true));
					g->kids.push_back(b);
					continue;
				}
				g->kids.push_back(block_after(colon, p_gcol));
				continue;
			}
			if (t.k == Tok::OPEN) {
				const Tok open = t;
				i++;
				P p = mk(open.t == "(" ? Node::PARENS : open.t == "[" ? Node::BRACKETS
																	  : Node::BRACES,
						open);
				p->kids = seq(cur().col, true);
				const char close = open.t == "(" ? ')' : open.t == "[" ? ']'
																	   : '}';
				if (cur().k != Tok::CLOSE || cur().t[0] != close) {
					fail(open.line, open.col, String("no matching '") + close + "'");
				}
				i++;
				g->kids.push_back(p);
				continue;
			}
			g->kids.push_back(mk(t.k == Tok::ID ? Node::ID
							: t.k == Tok::NUM	? Node::NUM
							: t.k == Tok::STR	? Node::STR
												: Node::OP,
					t,
					t.t));
			i++;
		}
		if (g->kids.is_empty()) {
			fail(g->line, g->col, "an empty group");
		}
		(void)p_in_pair;
		return g;
	}
	LocalVector<P> document() {
		auto gs = seq(cur().col, false);
		if (cur().k != Tok::END) {
			fail(cur().line, cur().col, "unexpected '" + cur().t + "'");
		}
		return gs;
	}
};

// ---- JSON writing ----
// The shrubbery tree in its S-expression form, as Rhombus writes it: (multi (group ...) ...), (parens ...),
// (brackets ...), (braces ...), (block ...), (alts (block ...) ...), (op +); names and numbers as themselves.
String shrubbery_sexp(const P &p_node) {
	static const char *const lists[] = { "group", "block", "alts", "parens", "brackets", "braces" };
	if (p_node->k <= Node::BRACES) {
		String r = String("(") + lists[p_node->k];
		for (auto &kid : p_node->kids) {
			r += " " + shrubbery_sexp(kid);
		}
		return r + ")";
	}
	return p_node->k == Node::STR ? sexp_quote(p_node->t) : p_node->k == Node::OP ? "(op " + p_node->t + ")"
																				  : p_node->t;
}
String shrubbery_sexp(const LocalVector<P> &p_doc) {
	String r = "(multi";
	for (auto &g : p_doc) {
		r += " " + shrubbery_sexp(g);
	}
	return r + ")";
}

String q(const String &p_s) {
	String r = "\"";
	for (int ci = 0; ci < p_s.length(); ci++) {
		const char c = p_s[ci];
		if (c == '"' || c == '\\') {
			r += '\\';
		}
		r += c;
	}
	return r + "\"";
}

// ---- translation ----
enum Ty { INT = 0,
	FLOAT = 1,
	BOOL = 2,
	TERM = 3 }; // the term type is last, and present only when used
struct Src {
	String json;
}; // a value-socket source: {"node": n, "socket": s} or an inline value
struct RelInfo {
	LocalVector<String> params;
	int event = 0; // its custom event in the relational graph
	bool tabled = false;
};

struct GraphB {
	LocalVector<String> decl_json, nodes;
	LocalVector<RBMap<String, int>> flows; // node -> output socket -> target
	LocalVector<String> events, variables;
	LocalVector<int> guards; // branches whose `false` must fail
	// The failure node, built on KHR: a flow/case with no outputs. It is the last node, so every guard's
	// flow points forward to it.
	void finish() {
		if (guards.is_empty()) {
			return;
		}
		int f = node(decl("flow/case", ",\"extension\":\"VSEKAI_interactivity_relations\""));
		for (int b : guards) {
			flows[b]["false"] = f;
		}
		guards.clear();
	}
	// One declaration per operation and value sockets, as KHR_interactivity requires (equal ones are invalid).
	int decl(const String &p_op, const String &p_ext_json = "") {
		const String json = "{\"op\":" + q(p_op) + p_ext_json + "}";
		for (int i = 0; i < decl_json.size(); i++) {
			if (decl_json[i] == json) {
				return (int)i;
			}
		}
		decl_json.push_back(json);
		return (int)decl_json.size() - 1;
	}
	int node(int p_d, const String &p_rest = "") {
		nodes.push_back("\"declaration\":" + itos(p_d) + p_rest);
		flows.push_back({});
		return (int)nodes.size() - 1;
	}
	String json() const {
		String body = json_body();
		// The term type is the last type, so a graph that uses none of this extension is plain KHR_interactivity.
		const bool term = body.find("\"type\":3") != -1 || body.find("VSEKAI_interactivity_relations") != -1;
		String types = "{\"signature\":\"int\"},{\"signature\":\"float\"},{\"signature\":\"bool\"}" +
				String(term ? ",{\"signature\":\"custom\",\"extensions\":{\"VSEKAI_interactivity_relations\":{}}}" : "");
		// float2 to float4x4 and ref follow, each only when used: their indices are placeholders until now.
		int next = term ? 4 : 3;
		for (const char *vec : { "float2", "float3", "float4", "float2x2", "float3x3", "float4x4", "ref" }) {
			const String mark = String("%") + vec + "%";
			if (body.find(mark) != -1) {
				const String index = itos(next++);
				for (int at = body.find(mark); at != -1; at = body.find(mark, at)) {
					body = body.substr(0, at) + index + body.substr(at + mark.length());
				}
				types += String(",{\"signature\":\"") + vec + "\"}";
			}
		}
		return "{\"types\":[" + types + "]" + body;
	}
	String json_body() const {
		String s;
		if (!variables.is_empty()) {
			s += ",\"variables\":[";
			for (int i = 0; i < variables.size(); i++) {
				s += (i ? "," : "") + variables[i];
			}
			s += "]";
		}
		if (!events.is_empty()) {
			s += ",\"events\":[";
			for (int i = 0; i < events.size(); i++) {
				s += (i ? "," : "") + events[i];
			}
			s += "]";
		}
		s += ",\"declarations\":[";
		for (int i = 0; i < decl_json.size(); i++) {
			s += (i ? "," : "") + decl_json[i];
		}
		s += "],\"nodes\":[";
		for (size_t n = 0; n < nodes.size(); n++) {
			s += (n ? "," : "");
			s += "{" + nodes[n];
			if (!flows[n].is_empty()) {
				s += ",\"flows\":{";
				bool f = true;
				for (auto &kv : flows[n]) {
					s += (f ? "" : ",") + q(kv.key) + ":{\"node\":" + itos(kv.value) + "}";
					f = false;
				}
				s += "}";
			}
			s += "}";
		}
		return s + "]}";
	}
};
using Exits = LocalVector<Pair<int, String>>;
const String ours = ",\"extension\":\"VSEKAI_interactivity_relations\"";

struct Translator {
	RBMap<String, RelInfo> rels;
	LocalVector<String> graphs;
	int answers = 1;
	// per graph
	GraphB *graph_builder = nullptr;
	LocalVector<RBMap<String, String>> scopes;
	RBMap<String, int> khr_vars;
	bool has_tick = false; // an `on tick` handler: KHR_interactivity's event/onTick
	RBMap<String, int> custom_events; // `on name:` handlers: name -> custom event index
	// `on name(param type, ...):` handlers: name -> the event's values, in order, each "name" and its type index.
	RBMap<String, LocalVector<Pair<String, String>>> event_params;
	bool selects = false; // an `on select` handler uses KHR_node_selectability
	// A value type by name: a placeholder for float2, float3 and ref (GraphB::json numbers them).
	String type_index(const P &p_name);
	// A pointer template's {name} parameters as value sockets, each a name in scope.
	// A pointer template's parameters as value sockets, each a name in scope: [name] an int, {name} a ref
	// (KHR_interactivity's JSON Pointer Templates). A doubled bracket is a literal bracket.
	String template_values(const P &p_at, const String &p_template);

	// The standard library (std/interactivity.vsrel, embedded by xxd): each operation's name and input sockets, read
	// with the shrubbery reader from its `operation category/name(socket, ...)` groups.
	LocalVector<Pair<String, LocalVector<String>>> std_ops;
	RBMap<String, int> std_literals; // `literal type(n, ...)`: a type written as its numbers, and how many
	// `statement word category/name` and `prefix word category/name` (or `prefix word type`): word -> what it writes.
	RBMap<String, String> std_statements, std_prefixes, std_handlers; // and `handler word event/op` (on word:)
	// A statement's shape, when the library gives one: its input (name and type), the output flows its alternatives
	// go to (arms), the one its block goes to (body), and the one the goals after it continue from (next).
	struct Shape {
		String input, input_type, body, next;
		LocalVector<String> arms;
	};
	RBMap<String, Shape> std_shapes; // operation -> shape
	// Whether item p_k of p_items is the word the standard library gives the operation p_op, as a statement or a prefix.
	bool word_in(const RBMap<String, String> &p_words, const LocalVector<P> &p_items, size_t p_k, const char *p_op);
	bool word(const LocalVector<P> &p_items, size_t p_k, const char *p_op);
	bool prefix(const LocalVector<P> &p_items, size_t p_k, const char *p_op);
	// Whether a node is the word the standard library gives the event p_op after `on` (on start:, on tick:, on select n:).
	bool handler(const P &p_word, const char *p_op);
	void read_std();

	// Top-level `let name = e`: each compiled once, where first used, in a scope of its own, so every handler that uses
	// it shares its node.
	RBMap<String, P> top_lets;
	RBMap<String, String> top_let_src;
	RBMap<String, bool> top_let_busy;

	String lookup(const P &p_id) {
		for (size_t i = scopes.size(); i-- > 0;) {
			if (const String *found = scopes[i].getptr(p_id->t)) {
				return *found;
			}
		}
		if (const String *found = top_let_src.getptr(p_id->t)) {
			return *found;
		}
		if (const P *g = top_lets.getptr(p_id->t)) {
			if (top_let_busy.has(p_id->t)) {
				fail(p_id->line, p_id->col, "let " + p_id->t + " uses itself");
			}
			top_let_busy[p_id->t] = true;
			LocalVector<RBMap<String, String>> outer = scopes;
			scopes.clear();
			scopes.push_back({});
			const String src = expr((*g)->kids, 3, (*g)->kids.size());
			scopes = outer;
			top_let_src[p_id->t] = src;
			return src;
		}
		if (const int *v = khr_vars.getptr(p_id->t)) {
			int n = graph_builder->node(graph_builder->decl("variable/get"),
					",\"configuration\":{\"variable\":{\"value\":[" + itos(*v) + "]}}");
			return "{\"node\":" + itos(n) + "}";
		}
		if (rels.has(p_id->t) || custom_events.has(p_id->t)) {
			fail(p_id->line, p_id->col, "'" + p_id->t + "' is a " + (rels.has(p_id->t) ? "relation" : "custom event") + ", called as a goal, not a value");
		}
		fail(p_id->line, p_id->col, "'" + p_id->t + "' is not a parameter, fresh variable or variable in scope");
	}
	static String lit(Ty p_t, const String &p_v) {
		return "{\"value\":[" + p_v + "],\"type\":" + itos(p_t) + "}";
	}
	String node_src(int p_n) { return "{\"node\":" + itos(p_n) + "}"; }
	String term_decl(const String &p_op, const String &p_ins) {
		return ours + (p_ins.is_empty() ? "" : ",\"inputValueSockets\":{" + p_ins + "}") +
				",\"outputValueSockets\":{\"value\":{\"type\":3}}";
	}

	// A constant as the term type's inline JSON (an int, a float, a bool, a term), or false. The empty list is null.
	static bool const_json(const String &p_src, String &r_json) {
		if (p_src == "{\"type\":" + itos(TERM) + "}") {
			r_json = "null";
			return true;
		}
		const String head = "{\"value\":[";
		if (!p_src.begins_with(head)) {
			return false;
		}
		for (int t : { INT, FLOAT, BOOL, TERM }) {
			const String tail = "],\"type\":" + itos(t) + "}";
			const int at = p_src.length() - tail.length();
			if (at > head.length() && p_src.substr(at) == tail) {
				r_json = p_src.substr(head.length(), at - head.length());
				return true;
			}
		}
		return false;
	}
	// A pair, or, when both halves are constants and the rest is a list, one inline list (KHR's JSON arrays).
	String pair(const String &p_first, const String &p_rest) {
		String fj, rj;
		if (const_json(p_first, fj) && const_json(p_rest, rj) && (rj == "null" || rj.begins_with("["))) {
			const String list = rj == "null" ? "[" + fj + "]" : "[" + fj + "," + rj.substr(1);
			return "{\"value\":[" + list + "],\"type\":" + itos(TERM) + "}";
		}
		int n = graph_builder->node(graph_builder->decl("type/tuple", term_decl("type/tuple", "\"first\":{\"type\":3},\"rest\":{\"type\":3}")),
				",\"values\":{\"first\":" + p_first + ",\"rest\":" + p_rest + "}");
		return node_src(n);
	}
	// name(a, ...) or name(socket: a, ...): the operation called name (or category/name), its input value sockets given in
	// the order the specification lists them or by name. float2(...) to float4x4(...) of numbers are inline values of
	// that type. math/switch takes its cases from the numbered sockets.
	String call(const P &p_at, const String &p_name, const P &p_args);

	// An expression: items of a group (no block). There are no operators: an operation is a call by its name.
	// A value that is one of KHR_interactivity's, from khr_expr; empty for any other.
	String khr_expr(const LocalVector<P> &p_it, size_t p_b, size_t p_e);

	String expr(const LocalVector<P> &p_it, size_t p_b, size_t p_e) {
		if (p_b >= p_e) {
			fail(0, 0, "an empty expression");
		}
		// KHR_interactivity's values: calls, .socket, pointer reads and refs (vsrel_interactivity.h)
		if (String r = khr_expr(p_it, p_b, p_e); !r.is_empty()) {
			return r;
		}
		const P &x = p_it[p_b];
		if (p_e - p_b == 2 && x->k == Node::OP && x->t == "#'" && p_it[p_b + 1]->k == Node::ID) {
			// a symbol is an inline value of the term type: its name, a JSON string
			return "{\"value\":[" + q(p_it[p_b + 1]->t) + "],\"type\":" + itos(TERM) + "}";
		}
		if (p_e - p_b == 2 && x->k == Node::ID && p_it[p_b + 1]->k == Node::PARENS && x->t == "pair") {
			if (p_it[p_b + 1]->kids.size() != 2) {
				fail(x->line, x->col, "pair takes two arguments: first, rest");
			}
			String h = expr(p_it[p_b + 1]->kids[0]->kids, 0, p_it[p_b + 1]->kids[0]->kids.size()),
				   t = expr(p_it[p_b + 1]->kids[1]->kids, 0, p_it[p_b + 1]->kids[1]->kids.size());
			return pair(h, t);
		}
		if (p_e - p_b != 1) {
			for (size_t k = p_b; k < p_e; k++) {
				if (p_it[k]->k == Node::OP) {
					fail(p_it[k]->line, p_it[k]->col, "'" + p_it[k]->t + "' is not an operation: there are no infix operators; call the operation by name, such as add(a, b)");
				}
			}
			fail(x->line, x->col, "cannot read this as a term");
		}
		if (x->k == Node::PARENS && x->kids.size() == 1) {
			return expr(x->kids[0]->kids, 0, x->kids[0]->kids.size());
		}
		if (x->k == Node::BRACKETS) {
			// [a, b] is a list; [a, & d] ends in d (Rhombus's rest notation, Elixir's [a | d]).
			size_t items = x->kids.size();
			String tail;
			if (items && !x->kids.back()->kids.is_empty() && x->kids.back()->kids[0]->k == Node::OP &&
					x->kids.back()->kids[0]->t == "&") {
				auto &g = x->kids.back()->kids;
				tail = expr(g, 1, g.size());
				items--;
				if (!items) {
					fail(x->line, x->col, "[& d] needs at least one item before the rest");
				}
			} else {
				// the empty list is the term type's type-default: a value source with a type and nothing else
				tail = "{\"type\":" + itos(TERM) + "}";
			}
			for (size_t k = items; k-- > 0;) {
				tail = pair(expr(x->kids[k]->kids, 0, x->kids[k]->kids.size()), tail);
			}
			return tail;
		}
		if (x->k == Node::NUM) {
			return x->t.find_char('.') == -1 ? lit(INT, x->t) : lit(FLOAT, x->t);
		}
		if (x->k == Node::ID && (x->t == "true" || x->t == "false")) {
			return lit(BOOL, x->t);
		}
		if (x->k == Node::ID) {
			return lookup(x);
		}
		fail(x->line, x->col, "cannot read this as a term");
	}
	String group_expr(const P &p_g) { return expr(p_g->kids, 0, p_g->kids.size()); }

	// A block of goals: conjunction, linked by flows. Returns (head node, exits).
	Pair<int, Exits> goals(const P &p_block) {
		int head = -1;
		Exits ex;
		for (auto &g : p_block->kids) {
			auto [h, e] = goal(g);
			if (h < 0) {
				continue; // a let: no flow
			}
			if (head < 0) {
				head = h;
			} else {
				for (auto &[n, s] : ex) {
					graph_builder->flows[n][s] = h;
				}
			}
			ex = e;
		}
		return { head, ex };
	}
	// name(a, ...) as a goal, when name is a custom event (an `on name:` handler): event/send with its values.
	Pair<int, Exits> send_event(const P &p_name, const P &p_args);

	// A statement with a shape in the library: word input, then its alternatives (| goals ...) or its block (: goals).
	Pair<int, Exits> shaped(const String &p_op, const Shape &p_shape, const LocalVector<P> &p_it);

	// A goal that is none of KHR_interactivity's statements, from khr_goal.
	static constexpr int NOT_KHR = -2;
	Pair<int, Exits> khr_goal(const P &p_g);

	Pair<int, Exits> goal(const P &p_g) {
		auto &it = p_g->kids;
		const P &x = it[0];
		auto is = [&](size_t p_k, Node::K p_kind, const char *p_t = nullptr) {
			return p_k < it.size() && it[p_k]->k == p_kind && (!p_t || it[p_k]->t == p_t);
		};
		// a == b (keywords first: `branch a == b`, `while a == b` and `switch` are not guards)
		const bool keyword = word(it, 0, "flow/branch") || word(it, 0, "flow/while") || word(it, 0, "flow/switch");
		if (!keyword) {
			for (size_t k = 1; k + 1 < it.size(); k++) {
				if (it[k]->k == Node::OP && it[k]->t == "==") {
					String a = expr(it, 0, k), b = expr(it, k + 1, it.size());
					int eq = graph_builder->node(graph_builder->decl("type/match",
														 ours + ",\"inputValueSockets\":{\"a\":{\"type\":3},\"b\":{\"type\":3}},"
																"\"outputValueSockets\":{\"value\":{\"type\":2}}"),
							",\"values\":{\"a\":" + a + ",\"b\":" + b + "}");
					int br = graph_builder->node(graph_builder->decl("flow/branch"), ",\"values\":{\"condition\":" + node_src(eq) + "}");
					graph_builder->guards.push_back(
							br); // `false` flows to the graph's empty flow/case: a failed unification fails
					return { br, { { br, "true" } } };
				}
			}
		}
		// KHR_interactivity's statements, from the standard library (vsrel_interactivity.h)
		if (auto r = khr_goal(p_g); r.first != NOT_KHR) {
			return r;
		}
		if (is(0, Node::ID, "conde")) {
			if (it.size() != 2 || it[1]->k != Node::ALTS) {
				fail(x->line, x->col, "conde takes alternatives: | goals ...");
			}
			int ch = graph_builder->node(graph_builder->decl("flow/case", ours));
			Exits ex;
			int k = 0;
			for (auto &arm : it[1]->kids) {
				auto [h, e] = goals(arm);
				char id[16]; // "a" and any int: no truncation
				snprintf(id, sizeof id, "a%03d", k++);
				graph_builder->flows[ch][id] = h;
				ex.append_array(e);
			}
			return { ch, ex };
		}
		if (is(0, Node::ID, "fresh")) {
			if (it.size() != 3 || it[1]->k != Node::PARENS || it[2]->k != Node::BLOCK) {
				fail(x->line, x->col, "fresh (a, b): goals");
			}
			// Names must be fresh: no shadowing of an outer parameter or a KHR custom var.
			for (auto &v : it[1]->kids) {
				if (v->kids.size() != 1 || v->kids[0]->k != Node::ID) {
					fail(v->line, v->col, "fresh names one variable per entry");
				}
				if (scopes.back().has(v->kids[0]->t) || khr_vars.has(v->kids[0]->t)) {
					fail(v->line, v->col, "fresh variable " + v->kids[0]->t + " shadows a parameter or KHR variable");
				}
			}
			scopes.push_back({});
			for (auto &v : it[1]->kids) {
				if (v->kids.size() != 1 || v->kids[0]->k != Node::ID) {
					fail(v->line, v->col, "fresh names one variable per entry");
				}
				int n = graph_builder->node(graph_builder->decl("match/fresh", term_decl("match/fresh", "")));
				scopes.back()[v->kids[0]->t] = node_src(n);
			}
			auto r = goals(it[2]);
			scopes.pop_back();
			return r;
		}
		if (it.size() == 2 && is(0, Node::ID) && is(1, Node::PARENS)) {
			// One namespace: name(a, ...) as a goal applies a relation or sends a custom event.
			const RelInfo *r = rels.getptr(x->t);
			if (!r && custom_events.has(x->t)) {
				return send_event(x, it[1]);
			}
			if (!r) {
				for (const auto &entry : std_ops) {
					if (entry.first == x->t || entry.first.substr(entry.first.find_char('/') + 1) == x->t) {
						fail(x->line, x->col, "'" + x->t + "' is an operation, which gives a value: write it where a value goes");
					}
				}
				fail(x->line, x->col, "'" + x->t + "' is not a relation or an event (on " + x->t + ":); a goal calls one of those");
			}
			if (it[1]->kids.size() != r->params.size()) {
				fail(x->line, x->col, x->t + " takes " + itos(r->params.size()) + " arguments");
			}
			String vals, ins;
			for (size_t k = 0; k < it[1]->kids.size(); k++) {
				vals += (k ? "," : "") + q(r->params[k]) + ":" + group_expr(it[1]->kids[k]);
				ins += (k ? "," : "") + q(r->params[k]) + ":{\"type\":3}";
			}
			int n = graph_builder->node(graph_builder->decl("event/apply", ours + ",\"inputValueSockets\":{" + ins + "}"),
					",\"configuration\":{\"event\":{\"value\":[" + itos(r->event) + "]}},\"values\":{" + vals + "}");
			return { n, { { n, "out" } } };
		}
		fail(x->line, x->col, "not a goal: expected a == b, conde, fresh, let, sequence, branch, log(...), name(...), v := e, delay seconds or pointer type \"path\" := e");
	}

	void begin_graph(GraphB &p_g) {
		graph_builder = &p_g;
		begin_scope();
		khr_vars.clear();
	}
	void begin_scope() {
		scopes.clear();
		scopes.push_back({});
	}

	const LocalVector<String> *baked = nullptr; // the program's answers, for the compatibility profile's fallback

	// The compatibility profile's fallback: a plain KHR_interactivity graph that logs the program's answers.
	String fallback_graph() {
		GraphB gb;
		begin_graph(gb);
		int prev = gb.node(gb.decl("event/onStart")), out = 0;
		const char *socket = "out";
		for (const String &line : *baked) {
			if (line.find_char('{') != -1) {
				fail(1, 1, "a baked answer holds '{', which debug/log would read as a placeholder");
			}
			int n = gb.node(gb.decl("debug/log"), ",\"configuration\":{\"severity\":{\"value\":[0]},\"message\":{\"value\":[" + q(line) + "]}}");
			gb.flows[prev][socket] = n;
			prev = n;
			out++;
		}
		(void)out;
		return gb.json();
	}

	// KHR_interactivity's handlers: khr_scan finds them and numbers the custom events after the relations; khr_build
	// builds the tick and each handler once on start has declared the variables.
	void khr_scan(const LocalVector<P> &p_doc, int next_event, LocalVector<P> &handlers);
	void khr_build(GraphB &all, int next_event, const P &tick_group, const LocalVector<P> &handlers);

	String translate(const LocalVector<P> &p_doc) {
		read_std();
		// top-level lets, compiled where first used
		for (auto &g : p_doc) {
			auto &it = g->kids;
			if (it.size() >= 4 && it[0]->k == Node::ID && it[0]->t == "let" && it[1]->k == Node::ID && it[2]->k == Node::OP &&
					it[2]->t == "=") {
				if (top_lets.has(it[1]->t)) {
					fail(g->line, g->col, "let " + it[1]->t + " is defined twice");
				}
				top_lets[it[1]->t] = g;
			}
		}
		// relations first, so any entry can call any relation
		int next_event = 0;
		P tick_group = nullptr;
		for (auto &g : p_doc) {
			auto &it = g->kids;
			size_t k = 0;
			bool tabled = false;
			if (it[0]->k == Node::ID && it[0]->t == "tabled") {
				fail(it[0]->line, it[0]->col, "every relation is tabled; write relation, not tabled relation");
			}
			if (k < it.size() && it[k]->k == Node::ID && it[k]->t == "relation" && !tabled) {
				if (it.size() != k + 4 || it[k + 1]->k != Node::ID || it[k + 2]->k != Node::PARENS ||
						it[k + 3]->k != Node::BLOCK) {
					fail(g->line, g->col, "relation name(params): goals");
				}
				RelInfo ri;
				ri.event = next_event++;
				ri.tabled = tabled;
				for (auto &p : it[k + 2]->kids) {
					if (p->kids.size() != 1 || p->kids[0]->k != Node::ID) {
						fail(p->line, p->col, "a parameter is one name");
					}
					if (has(ri.params, p->kids[0]->t)) {
						fail(p->line, p->col, "parameter names in a relation must be distinct");
					}
					ri.params.push_back(p->kids[0]->t);
				}
				if (rels.has(it[k + 1]->t)) {
					fail(g->line, g->col, "relation " + it[k + 1]->t + " is defined twice");
				}
				if (top_lets.has(it[k + 1]->t)) {
					fail(g->line, g->col, "relation " + it[k + 1]->t + " has the name of a let: one name, one meaning");
				}
				rels[it[k + 1]->t] = ri;
			}
			if (it[k]->k == Node::ID && it[k]->t == "on" && it.size() > k + 1 &&
					handler(it[k + 1], "event/onTick")) {
				if (has_tick) {
					fail(g->line, g->col, "a file has at most one on tick");
				}
				has_tick = true;
				tick_group = g;
			}
		}
		// KHR_interactivity's handlers: on select, on tick and on name (vsrel_interactivity.h).
		LocalVector<P> handlers;
		khr_scan(p_doc, next_event, handlers);
		// One graph: each relation is a custom event with its event/receive, the program an event/onStart.
		String main_graph;
		int mains = 0;
		graphs.resize(1);
		GraphB all;
		begin_graph(all);
		for (auto &g : p_doc) {
			auto &it = g->kids;
			size_t k = 0;
			const P &head = it[k];
			if (head->k == Node::ID && head->t == "relation") {
				const RelInfo &ri = rels[it[k + 1]->t];
				GraphB &gb = all;
				begin_scope();
				String ev = "{\"id\":" + q(it[k + 1]->t) + ",\"values\":{";
				for (size_t p = 0; p < ri.params.size(); p++) {
					ev += (p ? "," : "") + q(ri.params[p]) + ":{\"type\":3}";
				}
				gb.events.push_back(ev + "}}");
				int recv = gb.node(gb.decl("event/receive"), ",\"configuration\":{\"event\":{\"value\":[" + itos(ri.event) + "]}}");
				for (auto &p : ri.params) {
					scopes.back()[p] = "{\"node\":" + itos(recv) + ",\"socket\":" + q(p) + "}";
				}
				auto [h, ex] = goals(it[k + 3]);
				gb.flows[recv]["out"] = h;
				(void)ex;
				continue;
			}
			if (head->k == Node::ID && head->t == "on" && it.size() > 1 && !handler(it[1], "event/onStart") &&
					!handler(it[1], "event/onTick")) {
				continue; // a handler: compiled after on start, which declares the variables
			}
			if (head->k == Node::ID && head->t == "on" && it.size() > 1 && handler(it[1], "event/onTick")) {
				if (it.size() != 3 || it[2]->k != Node::BLOCK) {
					fail(head->line, head->col, "on tick: goals");
				}
				continue;
			}
			if (head->k == Node::ID && (head->t == "run" || head->t == "on")) {
				GraphB &gb = all;
				begin_scope();
				mains++;
				LocalVector<String> qv;
				P body;
				if (head->t == "run") {
					size_t a = 1;
					answers = 0;
					if (a < it.size() && it[a]->k == Node::NUM) {
						answers = (int)it[a++]->t.to_int();
					}
					if (it.size() != a + 2 || it[a]->k != Node::PARENS || it[a + 1]->k != Node::BLOCK) {
						fail(head->line, head->col, "run [count] (vars): goals");
					}
					for (auto &v : it[a]->kids) {
						if (v->kids.size() != 1 || v->kids[0]->k != Node::ID) {
							fail(v->line, v->col, "a query variable is one name");
						}
						if (has(qv, v->kids[0]->t)) {
							fail(v->line, v->col, "query variable names in run must be distinct");
						}
						qv.push_back(v->kids[0]->t);
						scopes.back()[qv.back()] =
								node_src(gb.node(gb.decl("match/fresh", term_decl("match/fresh", ""))));
					}
					body = it[a + 1];
				} else {
					if (it.size() != 3 || !handler(it[1], "event/onStart") || it[2]->k != Node::BLOCK) {
						fail(head->line, head->col, "on start: goals");
					}
					answers = 1;
					body = it[2];
				}
				// `var name = literal` lines declare KHR custom variables
				Node *blk = memnew(Node(*body));
				blk->kids.clear();
				for (auto &gg : body->kids) {
					auto &v = gg->kids;
					if (v.size() == 4 && v[0]->k == Node::ID && v[0]->t == "var" && v[1]->k == Node::ID &&
							v[2]->k == Node::OP && v[2]->t == "=") {
						const P &val = v[3];
						Ty t = val->k == Node::NUM ? (val->t.find_char('.') == -1 ? INT : FLOAT) : BOOL;
						if (val->k != Node::NUM && !(val->k == Node::ID && (val->t == "true" || val->t == "false"))) {
							fail(val->line, val->col, "a var starts as a number or boolean");
						}
						if (khr_vars.has(v[1]->t)) {
							fail(gg->line, gg->col, "var " + v[1]->t + " is declared twice");
						}
						if (rels.has(v[1]->t) || custom_events.has(v[1]->t) || top_lets.has(v[1]->t)) {
							fail(gg->line, gg->col, "var " + v[1]->t + " has the name of a relation, an event or a let: one name, one meaning");
						}
						khr_vars[v[1]->t] = (int)gb.variables.size();
						gb.variables.push_back("{\"name\":" + q(v[1]->t) + ",\"type\":" + itos(t) + ",\"value\":[" + val->t + "]}");
					} else {
						blk->kids.push_back(gg);
					}
				}
				int start = gb.node(gb.decl("event/onStart"));
				auto [h, ex] = goals(blk);
				gb.flows[start]["out"] = h;
				if (!qv.is_empty()) { // run prints its query variables, one line per answer
					String msg, vals;
					for (size_t v = 0; v < qv.size(); v++) {
						msg += (v ? " " : "") + String("{") + qv[v] + "}";
						vals += (v ? "," : "") + q(qv[v]) + ":" + scopes.back()[qv[v]];
					}
					int lg = gb.node(gb.decl("debug/log"),
							",\"configuration\":{\"severity\":{\"value\":[0]},\"message\":{\"value\":[" +
									q(msg) + "]}},\"values\":{" + vals + "}");
					for (auto &[n, s] : ex) {
						gb.flows[n][s] = lg;
					}
				}
				continue;
			}
			if (head->k == Node::ID && head->t == "let") {
				continue;
			}
			fail(g->line, g->col, "a top-level group is let, relation, tabled relation, run, on start or on a handler");
		}
		khr_build(all, next_event, tick_group, handlers);
		// One run or on start; a file of handlers alone (on select, on tick, on name) needs neither.
		if (mains > 1 || (mains == 0 && handlers.is_empty() && !has_tick)) {
			fail(1, 1, "a file holds exactly one run or on start, or handlers alone");
		}
		all.finish();
		main_graph = all.json();
		graphs[0] = main_graph;
		// The extension appears only when one of its operations is used, and never in extensionsRequired:
		// a viewer with KHR_interactivity alone must lower or bake its operations.
		bool ours = !rels.is_empty();
		for (auto &gj : graphs) {
			ours |= gj.find("VSEKAI_interactivity_relations") != -1;
		}
		// The compatibility profile: graph 0 is plain KHR_interactivity and behaves as the program does; the
		// relational program moves to the end, named by the extension's `graph`. A plain program is its own fallback.
		String graph_property;
		if (ours && baked) {
			graphs.push_back(main_graph);
			graph_property = ",\"graph\":" + itos(graphs.size() - 1);
			graphs[0] = fallback_graph();
		}
		String used = String("[\"KHR_interactivity\"") + (selects ? ",\"KHR_node_selectability\"" : "") +
				(ours ? ",\"VSEKAI_interactivity_relations\"]" : "]");
		String out = "{\"asset\":{\"version\":\"2.0\"},\"extensionsUsed\":" + used + ",\"extensions\":{";
		if (ours) {
			String members = answers != 1 ? ",\"answers\":" + itos(answers) : "";
			members += graph_property;
			out += "\"VSEKAI_interactivity_relations\":{" + members.substr(1) + "},";
		}
		out += "\"KHR_interactivity\":{\"graph\":0,\"graphs\":[";
		for (size_t k = 0; k < graphs.size(); k++) {
			out += (k ? "," : "") + graphs[k];
		}
		return out + "]}}}";
	}
};
#include "vsrel_interactivity.h"
} // namespace

bool vsrel_to_json(const String &p_source, String &r_json, VkrErrorText &r_error, const LocalVector<String> *p_baked) {
	VKR_TRY(r_error);
	Reader r(p_source);
	LocalVector<P> doc = r.document();
	Translator t;
	t.baked = p_baked;
	String json = t.translate(doc) + "\n";
	VKR_END_TRY();
	r_json = json;
	return true;
}

#ifdef VSREL_MAIN
// A source's tokens as std/shrubbery.vsrel's lex gives them: ((kind (code ...) line column first-on-line) ...).
static String tokens_text(const LocalVector<Tok> &p_tokens) {
	static const char *const kinds[] = { "id", "num", "str", "op", "open", "close", "comma", "colon", "bar", "end" };
	String r = "(";
	for (size_t k = 0; k < p_tokens.size(); k++) {
		const Tok &t = p_tokens[k];
		String codes;
		for (int j = 0; j < t.t.length(); j++) {
			codes += (j ? " " : "") + itos((unsigned char)t.t[j]);
		}
		r += String(k ? " " : "") + "(" + kinds[t.k] + " (" + codes + ") " + itos(t.line) + " " + itos(t.col) + " " + (t.bol ? "true" : "false") + ")";
	}
	return r + ")";
}

// A source's shrubbery tree as an S-expression, its tokens, or an S-expression read and written again.
static bool sexp_text(bool p_shrubbery, const String &p_source, String &r_text, VkrErrorText &r_error, bool p_tokens = false) {
	VKR_TRY(r_error);
	if (p_tokens) {
		r_text = tokens_text(lex(p_source)) + "\n";
	} else if (p_shrubbery) {
		Reader reader(p_source);
		r_text = shrubbery_sexp(reader.document()) + "\n";
	} else {
		int at = 0;
		r_text = sexp_print(sexp_read(p_source, at)) + "\n";
	}
	VKR_END_TRY();
	return true;
}

int main(int p_argc, char **p_argv) {
	// --bake <answers.txt>: the compatibility profile's fallback, from a run's output (lines of "--" separate answers).
	LocalVector<String> baked;
	bool bake = false;
	if (p_argc == 5 && String(p_argv[1]) == "--bake") {
		LocalVector<char> text;
		if (!read_file(p_argv[2], text)) {
			fprintf(stderr, "vsrel_to_json: cannot read %s\n", p_argv[2]);
			return 2;
		}
		String line;
		for (char c : text) {
			if (c != '\n') {
				line += c;
				continue;
			}
			if (line != "--") {
				baked.push_back(line);
			}
			line = "";
		}
		bake = true;
		p_argv += 2;
		p_argc -= 2;
	}
	// --shrubbery: the source's shrubbery tree as an S-expression; --sexp: an S-expression read and written again.
	if (p_argc == 4 && (String(p_argv[1]) == "--shrubbery" || String(p_argv[1]) == "--sexp" || String(p_argv[1]) == "--tokens")) {
		LocalVector<char> bytes;
		if (!read_file(p_argv[2], bytes)) {
			fprintf(stderr, "vsrel_to_json: cannot read %s\n", p_argv[2]);
			return 2;
		}
		String text;
		VkrErrorText error;
		if (!sexp_text(String(p_argv[1]) == "--shrubbery", String(bytes.ptr(), (int)bytes.size()), text, error, String(p_argv[1]) == "--tokens")) {
			fprintf(stderr, "%s:%s\n", p_argv[2], error.text);
			return 1;
		}
		return write_file(p_argv[3], text.get_data(), text.length()) ? 0 : 2;
	}
	if (p_argc != 3) {
		fprintf(stderr, "usage: vsrel_to_json [--bake <answers.txt>] <in.vsrel> <out.json> | --shrubbery|--tokens <in.vsrel> <out.sexp> | --sexp <in.sexp> <out.sexp>\n");
		return 2;
	}
	LocalVector<char> bytes;
	if (!read_file(p_argv[1], bytes)) {
		fprintf(stderr, "vsrel_to_json: cannot read %s\n", p_argv[1]);
		return 2;
	}
	String json;
	VkrErrorText error;
	if (!vsrel_to_json(String(bytes.ptr(), (int)bytes.size()), json, error, bake ? &baked : nullptr)) {
		fprintf(stderr, "%s:%s\n", p_argv[1], error.text);
		return 1;
	}
	if (!write_file(p_argv[2], json.get_data(), json.length())) {
		fprintf(stderr, "vsrel_to_json: cannot write %s\n", p_argv[2]);
		return 2;
	}
	return 0;
}
#endif

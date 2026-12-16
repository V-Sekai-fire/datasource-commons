// SPDX-License-Identifier: Apache-2.0
// vkrc - compile KHR_interactivity behavior graphs (with VSEKAI_interactivity_relations) to the microKanren
// goal bytecode of ../runtime/vkr.h, and write it into a copy of the guest ELF.
//
//   vkrc <asset.gltf> <out.vkr>                     the bytecode alone (for vkr_native)
//   vkrc <asset.gltf> <guest.elf> <out.elf>         a guest ELF that runs the asset's default graph
//
// Semantics are in ../extension/VSEKAI_interactivity_relations/README.md. Every KHR operation is a goal: flow/sequence
// is conjunction, flow/branch a disjunction on its condition, math/eq unification; relations are custom events of the graph,
// reached through event/apply (configured with the relation's custom event), each call delayed as microKanren delays it.
#include "../runtime/vkr.h"

#include <algorithm>
#include <array>
#include <climits>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <deque>
#include <fstream>
#include <map>
#include <memory>
#include <sstream>
#include <stdexcept>
#include <string>
#include <vector>

// ---- a small JSON reader ----
struct J {
	enum K { NUL,
		BOOL,
		NUM,
		STR,
		ARR,
		OBJ } k = NUL;
	bool b = false;
	double n = 0;
	int64_t n64 = 0;
	bool integral = false;
	std::string s;
	std::vector<J> a;
	std::vector<std::pair<std::string, J>> o;
	const J *get(const std::string &p_key) const {
		for (auto &p : o) {
			if (p.first == p_key) {
				return &p.second;
			}
		}
		return nullptr;
	}
	const J &at(const std::string &p_key) const {
		const J *j = get(p_key);
		if (!j) {
			throw std::runtime_error("missing \"" + p_key + "\"");
		}
		return *j;
	}
};
struct Reader {
	const std::string &t;
	size_t i = 0;
	explicit Reader(const std::string &p_s) :
			t(p_s) {}
	void ws() {
		while (i < t.size() && strchr(" \t\r\n", t[i])) {
			i++;
		}
	}
	[[noreturn]] void bad(const char *p_what) {
		throw std::runtime_error(std::string("JSON: ") + p_what + " at byte " + std::to_string(i));
	}
	J value() {
		ws();
		if (i >= t.size()) {
			bad("unexpected end");
		}
		J j;
		char c = t[i];
		if (c == '{') {
			j.k = J::OBJ;
			i++;
			ws();
			if (t[i] == '}') {
				i++;
				return j;
			}
			for (;;) {
				ws();
				std::string key = str();
				ws();
				if (t[i++] != ':') {
					bad("expected ':'");
				}
				j.o.emplace_back(key, value());
				ws();
				if (t[i] == ',') {
					i++;
					continue;
				}
				if (t[i] == '}') {
					i++;
					return j;
				}
				bad("expected ',' or '}'");
			}
		}
		if (c == '[') {
			j.k = J::ARR;
			i++;
			ws();
			if (t[i] == ']') {
				i++;
				return j;
			}
			for (;;) {
				j.a.push_back(value());
				ws();
				if (t[i] == ',') {
					i++;
					continue;
				}
				if (t[i] == ']') {
					i++;
					return j;
				}
				bad("expected ',' or ']'");
			}
		}
		if (c == '"') {
			j.k = J::STR;
			j.s = str();
			return j;
		}
		if (!t.compare(i, 4, "true")) {
			i += 4;
			j.k = J::BOOL;
			j.b = true;
			return j;
		}
		if (!t.compare(i, 5, "false")) {
			i += 5;
			j.k = J::BOOL;
			return j;
		}
		if (!t.compare(i, 4, "null")) {
			i += 4;
			return j;
		}
		size_t s = i;
		while (i < t.size() && strchr("+-0123456789.eE", t[i])) {
			i++;
		}
		if (s == i) {
			bad("unexpected character");
		}
		j.k = J::NUM;
		std::string num = t.substr(s, i - s);
		j.n = std::stod(num);
		j.integral = num.find_first_of(".eE") == std::string::npos;
		if (j.integral) {
			j.n64 = std::stoll(num);
		}
		return j;
	}
	std::string str() {
		if (t[i] != '"') {
			bad("expected a string");
		}
		i++;
		std::string r;
		while (i < t.size() && t[i] != '"') {
			if (t[i] == '\\') {
				i++;
				char e = t[i++];
				if (e == 'n') {
					r += '\n';
				} else if (e == 't') {
					r += '\t';
				} else if (e == 'u') {
					r += (char)std::stoi(t.substr(i, 4), nullptr, 16);
					i += 4;
				} else {
					r += e;
				}
			} else {
				r += t[i++];
			}
		}
		if (i >= t.size()) {
			bad("unterminated string");
		}
		i++;
		return r;
	}
};

[[noreturn]] static void fail(const std::string &p_m) {
	throw std::runtime_error(p_m);
}
static int64_t cfg_int(const J &p_node, const char *p_name) {
	const J *c = p_node.get("configuration");
	const J *p = c ? c->get(p_name) : nullptr;
	if (!p || p->at("value").a.empty()) {
		fail(std::string("node needs configuration \"") + p_name + "\"");
	}
	return p->at("value").a[0].n64;
}
static std::string cfg_str(const J &p_node, const char *p_name) {
	const J *c = p_node.get("configuration");
	const J *p = c ? c->get(p_name) : nullptr;
	if (!p || p->at("value").a.empty()) {
		fail(std::string("node needs configuration \"") + p_name + "\"");
	}
	return p->at("value").a[0].s;
}
// KHR orders socket ids by UTF-16 code units; for ASCII ids that is byte order.
static std::vector<std::string> sorted_keys(const J *p_obj) {
	std::vector<std::string> k;
	if (p_obj) {
		for (auto &p : p_obj->o) {
			k.push_back(p.first);
		}
	}
	std::sort(k.begin(), k.end());
	return k;
}

// ---- output program ----
struct Program {
	std::vector<uint32_t> code; // goal and term words, offsets from the program start later
	struct Rel {
		uint32_t params = 0, slots = 0, goal = 0;
	};
	std::vector<Rel> rels;
	std::vector<std::array<uint32_t, 3>> consts;
	std::vector<std::string> syms;
	uint32_t answers = 1;
	uint32_t sym(const std::string &p_s) {
		for (uint32_t i = 0; i < syms.size(); i++) {
			if (syms[i] == p_s) {
				return i;
			}
		}
		syms.push_back(p_s);
		return (uint32_t)syms.size() - 1;
	}
	uint32_t konst(uint32_t p_kind, uint64_t p_v) {
		std::array<uint32_t, 3> c{ p_kind, (uint32_t)p_v, (uint32_t)(p_v >> 32) };
		for (uint32_t i = 0; i < consts.size(); i++) {
			if (consts[i] == c) {
				return i;
			}
		}
		consts.push_back(c);
		return (uint32_t)consts.size() - 1;
	}
};

// A term template: words to splice into goal code.
// Goal and term code in prefix form. A deque, so that conj can put a goal in front of the rest of a flow without
// copying the rest: a flow chain of n goals then compiles in linear time, not quadratic.
using Words = std::deque<uint32_t>;

// Planted for the gate (tests/run_tests.sh); both variants always compile.
#ifdef VKRC_PLANT_UNTABLED
static constexpr bool plant_untabled = true;
#else
static constexpr bool plant_untabled = false;
#endif
#ifdef VKRC_PLANT_EMPTY_CHOICE_SUCCEEDS
static constexpr bool plant_empty_choice_succeeds = true;
#else
static constexpr bool plant_empty_choice_succeeds = false;
#endif

static bool khr_only = false; // a viewer with KHR_interactivity alone; VSEKAI ops must be lowered or baked

struct Compiler {
	const J &ext;
	const J &rel_ext;
	Program &p;
	std::map<uint32_t, uint32_t> rel_index; // custom event -> relation number
	std::vector<uint32_t> rel_event; // relation -> its custom event in the relational graph
	// Where the arms of a choice meet again: each node's immediate post-dominator, a path that fails (into an
	// empty flow/case) counting as reaching everywhere. END: the paths end apart; TOP: every path fails.
	static constexpr int END = INT_MAX - 1, TOP = INT_MAX;
	std::vector<int> ipdom;
	int cur_stop = -1; // the node the flow being compiled stops at: its choice's meeting point
	std::vector<bool> rel_tabled;

	// per relation being compiled
	const J *graph = nullptr;
	uint32_t slots = 0;
	std::map<uint32_t, std::vector<uint32_t>> fixed; // node -> output slots that persist (entry params, fresh)
	// flow/while: each loop is a relation that receives its enclosing frame and calls itself, so every
	// iteration evaluates its values afresh, as KHR evaluates value sockets on every access.
	struct LoopJob {
		const J *graph;
		uint32_t node, outer, rel;
		std::map<uint32_t, std::vector<uint32_t>> fixed;
		std::vector<std::string> types;
		int stop;
	};
	std::vector<LoopJob> loops;
	std::vector<std::string> types;

	Compiler(const J &p_e, const J &p_r, Program &p_p) :
			ext(p_e), rel_ext(p_r), p(p_p) {}

	const J &nodes() { return graph->at("nodes"); }
	// The nodes reachable from p_from through flows and value sockets: what one entry can run.
	static void node_refs(const J *p_j, std::vector<uint32_t> &r_out) {
		if (!p_j) {
			return;
		}
		if (p_j->k == J::OBJ) {
			for (auto &[key, v] : p_j->o) {
				if (key == "node" && v.k == J::NUM) {
					r_out.push_back((uint32_t)v.n);
				} else {
					node_refs(&v, r_out);
				}
			}
		} else if (p_j->k == J::ARR) {
			for (auto &v : p_j->a) {
				node_refs(&v, r_out);
			}
		}
	}
	std::vector<bool> reach(const std::vector<uint32_t> &p_from) {
		std::vector<bool> seen(nodes().a.size(), false);
		std::vector<uint32_t> todo = p_from;
		while (!todo.empty()) {
			const uint32_t n = todo.back();
			todo.pop_back();
			if (n >= seen.size() || seen[n]) {
				continue;
			}
			seen[n] = true;
			node_refs(nodes().a[n].get("flows"), todo);
			node_refs(nodes().a[n].get("values"), todo);
		}
		return seen;
	}
	std::string op_of(uint32_t p_n) {
		const J &decls = graph->at("declarations");
		uint32_t d = (uint32_t)nodes().a.at(p_n).at("declaration").n;
		if (d >= decls.a.size()) {
			fail("node " + std::to_string(p_n) + ": bad declaration");
		}
		return decls.a[d].at("op").s;
	}
	bool is_ours(uint32_t p_n) {
		const J &d = graph->at("declarations").a[(uint32_t)nodes().a[p_n].at("declaration").n];
		const J *e = d.get("extension");
		return e && e->s == "VSEKAI_interactivity_relations";
	}

	// ---- values: each evaluation of a value node is a site with its own slots ----
	// relation()'s entry, besides a custom event's index: the default graph's event/onStart, or its event/onTick.
	static constexpr int START = -1, TICK = -2;
	inline static const std::vector<std::string> TICK_VALUES{ "timeSinceLastTick", "timeSinceStart" };

	Words value(uint32_t p_n, const std::string &p_socket, Words &p_goals) {
		const std::string op = op_of(p_n);
		if (khr_only && is_ours(p_n)) {
			fail("KHR-only: VSEKAI_interactivity_relations value operation " + op + " (node " + std::to_string(p_n) + ") is not lowered or baked");
		}
		auto it = fixed.find(p_n);
		if (it != fixed.end()) {
			if (op == "match/fresh") {
				return { T_SLOT, it->second[0] };
			}
			auto keys = op == "event/onTick" ? TICK_VALUES : sorted_keys(graph->at("events").a.at(cfg_int(nodes().a[p_n], "event")).get("values"));
			for (size_t i = 0; i < keys.size(); i++) {
				if (keys[i] == p_socket) {
					return { T_SLOT, it->second[i] };
				}
			}
			fail(op + " has no value socket \"" + p_socket + "\"");
		}
		if (op == "type/tuple") {
			Words w{ T_PAIR };
			Words h = input(p_n, "first", p_goals), t = input(p_n, "rest", p_goals);
			w.insert(w.end(), h.begin(), h.end());
			w.insert(w.end(), t.begin(), t.end());
			return w;
		}
		const uint32_t out = slots++;
		Words o{ T_SLOT, out };
		auto emit = [&](const Words &p_g) {
			if (p_goals.empty()) {
				p_goals = p_g;
			} else {
				Words c{ G_CONJ };
				c.insert(c.end(), p_goals.begin(), p_goals.end());
				c.insert(c.end(), p_g.begin(), p_g.end());
				p_goals = c;
			}
		};
		if (op == "math/eq" || op == "type/match") {
			Words a = input(p_n, "a", p_goals), b = input(p_n, "b", p_goals);
			uint32_t t = p.konst(K_BOOL, 1), f = p.konst(K_BOOL, 0);
			Words g{ G_DISJ, G_CONJ, G_EQ };
			g.insert(g.end(), a.begin(), a.end());
			g.insert(g.end(), b.begin(), b.end());
			g.insert(g.end(), { G_EQ, T_SLOT, out, T_CONST, t, G_CONJ, G_NEQ });
			g.insert(g.end(), a.begin(), a.end());
			g.insert(g.end(), b.begin(), b.end());
			g.insert(g.end(), { G_EQ, T_SLOT, out, T_CONST, f });
			emit(g);
			return o;
		}
		static const std::map<std::string, uint32_t> arith{ { "math/add", A_ADD }, { "math/sub", A_SUB },
			{ "math/mul", A_MUL }, { "math/lt", A_LT },
			{ "math/le", A_LE }, { "math/div", A_DIV },
			{ "math/rem", A_REM }, { "math/and", A_AND }, { "math/or", A_OR }, { "math/xor", A_XOR },
			{ "math/lsl", A_LSL }, { "math/asr", A_ASR } };
		if (auto a = arith.find(op); a != arith.end()) {
			Words x = input(p_n, "a", p_goals), y = input(p_n, "b", p_goals);
			Words g{ G_ARITH, a->second };
			g.insert(g.end(), x.begin(), x.end());
			g.insert(g.end(), y.begin(), y.end());
			g.insert(g.end(), o.begin(), o.end());
			emit(g);
			return o;
		}
		if (op == "variable/get") {
			emit({ G_GETVAR, (uint32_t)cfg_int(nodes().a[p_n], "variable"), T_SLOT, out });
			return o;
		}
		fail("node " + std::to_string(p_n) + ": value operation " + op + " is not supported");
	}
	Words input(uint32_t p_n, const std::string &p_id, Words &p_goals) {
		const J *vals = nodes().a[p_n].get("values");
		const J *v = vals ? vals->get(p_id) : nullptr;
		if (!v) {
			fail("node " + std::to_string(p_n) + " (" + op_of(p_n) + "): input value \"" + p_id + "\" has no source");
		}
		if (const J *src = v->get("node")) {
			uint32_t m = (uint32_t)src->n;
			if (m >= p_n) {
				fail("node " + std::to_string(p_n) + ": a value source must be an earlier node");
			}
			const J *s = v->get("socket");
			return value(m, s ? s->s : "value", p_goals);
		}
		if (!v->get("value")) {
			// A type-default value source: KHR's false, 0 and NaN, and the term type's, the empty list.
			const std::string &dsig = types.at((uint32_t)v->at("type").n);
			if (dsig == "bool") {
				return { T_CONST, p.konst(K_BOOL, 0) };
			}
			if (dsig == "int") {
				return { T_CONST, p.konst(K_INT, 0) };
			}
			if (dsig == "float") {
				return { T_CONST, p.konst(K_FLOAT, 0x7ff8000000000000ull) };
			}
			return { T_NIL };
		}
		const J &val = v->at("value");
		if (val.a.size() != 1) {
			fail("node " + std::to_string(p_n) + ": only scalar inline values are supported");
		}
		const std::string &sig = types.at((uint32_t)v->at("type").n);
		const J &x = val.a[0];
		if (sig == "bool") {
			return { T_CONST, p.konst(K_BOOL, x.b ? 1 : 0) };
		}
		if (sig == "int") {
			return { T_CONST, p.konst(K_INT, x.n64) };
		}
		if (sig == "float") {
			double d = x.n;
			uint64_t b;
			memcpy(&b, &d, 8);
			return { T_CONST, p.konst(K_FLOAT, b) };
		}
		return term_json(x);
	}
	// An inline value of the term type: null the empty list, a string a symbol, a bool, a number (an int unless
	// written with a fraction or exponent, then a float), an array the list of its items.
	Words term_json(const J &p_x) {
		switch (p_x.k) {
			case J::NUL:
				return { T_NIL };
			case J::BOOL:
				return { T_CONST, p.konst(K_BOOL, p_x.b ? 1 : 0) };
			case J::STR:
				return { T_CONST, p.konst(K_SYMBOL, p.sym(p_x.s)) };
			case J::NUM: {
				if (p_x.integral) {
					return { T_CONST, p.konst(K_INT, p_x.n64) };
				}
				double d = p_x.n;
				uint64_t b;
				memcpy(&b, &d, 8);
				return { T_CONST, p.konst(K_FLOAT, b) };
			}
			case J::ARR: {
				Words w;
				for (auto &item : p_x.a) {
					w.push_back(T_PAIR);
					Words h = term_json(item);
					w.insert(w.end(), h.begin(), h.end());
				}
				w.push_back(T_NIL);
				return w;
			}
			default:
				fail("an inline term must be null, a bool, a number, a string or an array");
		}
		return { T_NIL };
	}

	// ---- flows: the goal a flow socket starts ----
	Words flow(uint32_t p_n, const std::string &p_socket) {
		const int m = out(p_n, p_socket);
		return m < 0 ? Words{ G_SUCCEED } : run((uint32_t)m, cur_stop);
	}
	static Words conj(const Words &p_a, Words p_b) {
		if (p_a.empty()) {
			return p_b;
		}
		p_b.insert(p_b.begin(), p_a.begin(), p_a.end());
		p_b.push_front(G_CONJ);
		return p_b;
	}
	// op g0 (op g1 (... g_last)) in prefix form: op g0 op g1 ... g_last. The largest goal (in a flow, the rest of
	// the program) is moved into place and the others are copied around it, so folding costs the small goals only.
	static Words fold(uint32_t p_op, std::vector<Words> p_gs, uint32_t p_empty) {
		if (p_gs.empty()) {
			return { p_empty };
		}
		size_t big = 0;
		for (size_t i = 1; i < p_gs.size(); i++) {
			if (p_gs[i].size() > p_gs[big].size()) {
				big = i;
			}
		}
		Words r = std::move(p_gs[big]);
		if (big + 1 < p_gs.size()) {
			r.push_front(p_op);
		}
		for (size_t i = big; i-- > 0;) {
			r.insert(r.begin(), p_gs[i].begin(), p_gs[i].end());
			r.push_front(p_op);
		}
		for (size_t i = big + 1; i < p_gs.size(); i++) {
			if (i + 1 < p_gs.size()) {
				r.push_back(p_op);
			}
			r.insert(r.end(), p_gs[i].begin(), p_gs[i].end());
		}
		return r;
	}
	// Two goals as a vector, moved rather than copied (a braced list would copy them).
	static std::vector<Words> two(Words p_a, Words p_b) {
		std::vector<Words> v;
		v.push_back(std::move(p_a));
		v.push_back(std::move(p_b));
		return v;
	}
	// The flow from node p_n. A flow is followed in a loop, not by recursion: each step that continues the flow
	// (through `out`, or through a unification guard's `true`) gives the code before and after the rest of the
	// flow, and the rest is put between them at the end. The stack grows with nesting only, not with length.
	void count_flows() {
		const size_t count = nodes().a.size();
		// Flows point forward, so the post-dominators come in one backward pass (Cooper, Harvey and Kennedy's
		// finger walk, with the node index as the order).
		ipdom.assign(count, END);
		auto meet = [&](int p_a, int p_b) {
			while (p_a != p_b) {
				if (p_a == TOP) {
					return p_b;
				}
				if (p_b == TOP) {
					return p_a;
				}
				if (p_a < p_b) {
					p_a = ipdom[p_a];
				} else {
					p_b = ipdom[p_b];
				}
			}
			return p_a;
		};
		for (size_t i = count; i-- > 0;) {
			const J &n = nodes().a[i];
			const std::string op = op_of((uint32_t)i);
			const J *fl = n.get("flows");
			const bool none = !fl || fl->o.empty();
			if (op == "flow/case" && none) {
				ipdom[i] = TOP;
				continue;
			}
			int r = TOP;
			bool any = false;
			if (fl) {
				for (auto &[k, f] : fl->o) {
					(void)k;
					int m = (int)f.at("node").n;
					if (m < (int)count && ipdom[m] == TOP) {
						m = TOP; // every path from m fails: it reaches everywhere
					}
					r = any ? meet(r, m) : m;
					any = true;
				}
			}
			const bool open_end = none || (op == "flow/branch" && (!fl->get("true") || !fl->get("false")));
			if (open_end) {
				r = any ? meet(r, END) : END;
			}
			ipdom[i] = r;
		}
	}
	Words run(uint32_t p_n, int p_stop = -1) {
		std::vector<std::pair<Words, Words>> frames;
		Words rest;
		int cur = (int)p_n;
		const int saved_stop = cur_stop;
		cur_stop = p_stop;
		for (;;) {
			if (cur == p_stop) {
				rest = { G_SUCCEED }; // the meeting point: the choice goes on there
				break;
			}
			int next = -2;
			Words suffix;
			Words code = step((uint32_t)cur, next, suffix);
			if (next == -2) {
				rest = std::move(code);
				break;
			}
			frames.emplace_back(std::move(code), std::move(suffix));
			if (next == -1) {
				rest = { G_SUCCEED };
				break;
			}
			cur = next;
		}
		for (size_t i = frames.size(); i-- > 0;) {
			rest.insert(rest.begin(), frames[i].first.begin(), frames[i].first.end());
			rest.insert(rest.end(), frames[i].second.begin(), frames[i].second.end());
		}
		cur_stop = saved_stop;
		return rest;
	}
	// The arms of a choice that meet again at p_meet, each up to p_meet: as a disjunction. An arm that is only
	// failure is left out, since mplus(a, fail) is a's stream; conj(g, succeed) is g, since bind(m, unit) is m.
	Words arms_until(const std::vector<std::pair<Words, int>> &p_arms, int p_meet, bool p_branch) {
		std::vector<Words> arms;
		for (auto &[guard, target] : p_arms) {
			Words a = target < 0 ? Words{ G_SUCCEED } : run((uint32_t)target, p_meet);
			if (a.size() == 1 && a[0] == G_FAIL && !plant_empty_choice_succeeds) {
				continue;
			}
			if (p_branch) {
				a = (a.size() == 1 && a[0] == G_SUCCEED) ? guard : conj(guard, std::move(a));
			}
			arms.push_back(std::move(a));
		}
		return fold(G_DISJ, std::move(arms), G_FAIL);
	}
	bool meets(uint32_t p_n) {
		return ipdom[p_n] < END && ipdom[p_n] > (int)p_n;
	}
	// The node a flow socket points to, or -1 for an unconnected socket (the flow ends, successfully).
	int out(uint32_t p_n, const std::string &p_socket) {
		const J *flows = nodes().a[p_n].get("flows");
		const J *f = flows ? flows->get(p_socket) : nullptr;
		if (!f) {
			return -1;
		}
		uint32_t m = (uint32_t)f->at("node").n;
		if (m <= p_n) {
			fail("node " + std::to_string(p_n) + ": a flow must point to a later node");
		}
		return (int)m;
	}
	// conj(a, conj(b, rest)) without rest: the code before it.
	static Words before(const Words &p_a, const Words &p_b) {
		Words r;
		if (!p_a.empty()) {
			r.push_back(G_CONJ);
			r.insert(r.end(), p_a.begin(), p_a.end());
		}
		r.push_back(G_CONJ);
		r.insert(r.end(), p_b.begin(), p_b.end());
		return r;
	}
	// One node: its whole code (r_next stays -2), or the code before and after the rest of its flow, which
	// continues at r_next (-1: the flow ends there).
	Words step(uint32_t p_n, int &r_next, Words &r_suffix) {
		const std::string op = op_of(p_n);
		const J &node = nodes().a[p_n];
		if (khr_only && is_ours(p_n)) {
			fail("KHR-only: VSEKAI_interactivity_relations flow operation " + op + " (node " + std::to_string(p_n) + ") is not lowered or baked");
		}
		if (op == "flow/case" && meets(p_n)) {
			// The arms meet again: conj(disj(arm up to the meeting point ...), the flow from there).
			std::vector<std::pair<Words, int>> arms;
			for (auto &k : sorted_keys(node.get("flows"))) {
				arms.emplace_back(Words{}, out(p_n, k));
			}
			Words r{ G_CONJ };
			Words d = arms_until(arms, ipdom[p_n], false);
			r.insert(r.end(), d.begin(), d.end());
			r_next = ipdom[p_n];
			return r;
		}
		if (op == "flow/sequence" || op == "flow/case") {
			std::vector<Words> gs;
			for (auto &k : sorted_keys(node.get("flows"))) {
				gs.push_back(flow(p_n, k));
			}
			return op == "flow/sequence" ? fold(G_CONJ, std::move(gs), G_SUCCEED) : fold(G_DISJ, std::move(gs), plant_empty_choice_succeeds ? G_SUCCEED : G_FAIL);
		}
		Words pre;
		if (op == "flow/branch") {
			Words c = input(p_n, "condition", pre);
			uint32_t t = p.konst(K_BOOL, 1), f = p.konst(K_BOOL, 0);
			Words yes{ G_EQ };
			yes.insert(yes.end(), c.begin(), c.end());
			yes.insert(yes.end(), { T_CONST, t });
			Words no{ G_EQ };
			no.insert(no.end(), c.begin(), c.end());
			no.insert(no.end(), { T_CONST, f });
			// flow/branch keeps its KHR meaning: an unconnected output ends the flow. A unification guard is built
			// on top of it, by connecting `false` to an empty flow/case, which fails.
			if (meets(p_n)) {
				// Both arms meet again: conj(disj(true arm, false arm), the flow from there). For a unification
				// guard the false arm only fails, so this is conj(condition is true, the rest).
				std::vector<std::pair<Words, int>> arms;
				arms.emplace_back(yes, out(p_n, "true"));
				arms.emplace_back(no, out(p_n, "false"));
				Words r;
				if (!pre.empty()) {
					r.push_back(G_CONJ);
					r.insert(r.end(), pre.begin(), pre.end());
				}
				Words d = arms_until(arms, ipdom[p_n], true);
				r.push_back(G_CONJ);
				r.insert(r.end(), d.begin(), d.end());
				r_next = ipdom[p_n];
				return r;
			}
			// The true arm continues the flow; the false arm (a guard's failure) is compiled here and goes after it.
			r_suffix = conj(no, flow(p_n, "false"));
			r_next = out(p_n, "true");
			Words r;
			if (!pre.empty()) {
				r.push_back(G_CONJ);
				r.insert(r.end(), pre.begin(), pre.end());
			}
			r.push_back(G_DISJ);
			r.push_back(G_CONJ);
			r.insert(r.end(), yes.begin(), yes.end());
			return r;
		}
		if (op == "debug/log") {
			std::string msg = cfg_str(node, "message"), fmt;
			Words terms;
			uint32_t count = 0;
			for (size_t i = 0; i < msg.size(); i++) {
				size_t close = msg[i] == '{' ? msg.find('}', i) : std::string::npos;
				if (close == std::string::npos) {
					fmt += msg[i];
					continue;
				}
				Words t = input(p_n, msg.substr(i + 1, close - i - 1), pre);
				terms.insert(terms.end(), t.begin(), t.end());
				count++;
				fmt += "{}";
				i = close;
			}
			Words g{ G_LOG, p.sym(fmt), count };
			g.insert(g.end(), terms.begin(), terms.end());
			r_next = out(p_n, "out");
			return before(pre, g);
		}
		if (op == "variable/set") {
			const J &vars = node.at("configuration").at("variables").at("value");
			std::vector<Words> gs;
			for (auto &v : vars.a) {
				Words t = input(p_n, std::to_string((int)v.n), pre);
				Words g{ G_SETVAR, (uint32_t)v.n };
				g.insert(g.end(), t.begin(), t.end());
				gs.push_back(g);
			}
			r_next = out(p_n, "out");
			return before(pre, fold(G_CONJ, std::move(gs), G_SUCCEED));
		}
		if (op == "event/apply" && is_ours(p_n)) {
			const auto r = rel_index.find((uint32_t)cfg_int(node, "event"));
			if (r == rel_index.end()) {
				fail("node " + std::to_string(p_n) + ": event/apply of an event that is not a relation");
			}
			const J &ev = graph->at("events").a.at(rel_event[r->second]);
			Words call{ G_CALL, r->second, 0 };
			uint32_t count = 0;
			for (auto &k : sorted_keys(ev.get("values"))) {
				Words t = input(p_n, k, pre);
				call.insert(call.end(), t.begin(), t.end());
				count++;
			}
			call[2] = count;
			r_next = out(p_n, "out");
			return before(pre, call);
		}
		if (op == "flow/while") {
			const uint32_t rel = (uint32_t)p.rels.size();
			p.rels.emplace_back();
			loops.push_back({ graph, p_n, slots, rel, fixed, types, cur_stop });
			Words call{ G_CALL, rel, slots };
			for (uint32_t i = 0; i < slots; i++) {
				call.insert(call.end(), { T_SLOT, i });
			}
			return call;
		}
		if (op == "flow/switch") {
			// One arm per case, compared with math/eq's unification; `default` when no case matches.
			Words sel = input(p_n, "selection", pre);
			std::vector<Words> arms;
			Words none;
			const J *cfg = node.get("configuration");
			const J *cases = cfg ? cfg->get("cases") : nullptr;
			if (cases) {
				for (auto &c : cases->at("value").a) {
					const uint32_t k = p.konst(K_INT, c.n64);
					Words is{ G_EQ };
					is.insert(is.end(), sel.begin(), sel.end());
					is.insert(is.end(), { T_CONST, k });
					Words isnt{ G_NEQ };
					isnt.insert(isnt.end(), sel.begin(), sel.end());
					isnt.insert(isnt.end(), { T_CONST, k });
					arms.push_back(conj(is, flow(p_n, std::to_string((int)c.n))));
					none = conj(none, isnt);
				}
			}
			arms.push_back(conj(none, flow(p_n, "default")));
			return conj(pre, fold(G_DISJ, std::move(arms), G_FAIL));
		}
		if (op == "event/onStart" || op == "event/receive" || op == "event/onTick") {
			r_next = out(p_n, "out");
			return {};
		}
		return { G_SUCCEED }; // KHR: an unsupported operation ends the flow
	}

	Words loop_relation(const LoopJob &p_job) {
		graph = p_job.graph;
		count_flows();
		fixed = p_job.fixed;
		types = p_job.types;
		slots = p_job.outer;
		const uint32_t n = p_job.node;
		Words pre;
		Words c = input(n, "condition", pre);
		uint32_t t = p.konst(K_BOOL, 1), f = p.konst(K_BOOL, 0);
		Words yes{ G_EQ };
		yes.insert(yes.end(), c.begin(), c.end());
		yes.insert(yes.end(), { T_CONST, t });
		Words no{ G_EQ };
		no.insert(no.end(), c.begin(), c.end());
		no.insert(no.end(), { T_CONST, f });
		Words again{ G_CALL, p_job.rel, p_job.outer };
		for (uint32_t i = 0; i < p_job.outer; i++) {
			again.insert(again.end(), { T_SLOT, i });
		}
		const int lb = out(p_job.node, "loopBody"), cp = out(p_job.node, "completed");
		Words body = conj(yes, conj(lb < 0 ? Words{ G_SUCCEED } : run((uint32_t)lb), again)); // in order
		Words done = conj(no, cp < 0 ? Words{ G_SUCCEED } : run((uint32_t)cp, p_job.stop));
		return conj(pre, fold(G_DISJ, two(std::move(body), std::move(done)), G_FAIL));
	}

	// ---- one graph as one relation ----
	Words relation(uint32_t p_g, int p_event, uint32_t &p_params, std::string &r_effect) {
		graph = &ext.at("graphs").a.at(p_g);
		count_flows();
		slots = 0;
		fixed.clear();
		types.clear();
		if (const J *ts = graph->get("types")) {
			for (auto &t : ts->a) {
				types.push_back(t.at("signature").s);
			}
		}
		const J &ns = nodes();
		std::vector<uint32_t> entries;
		for (uint32_t n = 0; n < ns.a.size(); n++) {
			const std::string op = op_of(n);
			if (p_event == START && op == "event/onStart") {
				entries.push_back(n);
			}
			if (p_event == TICK && op == "event/onTick") {
				entries.push_back(n);
			}
			if (p_event >= 0 && op == "event/receive" && cfg_int(ns.a[n], "event") == p_event) {
				entries.push_back(n);
			}
		}
		p_params = 0;
		if (p_event == TICK) {
			// The tick relation's parameters are event/onTick's outputs, in name order: timeSinceLastTick (the
			// runtime's dt), then timeSinceStart (its t).
			if (entries.size() != 1) {
				fail("the tick needs exactly one event/onTick");
			}
			std::vector<uint32_t> s;
			for (size_t i = 0; i < TICK_VALUES.size(); i++) {
				s.push_back(slots++);
			}
			fixed[entries[0]] = s;
			p_params = (uint32_t)TICK_VALUES.size();
		}
		if (p_event >= 0) {
			if (entries.size() != 1) {
				fail("relation event " + std::to_string(p_event) + " needs exactly one event/receive");
			}
			auto keys = sorted_keys(graph->at("events").a.at(p_event).get("values"));
			std::vector<uint32_t> s;
			for (size_t i = 0; i < keys.size(); i++) {
				s.push_back(slots++);
			}
			fixed[entries[0]] = s;
			p_params = (uint32_t)keys.size();
		}
		// Slots for the fresh variables this entry reaches; its effects, which a relation must not have.
		const std::vector<bool> reached = reach(entries);
		r_effect.clear();
		for (uint32_t n = 0; n < ns.a.size(); n++) {
			if (!reached[n]) {
				continue;
			}
			const std::string op = op_of(n);
			if (op == "match/fresh") {
				fixed[n] = { slots++ };
			}
			if (r_effect.empty() && (op == "debug/log" || op == "variable/set")) {
				r_effect = op;
			}
		}
		Words init;
		if (p_event == START) {
			if (const J *vars = graph->get("variables")) {
				for (uint32_t v = 0; v < vars->a.size(); v++) {
					const J *val = vars->a[v].get("value");
					if (!val) {
						continue;
					}
					const J holder = [&] {
						J h;
						h.k = J::OBJ;
						J vv = *val;
						h.o.emplace_back("value", vv);
						J tt;
						tt.k = J::NUM;
						tt.n = vars->a[v].at("type").n;
						h.o.emplace_back("type", tt);
						return h;
					}();
					J node;
					node.k = J::OBJ;
					J values;
					values.k = J::OBJ;
					values.o.emplace_back("x", holder);
					node.o.emplace_back("values", values);
					(void)node;
					Words t;
					const std::string &sig = types.at((uint32_t)vars->a[v].at("type").n);
					const J &x = val->a.at(0);
					if (sig == "bool") {
						t = { T_CONST, p.konst(K_BOOL, x.b ? 1 : 0) };
					} else if (sig == "int") {
						t = { T_CONST, p.konst(K_INT, x.n64) };
					} else if (sig == "float") {
						double d = x.n;
						uint64_t b;
						memcpy(&b, &d, 8);
						t = { T_CONST, p.konst(K_FLOAT, b) };
					} else {
						fail("variable " + std::to_string(v) + ": initial values of type " + sig +
								" are not supported");
					}
					Words s{ G_SETVAR, v };
					s.insert(s.end(), t.begin(), t.end());
					init = conj(init, s);
				}
			}
		}
		std::vector<Words> gs;
		for (uint32_t e : entries) {
			gs.push_back(run(e));
		}
		if (p_event == START && entries.empty()) {
			fail("the default graph has no event/onStart");
		}
		return conj(init, fold(G_CONJ, std::move(gs), G_SUCCEED));
	}
};

static std::vector<uint32_t> compile(const std::string &p_text) {
	Reader rd(p_text);
	J root = rd.value();
	const J &exts = root.at("extensions");
	const J &khr = exts.at("KHR_interactivity");
	const J *rel = exts.get("VSEKAI_interactivity_relations");
	J none;
	none.k = J::OBJ;
	Program p;
	Compiler c(khr, rel ? *rel : none, p);
	if (rel) {
		if (const J *a = rel->get("answers")) {
			p.answers = (uint32_t)a->n;
		}
	}
	// The compatibility profile: the extension names the relational graph; a KHR-only viewer runs the default one.
	uint32_t main_graph = khr.get("graph") ? (uint32_t)khr.at("graph").n : 0;
	if (!khr_only && rel && rel->get("graph")) {
		main_graph = (uint32_t)rel->at("graph").n;
	}
	// Relations: each custom event of the relational graph, called by event/apply configured with it.
	p.rels.resize(1);
	uint32_t tick_rel = VKR_NONE;
	if (rel && !khr_only) {
		const J &g = khr.at("graphs").a.at(main_graph);
		if (const J *evs = g.get("events")) {
			for (uint32_t e = 0; e < evs->a.size(); e++) {
				c.rel_index[e] = (uint32_t)p.rels.size();
				c.rel_event.resize(p.rels.size() + 1);
				c.rel_event[p.rels.size()] = e;
				c.rel_tabled.resize(p.rels.size() + 1);
				c.rel_tabled[p.rels.size()] = !plant_untabled; // every relation is tabled
				p.rels.emplace_back();
			}
		}
	}
	// The tick: the default graph's event/onTick, an untabled relation that may log and set, which the resident
	// runtime calls on each tick.
	{
		const J &g = khr.at("graphs").a.at(main_graph);
		for (const J &n : g.at("nodes").a) {
			const J &decl = g.at("declarations").a.at((uint32_t)n.at("declaration").n);
			if (decl.at("op").s == "event/onTick" && tick_rel == VKR_NONE) {
				tick_rel = (uint32_t)p.rels.size();
				c.rel_event.resize(tick_rel + 1);
				c.rel_tabled.resize(tick_rel + 1);
				c.rel_tabled[tick_rel] = false;
				p.rels.emplace_back();
			}
		}
	}
	const uint32_t named = (uint32_t)p.rels.size();
	std::vector<Words> bodies(p.rels.size());
	for (uint32_t r = 0; r < named; r++) {
		uint32_t params = 0;
		std::string effect;
		bodies[r] = c.relation(main_graph, r == 0 ? Compiler::START : r == tick_rel ? Compiler::TICK
																					: (int)c.rel_event[r],
				params, effect);

		p.rels[r].params = params;
		p.rels[r].slots = c.slots;
		if (r < c.rel_tabled.size() && c.rel_tabled[r]) {
			// A reused answer carries its arguments' bindings only, so a tabled relation must not log or set.
			if (!effect.empty()) {
				fail("relation event " + std::to_string(c.rel_event[r]) + " reaches " + effect +
						"; a relation must be pure, since every relation is tabled");
			}
			p.rels[r].params |= 0x80000000u;
		}
	}
	for (size_t j = 0; j < c.loops.size(); j++) { // loops found while compiling, including loops in loops
		const auto job = c.loops[j];
		Words body = c.loop_relation(job);
		bodies.resize(p.rels.size());
		bodies[job.rel] = body;
		p.rels[job.rel].params = job.outer;
		p.rels[job.rel].slots = c.slots;
	}
	// The goal code with the length of each conjunction's and disjunction's first goal after its opcode, so the
	// runtime finds the second goal in one step. One pass, with an explicit stack (chains can be very deep).
	auto lengths = [](const Words &p_in) {
		Words out;
		struct Open {
			size_t patch, start;
			bool second;
		};
		std::vector<Open> open;
		size_t pos = 0;
		auto copy_term = [&]() {
			size_t pending = 1;
			while (pending) {
				pending--;
				const uint32_t k = p_in[pos++];
				out.push_back(k);
				if (k == T_SLOT || k == T_CONST) {
					out.push_back(p_in[pos++]);
				} else if (k == T_PAIR) {
					pending += 2;
				}
			}
		};
		while (pos < p_in.size()) {
			const uint32_t op = p_in[pos++];
			out.push_back(op);
			if (op == G_CONJ || op == G_DISJ) {
				out.push_back(0);
				open.push_back({ out.size() - 1, out.size(), false });
				continue;
			}
			if (op == G_EQ || op == G_NEQ) {
				copy_term();
				copy_term();
			} else if (op == G_CALL || op == G_LOG) {
				out.push_back(p_in[pos++]);
				uint32_t n = p_in[pos++];
				out.push_back(n);
				while (n--) {
					copy_term();
				}
			} else if (op == G_ARITH) {
				out.push_back(p_in[pos++]);
				copy_term();
				copy_term();
				copy_term();
			} else if (op == G_SETVAR || op == G_GETVAR) {
				out.push_back(p_in[pos++]);
				copy_term();
			} else if (op != G_SUCCEED && op != G_FAIL) {
				fail("bytecode: unknown goal " + std::to_string(op));
			}
			// a goal ended: close the conjunctions and disjunctions it ends
			while (!open.empty()) {
				Open &o = open.back();
				if (!o.second) {
					out[o.patch] = (uint32_t)(out.size() - o.start);
					o.second = true;
					break;
				}
				open.pop_back();
			}
			if (open.empty()) {
				break;
			}
		}
		return out;
	};
	for (auto &b : bodies) {
		if (!b.empty()) {
			b = lengths(b);
		}
	}
	// layout: header, relation table, constants, symbols, then the goals
	std::vector<uint32_t> out{ VKR_MAGIC, (uint32_t)p.rels.size(), p.answers, (uint32_t)p.consts.size(), tick_rel };
	const size_t rel_at = out.size();
	out.resize(out.size() + 3 * p.rels.size());
	for (auto &c : p.consts) {
		out.insert(out.end(), c.begin(), c.end());
	}
	out.push_back((uint32_t)p.syms.size());
	for (auto &s : p.syms) {
		out.push_back((uint32_t)s.size());
		std::vector<uint32_t> w((s.size() + 3) / 4);
		memcpy(w.data(), s.data(), s.size());
		out.insert(out.end(), w.begin(), w.end());
	}
	for (uint32_t r = 0; r < p.rels.size(); r++) {
		out[rel_at + 3 * r] = p.rels[r].params;
		out[rel_at + 3 * r + 1] = p.rels[r].slots;
		out[rel_at + 3 * r + 2] = (uint32_t)out.size();
		out.insert(out.end(), bodies[r].begin(), bodies[r].end());
	}
	return out;
}

// ---- write the program into the .vkrprog section of a copy of the guest ELF ----
static void patch_elf(std::string &p_elf, const std::vector<uint32_t> &p_prog) {
	auto rd = [&](size_t p_off, int p_n) {
		uint64_t v = 0;
		for (int i = p_n - 1; i >= 0; i--) {
			v = (v << 8) | (unsigned char)p_elf.at(p_off + i);
		}
		return v;
	};
	if (p_elf.compare(0,
				4,
				"\x7f"
				"ELF") ||
			p_elf[4] != 2) {
		fail("the guest is not an ELF64");
	}
	const uint64_t shoff = rd(0x28, 8);
	const uint64_t shentsize = rd(0x3a, 2), shnum = rd(0x3c, 2), shstrndx = rd(0x3e, 2);
	const uint64_t strtab = rd(shoff + shstrndx * shentsize + 0x18, 8);
	for (uint64_t i = 0; i < shnum; i++) {
		const uint64_t sh = shoff + i * shentsize;
		if (strcmp(p_elf.c_str() + strtab + rd(sh, 4), ".vkrprog")) {
			continue;
		}
		const uint64_t off = rd(sh + 0x18, 8), size = rd(sh + 0x20, 8);
		if (p_prog.size() * 4 > size) {
			fail("the program is " + std::to_string(p_prog.size() * 4) + " bytes; the guest holds " +
					std::to_string(size));
		}
		std::string bytes(size, '\0');
		memcpy(&bytes[0], p_prog.data(), p_prog.size() * 4);
		p_elf.replace(off, size, bytes);
		return;
	}
	fail("the guest ELF has no .vkrprog section");
}

static std::string slurp(const char *p_p) {
	std::ifstream f(p_p, std::ios::binary);
	if (!f) {
		fail(std::string("cannot read ") + p_p);
	}
	std::stringstream s;
	s << f.rdbuf();
	return s.str();
}

int main(int argc, char **argv) {
	try {
		if (argc > 1 && std::string(argv[1]) == "--khr-only") {
			khr_only = true;
			argv++;
			argc--;
		}
		if (argc != 3 && argc != 4) {
			fprintf(stderr, "usage: vkrc <asset.gltf> <out.vkr> | vkrc <asset.gltf> <guest.elf> <out.elf>\n");
			return 2;
		}
		std::vector<uint32_t> prog = compile(slurp(argv[1]));
		std::string out;
		if (argc == 3) {
			out.assign((const char *)prog.data(), prog.size() * 4);
		} else {
			out = slurp(argv[2]);
			patch_elf(out, prog);
		}
		std::ofstream(argv[argc - 1], std::ios::binary).write(out.data(), (std::streamsize)out.size());
		return 0;
	} catch (const std::exception &e) {
		fprintf(stderr, "vkrc: %s\n", e.what());
		return 1;
	}
}

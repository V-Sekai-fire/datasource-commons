// SPDX-License-Identifier: Apache-2.0
// vsrel_interactivity.h - the compiler's part of the standard library: how vsrel writes KHR_interactivity's own
// operations (std/interactivity.vsrel names them and declares their shapes). compiler/vsrel.cpp includes it after the
// Translator, whose relational core is the six primitives with tabling; nothing here is about them.
#pragma once

// A value type by name: a placeholder for float2, float3 and ref (GraphB::json numbers them).
String Translator::type_index(const P &p_name) {
	const String &t = p_name->t;
	if (t == "int" || t == "float" || t == "bool") {
		return itos(t == "int" ? INT : t == "float" ? FLOAT
													: BOOL);
	}
	if (t == "float2" || t == "float3" || t == "float4" || t == "float2x2" || t == "float3x3" || t == "float4x4" || t == "ref") {
		return "%" + t + "%";
	}
	fail(p_name->line, p_name->col, "a type is int, float, bool, float2, float3, float4, float2x2, float3x3, float4x4 or ref");
}

// A pointer template's {name} parameters as value sockets, each a name in scope.
// A pointer template's parameters as value sockets, each a name in scope: [name] an int, {name} a ref
// (KHR_interactivity's JSON Pointer Templates). A doubled bracket is a literal bracket.
String Translator::template_values(const P &p_at, const String &p_template) {
	String vals;
	RBMap<String, bool> seen;
	for (int k = 0; k < p_template.length(); k++) {
		const char open = p_template[k];
		if (open != '[' && open != '{') {
			continue;
		}
		if (k + 1 < p_template.length() && p_template[k + 1] == open) {
			k++;
			continue;
		}
		int c = p_template.find_char(open == '[' ? ']' : '}', k);
		if (c == -1) {
			fail(p_at->line, p_at->col, String("a pointer template's ") + open + " is not closed");
		}
		String name = p_template.substr(k + 1, c - k - 1);
		if (seen.has(name)) {
			fail(p_at->line, p_at->col, "pointer template parameter " + name + " appears twice");
		}
		seen[name] = true;
		auto id = memnew(Node);
		id->k = Node::ID;
		id->t = name;
		id->line = p_at->line;
		id->col = p_at->col;
		vals += String(vals.is_empty() ? "" : ",") + q(name) + ":" + lookup(id);
		k = c;
	}
	return vals;
}

// Whether item p_k of p_items is the word the standard library gives the operation p_op, as a statement or a prefix.
bool Translator::word_in(const RBMap<String, String> &p_words, const LocalVector<P> &p_items, size_t p_k, const char *p_op) {
	if (p_k >= p_items.size() || p_items[p_k]->k != Node::ID) {
		return false;
	}
	const String *op = p_words.getptr(p_items[p_k]->t);
	return op && *op == p_op;
}

bool Translator::word(const LocalVector<P> &p_items, size_t p_k, const char *p_op) {
	return word_in(std_statements, p_items, p_k, p_op);
}

bool Translator::prefix(const LocalVector<P> &p_items, size_t p_k, const char *p_op) {
	return word_in(std_prefixes, p_items, p_k, p_op);
}

// Whether a node is the word the standard library gives the event p_op after `on` (on start:, on tick:, on select n:).
bool Translator::handler(const P &p_word, const char *p_op) {
	const String *op = p_word->k == Node::ID ? std_handlers.getptr(p_word->t) : nullptr;
	return op && *op == p_op;
}

void Translator::read_std() {
	Reader reader(String((const char *)interactivity_vsrel, (int)interactivity_vsrel_len));
	for (auto &g : reader.document()) {
		auto &k = g->kids;
		if ((k[0]->t == "statement" || k[0]->t == "prefix" || k[0]->t == "handler") && k.size() >= 3 && k[1]->k == Node::ID) {
			// statement word category/name, prefix word category/name or prefix word type; a statement may give its
			// shape: category/name(input type) arms(out, ...) body(out) next(out)
			String op = k[2]->t;
			size_t j = 3;
			for (; j + 1 < k.size() && k[j]->t == "/"; j += 2) {
				op += "/" + k[j + 1]->t;
			}
			if (k[0]->t == "statement" && j < k.size() && k[j]->k == Node::PARENS) {
				Shape shape;
				if (!k[j]->kids.is_empty()) {
					shape.input = k[j]->kids[0]->kids[0]->t;
					shape.input_type = k[j]->kids[0]->kids.size() > 1 ? k[j]->kids[0]->kids[1]->t : String();
				}
				for (j++; j + 1 < k.size() && k[j + 1]->k == Node::PARENS; j += 2) {
					for (auto &out : k[j + 1]->kids) {
						const String &name = out->kids[0]->t;
						if (k[j]->t == "arms") {
							shape.arms.push_back(name);
						} else {
							(k[j]->t == "body" ? shape.body : shape.next) = name;
						}
					}
				}
				std_shapes[op] = shape;
			}
			(k[0]->t == "statement" ? std_statements : k[0]->t == "prefix" ? std_prefixes
																		   : std_handlers)[k[1]->t] = op;
			continue;
		}
		if (k.size() == 3 && k[0]->t == "literal" && k[2]->k == Node::PARENS) {
			std_literals[k[1]->t] = (int)k[2]->kids.size();
			continue;
		}
		if (k.size() != 5 || k[0]->t != "operation" || k[2]->t != "/" || k[4]->k != Node::PARENS) {
			fail(g->line, g->col, "std/interactivity.vsrel: operation category/name(socket, ...), literal type(n, ...), statement word op or prefix word op");
		}
		LocalVector<String> sockets;
		for (auto &socket : k[4]->kids) {
			sockets.push_back(socket->kids[0]->t);
		}
		std_ops.push_back({ k[1]->t + "/" + k[3]->t, sockets });
	}
}

// name(a, ...) or name(socket: a, ...): the operation called name (or category/name), its input value sockets given in
// the order the specification lists them or by name. float2(...) to float4x4(...) of numbers are inline values of
// that type. math/switch takes its cases from the numbered sockets.
String Translator::call(const P &p_at, const String &p_name, const P &p_args) {
	if (std_literals.has(p_name)) {
		// a literal type of the standard library: its numbers as one inline value
		String items;
		for (auto &a : p_args->kids) {
			const auto &k = a->kids;
			if (k.size() != 1 || k[0]->k != Node::NUM) {
				fail(a->line, a->col, p_name + "(...) holds numbers");
			}
			const String &n = k[0]->t;
			items += (items.is_empty() ? "" : ",") + (n.find_char('.') == -1 ? n + ".0" : n);
		}
		if ((int)p_args->kids.size() != std_literals[p_name]) {
			fail(p_at->line, p_at->col, p_name + " holds " + itos(std_literals[p_name]) + " numbers");
		}
		return "{\"value\":[" + items + "],\"type\":%" + p_name + "%}";
	}
	if (rels.has(p_name) || custom_events.has(p_name)) {
		fail(p_at->line, p_at->col, "'" + p_name + "' is a " + (rels.has(p_name) ? "relation" : "custom event") + ": call it as a goal, not in a value");
	}
	String op;
	LocalVector<String> names;
	int found = 0;
	for (const auto &entry : std_ops) {
		const String &full = entry.first;
		if (full == p_name || (p_name.find_char('/') == -1 && full.substr(full.find_char('/') + 1) == p_name)) {
			op = full;
			names = entry.second;
			found++;
		}
	}
	if (found == 0) {
		fail(p_at->line, p_at->col, "'" + p_name + "' is not a relation or a KHR_interactivity operation");
	}
	if (found > 1) {
		fail(p_at->line, p_at->col, "'" + p_name + "' names more than one operation: write category/" + p_name);
	}
	String vals, cases;
	size_t position = 0;
	for (auto &a : p_args->kids) {
		const auto &k = a->kids;
		String socket, src;
		if (k.size() == 2 && (k[0]->k == Node::ID || k[0]->k == Node::NUM) && k[1]->k == Node::BLOCK) {
			socket = k[0]->t;
			src = group_expr(k[1]->kids[0]);
			if (k[0]->k == Node::NUM && op == "math/switch") {
				cases += (cases.is_empty() ? "" : ",") + k[0]->t;
			}
		} else {
			if (position >= names.size()) {
				fail(a->line, a->col, op + " takes " + itos(names.size()) + " values in order; name any others");
			}
			socket = names[position++];
			src = group_expr(a);
		}
		vals += (vals.is_empty() ? "" : ",") + q(socket) + ":" + src;
	}
	const String config = op == "math/switch" ? ",\"configuration\":{\"cases\":{\"value\":[" + cases + "]}}" : String();
	return node_src(graph_builder->node(graph_builder->decl(op), config + (vals.is_empty() ? String() : ",\"values\":{" + vals + "}")));
}

// name(a, ...) as a goal, when name is a custom event (an `on name:` handler): event/send with its values.
Pair<int, Exits> Translator::send_event(const P &p_name, const P &p_args) {
	const int e = custom_events[p_name->t];
	const LocalVector<Pair<String, String>> &params = event_params[p_name->t];
	if (p_args->kids.size() != params.size()) {
		fail(p_name->line, p_name->col, p_name->t + " takes " + itos(params.size()) + " values");
	}
	String vals;
	for (size_t k = 0; k < params.size(); k++) {
		vals += (k ? "," : "") + q(params[k].first) + ":" + group_expr(p_args->kids[k]);
	}
	int n = graph_builder->node(graph_builder->decl("event/send"), ",\"configuration\":{\"event\":{\"value\":[" + itos(e) + "]}}" + (vals.is_empty() ? String() : ",\"values\":{" + vals + "}"));
	return { n, { { n, "out" } } };
}

// A statement with a shape in the library: word input, then its alternatives (| goals ...) or its block (: goals).
Pair<int, Exits> Translator::shaped(const String &p_op, const Shape &p_shape, const LocalVector<P> &p_it) {
	const bool arms = !p_shape.arms.is_empty(), body = !p_shape.body.is_empty();
	const size_t end = arms || body ? p_it.size() - 1 : p_it.size();
	if ((arms && p_it.back()->k != Node::ALTS) || (body && p_it.back()->k != Node::BLOCK) || end < 2 ||
			(arms && p_it.back()->kids.size() > p_shape.arms.size())) {
		fail(p_it[0]->line, p_it[0]->col, p_it[0]->t + " " + p_shape.input + (arms ? " | goals ..." : body ? ": goals"
																										   : ""));
	}
	String in = expr(p_it, 1, end);
	if (p_shape.input_type == "float" && end == 2 && p_it[1]->k == Node::NUM && p_it[1]->t.find_char('.') == -1) {
		in = lit(FLOAT, p_it[1]->t + ".0");
	}
	int n = graph_builder->node(graph_builder->decl(p_op), ",\"values\":{" + q(p_shape.input) + ":" + in + "}");
	Exits ex;
	if (arms) {
		for (size_t k = 0; k < p_shape.arms.size(); k++) {
			if (k < p_it.back()->kids.size()) {
				auto [h, e] = goals(p_it.back()->kids[k]);
				graph_builder->flows[n][p_shape.arms[k]] = h;
				ex.append_array(e);
			} else {
				ex.push_back({ n, p_shape.arms[k] }); // an output with no arm goes on to the goals after
			}
		}
	}
	if (body) {
		auto [h, e] = goals(p_it.back());
		(void)e;
		graph_builder->flows[n][p_shape.body] = h;
	}
	if (!p_shape.next.is_empty()) {
		ex.push_back({ n, p_shape.next });
	}
	return { n, ex };
}

// The statements of KHR_interactivity: v := e, let, sequence, the shaped statements (branch, while, delay), switch,
// pointer writes and log; {NOT_KHR, {}} for any other goal.
Pair<int, Exits> Translator::khr_goal(const P &p_g) {
	auto &it = p_g->kids;
	const P &x = it[0];
	auto is = [&](size_t p_k, Node::K p_kind, const char *p_t = nullptr) {
		return p_k < it.size() && it[p_k]->k == p_kind && (!p_t || it[p_k]->t == p_t);
	};
	// v := e
	if (it.size() >= 3 && is(0, Node::ID) && is(1, Node::OP, ":=")) {
		const int *v = khr_vars.getptr(x->t);
		if (!v) {
			fail(x->line, x->col, "'" + x->t + "' is not a variable declared with var");
		}
		String e = expr(it, 2, it.size());
		const String idx = itos(*v);
		int n = graph_builder->node(graph_builder->decl("variable/set"),
				",\"configuration\":{\"variables\":{\"value\":[" + idx + "]}},\"values\":{" + q(idx) + ":" +
						e + "}");
		return { n, { { n, "out" } } };
	}
	if (it.size() >= 4 && is(0, Node::ID, "let") && is(1, Node::ID) && is(2, Node::OP, "=")) {
		// let name = e: name is e's node, shared wherever it is used (one node, several wires)
		scopes.back()[it[1]->t] = expr(it, 3, it.size());
		return { -1, {} };
	}
	if (it.size() == 2 && word(it, 0, "flow/sequence") && is(1, Node::ALTS)) {
		// sequence | goals | goals ...: flow/sequence runs each arm in turn; the goals after it follow the last arm
		int sq = graph_builder->node(graph_builder->decl("flow/sequence"));
		Exits ex;
		int k = 0;
		for (auto &arm : it[1]->kids) {
			auto [h, e] = goals(arm);
			char id[12];
			snprintf(id, sizeof id, "%03d", k++);
			if (h >= 0) {
				graph_builder->flows[sq][id] = h;
			}
			ex = e;
		}
		return { sq, ex };
	}
	if (it[0]->k == Node::ID && std_statements.has(it[0]->t) && std_shapes.has(std_statements[it[0]->t])) {
		const String &op = std_statements[it[0]->t];
		return shaped(op, std_shapes[op], it);
	}
	if (word(it, 0, "flow/switch")) {
		if (it.size() < 3 || it.back()->k != Node::ALTS) {
			fail(x->line, x->col, "switch value | case: goals | else: goals");
		}
		String sel = expr(it, 1, it.size() - 1);
		String cases;
		Exits ex;
		LocalVector<Pair<String, P>> arms;
		LocalVector<String> seen_cases;
		for (auto &arm : it.back()->kids) {
			if (arm->kids.size() != 1 || arm->kids[0]->kids.size() != 2 || arm->kids[0]->kids[1]->k != Node::BLOCK) {
				fail(arm->line, arm->col, "a case is | number: goals or | else: goals");
			}
			const P &label = arm->kids[0]->kids[0];
			if (label->k == Node::ID && label->t == "else") {
				arms.push_back({ "default", arm->kids[0]->kids[1] });
			} else if (label->k == Node::NUM && label->t.find_char('.') == -1) {
				if (has(seen_cases, label->t)) {
					fail(label->line, label->col, "case " + label->t + " is defined twice");
				}
				arms.push_back({ label->t, arm->kids[0]->kids[1] });
				seen_cases.push_back(label->t);
				cases += (cases.is_empty() ? "" : ",") + label->t;
			} else {
				fail(label->line, label->col, "a case is an integer or else");
			}
		}
		int sw = graph_builder->node(graph_builder->decl("flow/switch"),
				",\"configuration\":{\"cases\":{\"value\":[" + cases +
						"]}},\"values\":{\"selection\":" + sel + "}");
		// A switch must cover the no-matching-case: `else` is required, exactly once, and last.
		int nelse = 0;
		for (auto &[id, blk] : arms) {
			auto [h, e] = goals(blk);
			graph_builder->flows[sw][id] = h;
			ex.append_array(e);
			if (id == "default") {
				if (nelse) {
					fail(x->line, x->col, "a switch has at most one else; it must be last");
				}
				nelse++;
			}
		}
		if (!nelse) {
			fail(x->line, x->col, "a switch must have | else: goals to cover the no-matching case");
		}
		return { sw, ex };
	}
	if (it.size() >= 5 && word(it, 0, "pointer/set") && is(1, Node::ID) && is(2, Node::STR) && is(3, Node::OP, ":=")) {
		// pointer type "/materials/{m}/...": write a glTF property (pointer/set)
		const String &templ = it[2]->t;
		String vals = template_values(x, templ);
		String e = expr(it, 4, it.size());
		int n = graph_builder->node(graph_builder->decl("pointer/set"),
				",\"configuration\":{\"pointer\":{\"value\":[" + q(templ) + "]},\"type\":{\"value\":[" + type_index(it[1]) +
						"]}},\"values\":{" + vals + (vals.is_empty() ? "" : ",") + "\"value\":" + e + "}");
		return { n, { { n, "out" } } };
	}
	if (it.size() == 2 && word(it, 0, "debug/log") && is(1, Node::PARENS)) {
		if (it[1]->kids.size() != 1 || it[1]->kids[0]->kids.size() != 1 || it[1]->kids[0]->kids[0]->k != Node::STR) {
			fail(x->line, x->col, "log(\"text {name}\")");
		}
		const String msg = it[1]->kids[0]->kids[0]->t;
		String vals;
		RBMap<String, bool> seen;
		for (int k = 0; k < msg.length(); k++) {
			if (msg[k] == '{') {
				int c = msg.find_char('}', k);
				if (c == -1) {
					break;
				}
				String name = msg.substr(k + 1, c - k - 1);
				if (seen[name]) {
					continue;
				}
				seen[name] = true;
				auto id = memnew(Node);
				id->k = Node::ID;
				id->t = name;
				id->line = x->line;
				id->col = x->col;
				vals += (vals.is_empty() ? "" : ",") + q(name) + ":" + lookup(id);
			}
		}
		int n = graph_builder->node(graph_builder->decl("debug/log"),
				",\"configuration\":{\"severity\":{\"value\":[0]},\"message\":{\"value\":[" + q(msg) +
						"]}}" + (vals.is_empty() ? "" : ",\"values\":{" + vals + "}"));
		return { n, { { n, "out" } } };
	}
	return { NOT_KHR, {} };
}

// KHR_interactivity's values: a name or a call with any .socket, a pointer read and a ref; empty for any other.
String Translator::khr_expr(const LocalVector<P> &p_it, size_t p_b, size_t p_e) {
	// A name or a call (a name, or names joined by '/' as in category/name, then its arguments in parentheses),
	// then any number of .socket, each selecting one output of the operation before it.
	if (p_it[p_b]->k == Node::ID && p_it[p_b]->t != "pair") {
		size_t k = p_b + 1;
		String name = p_it[p_b]->t;
		while (k + 1 < p_e && p_it[k]->k == Node::OP && p_it[k]->t == "/" && p_it[k + 1]->k == Node::ID) {
			name += "/" + p_it[k + 1]->t;
			k += 2;
		}
		const bool called = k < p_e && p_it[k]->k == Node::PARENS;
		if (called || (k == p_b + 1 && k + 1 < p_e && p_it[k]->k == Node::OP && p_it[k]->t == ".")) {
			String src = called ? call(p_it[p_b], name, p_it[k++]) : lookup(p_it[p_b]);
			for (; k + 1 < p_e && p_it[k]->k == Node::OP && p_it[k]->t == "." && (p_it[k + 1]->k == Node::NUM || p_it[k + 1]->k == Node::ID); k += 2) {
				if (!src.begins_with("{\"node\":") || src.find("\"socket\"") != -1) {
					fail(p_it[k]->line, p_it[k]->col, "a .socket follows an operation");
				}
				src = src.substr(0, src.length() - 1) + ",\"socket\":" + q(p_it[k + 1]->t) + "}";
			}
			if (k == p_e) {
				return src;
			}
		}
	}
	const P &x = p_it[p_b];
	(void)x;
	if (p_e - p_b == 3 && prefix(p_it, p_b, "pointer/get") && p_it[p_b + 1]->k == Node::ID && p_it[p_b + 2]->k == Node::STR) {
		// pointer type "/nodes/{n}/translation": a glTF property's value (pointer/get)
		const String &templ = p_it[p_b + 2]->t;
		String vals = template_values(x, templ);
		int n = graph_builder->node(graph_builder->decl("pointer/get"),
				",\"configuration\":{\"pointer\":{\"value\":[" + q(templ) + "]},\"type\":{\"value\":[" + type_index(p_it[p_b + 1]) +
						"]}}" + (vals.is_empty() ? "" : ",\"values\":{" + vals + "}"));
		return node_src(n);
	}
	if (p_e - p_b == 2 && prefix(p_it, p_b, "ref") && p_it[p_b + 1]->k == Node::STR) {
		// ref "/nodes/5": a reference, a JSON Pointer to a glTF object
		return "{\"value\":[" + q(p_it[p_b + 1]->t) + "],\"type\":%ref%}";
	}
	return String();
}

// The handlers: on select n:, on name(param type, ...): and their custom events, numbered after the relations.
void Translator::khr_scan(const LocalVector<P> &p_doc, int next_event, LocalVector<P> &handlers) {
	for (auto &g : p_doc) {
		auto &it = g->kids;
		if (it.size() < 3 || it[0]->k != Node::ID || it[0]->t != "on" || it[1]->k != Node::ID ||
				handler(it[1], "event/onStart") || handler(it[1], "event/onTick")) {
			continue;
		}
		handlers.push_back(g);
		if (handler(it[1], "event/onSelect")) {
			if (it.size() != 4 || it[2]->k != Node::NUM || it[3]->k != Node::BLOCK) {
				fail(g->line, g->col, "on select node: goals");
			}
			continue;
		}
		if (!(it.size() == 3 || (it.size() == 4 && it[2]->k == Node::PARENS)) || it.back()->k != Node::BLOCK) {
			fail(g->line, g->col, "on name: goals, or on name(param type, ...): goals");
		}
		if (custom_events.has(it[1]->t) || rels.has(it[1]->t)) {
			fail(g->line, g->col, "on " + it[1]->t + " is defined twice or names a relation");
		}
		LocalVector<Pair<String, String>> params;
		for (size_t k = 0; it.size() == 4 && k < it[2]->kids.size(); k++) {
			const auto &p = it[2]->kids[k]->kids;
			if (p.size() != 2 || p[0]->k != Node::ID || p[1]->k != Node::ID) {
				fail(it[2]->kids[k]->line, it[2]->kids[k]->col, "a value is a name and a type: digit float");
			}
			for (auto &seen : params) {
				if (seen.first == p[0]->t) {
					fail(p[0]->line, p[0]->col, "value " + p[0]->t + " is named twice");
				}
			}
			params.push_back({ p[0]->t, type_index(p[1]) });
		}
		event_params[it[1]->t] = params;
		if (top_lets.has(it[1]->t)) {
			fail(g->line, g->col, "on " + it[1]->t + " has the name of a let: one name, one meaning");
		}
		custom_events[it[1]->t] = next_event + (int)custom_events.size();
	}
}

// The tick (event/onTick) and each handler's body, once on start has declared the variables.
void Translator::khr_build(GraphB &all, int next_event, const P &tick_group, const LocalVector<P> &handlers) {
	if (has_tick) {
		// KHR_interactivity's own tick: the goals run on each tick, with the seconds since the start and since the
		// last tick (NaN on the first) in scope by their names.
		auto &it = tick_group->kids;
		GraphB &gb = all;
		begin_scope();
		int on_tick = gb.node(gb.decl("event/onTick"));
		scopes.back()["timeSinceStart"] = "{\"node\":" + itos(on_tick) + ",\"socket\":\"timeSinceStart\"}";
		scopes.back()["timeSinceLastTick"] = "{\"node\":" + itos(on_tick) + ",\"socket\":\"timeSinceLastTick\"}";
		auto [h, ex] = goals(it[2]);
		gb.flows[on_tick]["out"] = h;
		(void)ex;
	}
	// Custom events in their pre-scanned order; then each handler's body.
	for (int e = 0; e < (int)custom_events.size(); e++) {
		for (auto &kv : custom_events) {
			if (kv.value == next_event + e) {
				String values;
				for (auto &p : event_params[kv.key]) {
					values += (values.is_empty() ? "" : ",") + q(p.first) + ":{\"type\":" + p.second + "}";
				}
				all.events.push_back("{\"id\":" + q(kv.key) + (values.is_empty() ? String() : ",\"values\":{" + values + "}") + "}");
			}
		}
	}
	for (auto &g : handlers) {
		auto &it = g->kids;
		GraphB &gb = all;
		begin_scope();
		int entry;
		if (handler(it[1], "event/onSelect")) {
			selects = true;
			entry = gb.node(gb.decl("event/onSelect",
									",\"extension\":\"KHR_node_selectability\",\"outputValueSockets\":{\"selectedNode\":{\"type\":%ref%},"
									"\"controllerIndex\":{\"type\":0},\"selectionPoint\":{\"type\":%float3%},\"selectionRayOrigin\":{\"type\":%float3%},"
									"\"event\":{\"type\":%ref%}}"),
					",\"configuration\":{\"nodeIndex\":{\"value\":[" + it[2]->t + "]}}");
			// The node selected, which may be any node in this one's subtree: a ref.
			scopes.back()["selectedNode"] = "{\"node\":" + itos(entry) + ",\"socket\":\"selectedNode\"}";
		} else {
			entry = gb.node(gb.decl("event/receive"), ",\"configuration\":{\"event\":{\"value\":[" + itos(custom_events[it[1]->t]) + "]}}");
			// The event's values are in scope by name: the receiver's outputs.
			for (auto &p : event_params[it[1]->t]) {
				scopes.back()[p.first] = "{\"node\":" + itos(entry) + ",\"socket\":" + q(p.first) + "}";
			}
		}
		auto [h, ex] = goals(it.back());
		gb.flows[entry]["out"] = h;
		(void)ex;
	}
}

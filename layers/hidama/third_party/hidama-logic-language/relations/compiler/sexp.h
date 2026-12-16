// SPDX-License-Identifier: Apache-2.0
// sexp.h - S-expressions: lists in parentheses of symbols, numbers, strings and lists, separated by whitespace. A
// number is a token that starts with a digit, or with '-' and a digit; a string is in double quotes with \" \\ and \n
// escapes; any other token is a symbol. vsrel writes the shrubbery tree in this form (vsrel_to_json --shrubbery), as
// Rhombus does: (multi (group a (parens (group b)) (op +) (block ...) (alts (block ...) ...)) ...).
#pragma once

struct Sexp {
	enum K { LIST,
		SYM,
		NUM,
		STR } k = LIST;
	String t;
	LocalVector<Sexp *> kids;
};

inline String sexp_quote(const String &p_text) {
	String r = "\"";
	for (int k = 0; k < p_text.length(); k++) {
		const char c = p_text[k];
		r += c == '"' ? String("\\\"") : c == '\\' ? String("\\\\")
				: c == '\n'						   ? String("\\n")
												   : String(&c, 1);
	}
	return r + "\"";
}

inline String sexp_print(const Sexp *p_x) {
	if (p_x->k == Sexp::STR) {
		return sexp_quote(p_x->t);
	}
	if (p_x->k != Sexp::LIST) {
		return p_x->t;
	}
	String r = "(";
	for (size_t k = 0; k < p_x->kids.size(); k++) {
		r += (k ? " " : "") + sexp_print(p_x->kids[k]);
	}
	return r + ")";
}

// The S-expression at p_at in p_text; p_at ends after it. Fails with the line on a malformed one.
inline Sexp *sexp_read(const String &p_text, int &p_at) {
	auto line = [&]() {
		int n = 1;
		for (int k = 0; k < p_at && k < p_text.length(); k++) {
			n += p_text[k] == '\n';
		}
		return n;
	};
	auto space = [&]() {
		while (p_at < p_text.length() && (p_text[p_at] == ' ' || p_text[p_at] == '\n' || p_text[p_at] == '\t' || p_text[p_at] == '\r')) {
			p_at++;
		}
	};
	space();
	if (p_at >= p_text.length() || p_text[p_at] == ')') {
		fail(line(), 0, "an S-expression is missing");
	}
	Sexp *x = memnew(Sexp);
	const char c = p_text[p_at];
	if (c == '(') {
		p_at++;
		for (space(); p_at < p_text.length() && p_text[p_at] != ')'; space()) {
			x->kids.push_back(sexp_read(p_text, p_at));
		}
		if (p_at >= p_text.length()) {
			fail(line(), 0, "a '(' has no ')'");
		}
		p_at++;
		return x;
	}
	if (c == '"') {
		x->k = Sexp::STR;
		for (p_at++; p_at < p_text.length() && p_text[p_at] != '"'; p_at++) {
			char d = p_text[p_at];
			if (d == '\\' && p_at + 1 < p_text.length()) {
				d = p_text[++p_at] == 'n' ? '\n' : p_text[p_at];
			}
			x->t += String(&d, 1);
		}
		p_at++;
		return x;
	}
	const int start = p_at;
	while (p_at < p_text.length() && p_text[p_at] != ' ' && p_text[p_at] != '\n' && p_text[p_at] != '\t' && p_text[p_at] != '\r' &&
			p_text[p_at] != '(' && p_text[p_at] != ')' && p_text[p_at] != '"') {
		p_at++;
	}
	x->t = p_text.substr(start, p_at - start);
	const bool digit = x->t[0] >= '0' && x->t[0] <= '9';
	const bool negative = x->t[0] == '-' && x->t.length() > 1 && x->t[1] >= '0' && x->t[1] <= '9';
	x->k = digit || negative ? Sexp::NUM : Sexp::SYM;
	return x;
}

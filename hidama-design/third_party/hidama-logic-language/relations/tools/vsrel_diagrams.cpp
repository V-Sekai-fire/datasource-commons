// SPDX-License-Identifier: Apache-2.0
// vsrel_diagrams <in.vsrel> [out.lot] | vsrel_diagrams --all: draw a vsrel program's KHR_interactivity graph as an
// animated Lottie (.lot, the IANA-registered extension) in the style of the KHR_interactivity authoring tool.
// The compiler (relations/compiler/vsrel.cpp) turns the program into graph JSON; this draws KHR_interactivity's
// default graph, the portable one. A program that uses VSEKAI_interactivity_relations has a portable graph only
// when baked: --bake <answers.txt> takes a run's output (as vsrel_to_json --bake does), and --all bakes each
// examples/*.vsrel from its .expected answers into diagrams/. A program that cannot be compiled or drawn exits 1
// with the reason.
#include "vsrel.cpp"

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <functional>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

struct JsonNode {
	enum Kind { N_OBJECT,
		N_ARRAY,
		N_STR,
		N_NUM,
		N_BOOL,
		N_NULL };
	Kind kind = N_NULL;
	std::string text;
	double num = 0.0;
	bool bval = false;
	std::vector<std::string> keys;
	std::vector<JsonNode> vals;
	const JsonNode *find(const std::string &k) const {
		for (size_t i = 0; i < keys.size(); ++i) {
			if (keys[i] == k) {
				return &vals[i];
			}
		}
		return nullptr;
	}
};

namespace khr_json {
inline void utf8(std::string &r_out, unsigned p_code) {
	if (p_code < 0x80) {
		r_out += (char)p_code;
	} else if (p_code < 0x800) {
		r_out += (char)(0xc0 | (p_code >> 6));
		r_out += (char)(0x80 | (p_code & 0x3f));
	} else if (p_code < 0x10000) {
		r_out += (char)(0xe0 | (p_code >> 12));
		r_out += (char)(0x80 | ((p_code >> 6) & 0x3f));
		r_out += (char)(0x80 | (p_code & 0x3f));
	} else {
		r_out += (char)(0xf0 | (p_code >> 18));
		r_out += (char)(0x80 | ((p_code >> 12) & 0x3f));
		r_out += (char)(0x80 | ((p_code >> 6) & 0x3f));
		r_out += (char)(0x80 | (p_code & 0x3f));
	}
}
inline unsigned hex4(const char *s, int n, int pos) {
	unsigned v = 0;
	for (int k = 0; k < 4; ++k) {
		char c = pos + k < n ? s[pos + k] : '0';
		v = v * 16 + (c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10
									 : c >= 'A' && c <= 'F'					? c - 'A' + 10
																			: 0);
	}
	return v;
}
// A string from the quote at s[pos]; pos ends after the closing quote.
inline std::string string_at(const char *s, int n, int &pos) {
	std::string t;
	++pos;
	while (pos < n && s[pos] != '"') {
		if (s[pos] != '\\' || pos + 1 >= n) {
			t += s[pos++];
			continue;
		}
		char e = s[pos + 1];
		pos += 2;
		if (e == 'n') {
			t += '\n';
		} else if (e == 't') {
			t += '\t';
		} else if (e == 'r') {
			t += '\r';
		} else if (e == 'b') {
			t += '\b';
		} else if (e == 'f') {
			t += '\f';
		} else if (e == 'u') {
			unsigned code = hex4(s, n, pos);
			pos += 4;
			if (code >= 0xd800 && code < 0xdc00 && pos + 1 < n && s[pos] == '\\' && s[pos + 1] == 'u') {
				unsigned low = hex4(s, n, pos + 2);
				if (low >= 0xdc00 && low < 0xe000) {
					code = 0x10000 + ((code - 0xd800) << 10) + (low - 0xdc00);
					pos += 6;
				}
			}
			utf8(t, code);
		} else {
			t += e;
		}
	}
	++pos;
	return t;
}
inline bool word_at(const char *s, int n, int pos, const char *p_word) {
	int len = (int)std::strlen(p_word);
	return pos + len <= n && std::strncmp(s + pos, p_word, len) == 0;
}
inline JsonNode parse_at(const char *s, int n, int &pos) {
	auto skip = [&]() {
		while (pos < n && std::isspace(static_cast<unsigned char>(s[pos]))) {
			++pos;
		}
	};
	skip();
	JsonNode r;
	if (pos >= n) {
		return r;
	}
	char c = s[pos];
	if (c == '{' || c == '[') {
		bool object = c == '{';
		char close = object ? '}' : ']';
		r.kind = object ? JsonNode::N_OBJECT : JsonNode::N_ARRAY;
		++pos;
		skip();
		while (pos < n && s[pos] != close) {
			if (object) {
				if (s[pos] != '"') {
					break;
				}
				r.keys.push_back(string_at(s, n, pos));
				skip();
				if (pos < n && s[pos] == ':') {
					++pos;
				}
			}
			r.vals.push_back(parse_at(s, n, pos));
			skip();
			if (pos < n && s[pos] == ',') {
				++pos;
				skip();
			} else {
				break;
			}
		}
		if (pos < n && s[pos] == close) {
			++pos;
		}
		return r;
	}
	if (c == '"') {
		r.kind = JsonNode::N_STR;
		r.text = string_at(s, n, pos);
		return r;
	}
	if (c == '-' || (c >= '0' && c <= '9')) {
		int st = pos;
		while (pos < n && (std::isdigit(static_cast<unsigned char>(s[pos])) || s[pos] == '.' || s[pos] == 'e' || s[pos] == 'E' || s[pos] == '+' || s[pos] == '-')) {
			++pos;
		}
		r.kind = JsonNode::N_NUM;
		r.num = std::strtod(std::string(s + st, pos - st).c_str(), nullptr);
		return r;
	}
	if (word_at(s, n, pos, "true") || word_at(s, n, pos, "false")) {
		r.kind = JsonNode::N_BOOL;
		r.bval = s[pos] == 't';
		pos += r.bval ? 4 : 5;
		return r;
	}
	if (word_at(s, n, pos, "null")) {
		pos += 4;
	}
	return r;
}
} // namespace khr_json

inline JsonNode json_parse(const std::string &p) {
	int pos = 0;
	return khr_json::parse_at(p.c_str(), (int)p.size(), pos);
}

// A JSON string literal.
inline std::string json_quote(const std::string &p_text) {
	std::string r = "\"";
	for (unsigned char ch : p_text) {
		if (ch == '"' || ch == '\\') {
			r += '\\';
			r += (char)ch;
		} else if (ch == '\n') {
			r += "\\n";
		} else if (ch < 0x20) {
			char buf[8];
			std::snprintf(buf, sizeof(buf), "\\u%04x", ch);
			r += buf;
		} else {
			r += (char)ch;
		}
	}
	return r + "\"";
}
// A Lottie (lottie-web 5.x schema) writer: shape layers (ty 4) of groups of rc/sh/el items with fl/st/tm/tr, and
// text layers (ty 5). Layers are collected bottom-first and written top-first, as Lottie draws layers[0] on top.
namespace lt {
static std::string out;
// Inter Regular, Inter Bold and Adwaita Mono (tools/fonts, or --fonts <dir>): empty when not found.
static std::string fonts[3];
static std::string num(double p_value) {
	char buf[32];
	std::snprintf(buf, sizeof(buf), "%.2f", p_value);
	return buf;
}
static std::string quote(const std::string &p_text) {
	std::string r = "\"";
	for (unsigned char c : p_text) {
		if (c == '\\' || c == '"') {
			r += '\\';
			r += (char)c;
		} else if (c < 0x20) {
			char buf[8];
			std::snprintf(buf, sizeof(buf), "\\u%04x", c);
			r += buf;
		} else {
			r += (char)c;
		}
	}
	return r + "\"";
}
static std::string fixed(const std::string &p_value) {
	return "{\"a\":0,\"k\":" + p_value + "}";
}
static std::string vec2(double p_x, double p_y) {
	return "[" + num(p_x) + "," + num(p_y) + "]";
}
static std::string rgb(unsigned p_rgb) {
	return num(((p_rgb >> 16) & 255) / 255.0) + "," + num(((p_rgb >> 8) & 255) / 255.0) + "," + num((p_rgb & 255) / 255.0);
}
// WCAG 2 contrast: relative luminance, the ratio of two colors, the more readable of white and near-black text on
// a color, and a color darkened (mixed toward black) until it reaches a ratio against a background.
static double luminance(unsigned p_rgb) {
	auto channel = [](unsigned p_c) {
		double c = p_c / 255.0;
		return c <= 0.03928 ? c / 12.92 : std::pow((c + 0.055) / 1.055, 2.4);
	};
	return 0.2126 * channel((p_rgb >> 16) & 255) + 0.7152 * channel((p_rgb >> 8) & 255) + 0.0722 * channel(p_rgb & 255);
}
static double contrast(unsigned p_a, unsigned p_b) {
	double a = luminance(p_a), b = luminance(p_b);
	return (std::max(a, b) + 0.05) / (std::min(a, b) + 0.05);
}
static unsigned readable_on(unsigned p_background) {
	return contrast(0xffffff, p_background) >= contrast(0x1c1c1c, p_background) ? 0xffffff : 0x1c1c1c;
}
static unsigned at_least(unsigned p_rgb, unsigned p_background, double p_ratio) {
	unsigned c = p_rgb;
	for (int step = 0; step < 20 && contrast(c, p_background) < p_ratio; ++step) {
		c = (((c >> 16) & 255) * 9 / 10) << 16 | (((c >> 8) & 255) * 9 / 10) << 8 | ((c & 255) * 9 / 10);
	}
	return c;
}
// 0 to 100 over [p_from, p_from + 4], held until p_until, then back to 0 over 6 frames: one visit.
static std::string blink(double p_from, double p_until) {
	auto key = [](double p_t, int p_v, bool p_last) {
		return "{\"t\":" + num(p_t) + ",\"s\":[" + std::to_string(p_v) + "]" +
				(p_last ? std::string() : ",\"i\":{\"x\":[1],\"y\":[1]},\"o\":{\"x\":[0],\"y\":[0]}") + "}";
	};
	return "{\"a\":1,\"k\":[" + key(p_from, 0, false) + "," + key(p_from + 4, 100, false) + "," + key(p_until, 100, false) + "," +
			key(p_until + 6, 0, true) + "]}";
}
// 0 to 100 over [p_from, p_to], linear.
static std::string ramp(double p_from, double p_to) {
	return "{\"a\":1,\"k\":[{\"t\":" + num(p_from) + ",\"s\":[0],\"i\":{\"x\":[1],\"y\":[1]},\"o\":{\"x\":[0],\"y\":[0]}},{\"t\":" +
			num(p_to) + ",\"s\":[100]}]}";
}
static std::string rect(double p_cx, double p_cy, double p_w, double p_h, double p_radius) {
	return "{\"ty\":\"rc\",\"d\":1,\"s\":" + fixed(vec2(p_w, p_h)) + ",\"p\":" + fixed(vec2(p_cx, p_cy)) +
			",\"r\":" + fixed(num(p_radius)) + "}";
}
static std::string path(const std::vector<std::pair<double, double>> &p_points, bool p_closed) {
	std::string v, t;
	for (size_t i = 0; i < p_points.size(); ++i) {
		v += (i ? "," : "") + vec2(p_points[i].first, p_points[i].second);
		t += (i ? "," : "") + vec2(0, 0);
	}
	return "{\"ty\":\"sh\",\"ks\":" + fixed("{\"i\":[" + t + "],\"o\":[" + t + "],\"v\":[" + v + "],\"c\":" + (p_closed ? "true" : "false") + "}") + "}";
}
static std::string fill(unsigned p_rgb) {
	return "{\"ty\":\"fl\",\"c\":" + fixed("[" + rgb(p_rgb) + ",1]") + ",\"o\":" + fixed("100") + ",\"r\":1}";
}
static std::string stroke(unsigned p_rgb, double p_width, int p_cap) {
	return "{\"ty\":\"st\",\"c\":" + fixed("[" + rgb(p_rgb) + ",1]") + ",\"o\":" + fixed("100") + ",\"w\":" + fixed(num(p_width)) +
			",\"lc\":" + std::to_string(p_cap) + ",\"lj\":2}";
}
// A trim path whose end runs 0 to 100 over [p_from, p_to]: the path draws itself along its length.
static std::string trim(double p_from, double p_to) {
	return "{\"ty\":\"tm\",\"s\":" + fixed("0") + ",\"e\":" + ramp(p_from, p_to) + ",\"o\":" + fixed("0") + ",\"m\":1}";
}
static std::string group(const std::string &p_items) {
	return "{\"ty\":\"gr\",\"it\":[" + p_items + ",{\"ty\":\"tr\",\"p\":" + fixed(vec2(0, 0)) + ",\"a\":" +
			fixed(vec2(0, 0)) + ",\"s\":" + fixed(vec2(100, 100)) + ",\"r\":" + fixed("0") + ",\"o\":" + fixed("100") + "}]}";
}
static std::string transform(double p_x, double p_y, const std::string &p_opacity) {
	return "{\"o\":" + p_opacity + ",\"r\":" + fixed("0") + ",\"p\":" + fixed("[" + num(p_x) + "," + num(p_y) + ",0]") +
			",\"a\":" + fixed("[0,0,0]") + ",\"s\":" + fixed("[100,100,100]") + "}";
}
struct Composition {
	double width = 0, height = 0, frames = 0;
	std::vector<std::string> layers; // bottom first
	// p_fade_from < 0: always shown.
	void shapes(const std::string &p_name, double p_fade_from, double p_fade_to, const std::string &p_shapes) {
		std::string opacity = p_fade_from < 0 ? fixed("100") : ramp(p_fade_from, p_fade_to);
		layers.push_back("{\"ddd\":0,\"ty\":4,\"nm\":" + quote(p_name) + ",\"sr\":1,\"ks\":" + transform(0, 0, opacity) +
				",\"ao\":0,\"shapes\":[" + p_shapes + "],\"ip\":0,\"op\":" + num(frames) + ",\"st\":0,\"bm\":0");
	}
	// p_justify: 0 left, 1 right, 2 center. The position is the first baseline's anchor.
	void text(const std::string &p_name, double p_x, double p_y, double p_fade_from, const std::string &p_text, double p_size,
			unsigned p_rgb, int p_justify, int p_font = 0) {
		text_with(p_name, p_x, p_y, ramp(p_fade_from, p_fade_from + 14), p_text, p_size, p_rgb, p_justify, p_font);
	}
	// A text layer whose text is p_values[k].second from frame p_values[k].first on.
	void text_keys(const std::string &p_name, double p_x, double p_y, double p_fade_from,
			const std::vector<std::pair<double, std::string>> &p_values, double p_size, unsigned p_rgb, int p_justify, int p_font) {
		std::string keys;
		for (const auto &v : p_values) {
			keys += (keys.empty() ? "" : ",") + std::string("{\"s\":{\"s\":") + num(p_size) + ",\"f\":" +
					std::string(p_font == 1 ? "\"SansBold\"" : p_font == 2 ? "\"Mono\""
																		   : "\"Sans\"") +
					",\"t\":" + quote(v.second) +
					",\"j\":" + std::to_string(p_justify) + ",\"tr\":0,\"lh\":" + num(p_size * 1.25) + ",\"ls\":0,\"fc\":[" + rgb(p_rgb) +
					"]},\"t\":" + num(v.first) + "}";
		}
		layers.push_back("{\"ddd\":0,\"ty\":5,\"nm\":" + quote(p_name) + ",\"sr\":1,\"ks\":" +
				transform(p_x, p_y, ramp(p_fade_from, p_fade_from + 14)) + ",\"ao\":0,\"t\":{\"d\":{\"k\":[" + keys +
				"]},\"p\":{},\"m\":{\"g\":1,\"a\":" + fixed(vec2(0, 0)) + "},\"a\":[]},\"ip\":0,\"op\":" + num(frames) +
				",\"st\":0,\"bm\":0");
	}
	void shapes_with(const std::string &p_name, const std::string &p_opacity, const std::string &p_shapes) {
		layers.push_back("{\"ddd\":0,\"ty\":4,\"nm\":" + quote(p_name) + ",\"sr\":1,\"ks\":" + transform(0, 0, p_opacity) +
				",\"ao\":0,\"shapes\":[" + p_shapes + "],\"ip\":0,\"op\":" + num(frames) + ",\"st\":0,\"bm\":0");
	}
	// p_font: 0 Sans, 1 SansBold, 2 Mono.
	void text_with(const std::string &p_name, double p_x, double p_y, const std::string &p_opacity, const std::string &p_text,
			double p_size, unsigned p_rgb, int p_justify, int p_font = 0) {
		layers.push_back("{\"ddd\":0,\"ty\":5,\"nm\":" + quote(p_name) + ",\"sr\":1,\"ks\":" + transform(p_x, p_y, p_opacity) +
				",\"ao\":0,\"t\":{\"d\":{\"k\":[{\"s\":{\"s\":" + num(p_size) + ",\"f\":" +
				std::string(p_font == 1 ? "\"SansBold\"" : p_font == 2 ? "\"Mono\""
																	   : "\"Sans\"") +
				",\"t\":" + quote(p_text) +
				",\"j\":" + std::to_string(p_justify) + ",\"tr\":0,\"lh\":" + num(p_size * 1.25) + ",\"ls\":0,\"fc\":[" + rgb(p_rgb) +
				"]},\"t\":0}]},\"p\":{},\"m\":{\"g\":1,\"a\":" + fixed(vec2(0, 0)) + "},\"a\":[]},\"ip\":0,\"op\":" + num(frames) +
				",\"st\":0,\"bm\":0");
	}
	// A font, embedded (origin 3: its TrueType data in fPath) when its file was read, so every renderer draws the same
	// glyphs; else named by family for the renderer to find.
	static std::string font(const char *p_name, const char *p_family, const char *p_style, int p_weight, const std::string &p_ttf) {
		std::string r = std::string("{\"fName\":\"") + p_name + "\",\"fFamily\":\"" + p_family + "\",\"fStyle\":\"" + p_style +
				"\",\"fWeight\":\"" + std::to_string(p_weight) + "\",\"ascent\":71.6";
		if (!p_ttf.empty()) {
			r += ",\"origin\":3,\"fPath\":\"data:font/ttf;base64," + base64(p_ttf) + "\"";
		}
		return r + "}";
	}
	static std::string base64(const std::string &p_bytes) {
		static const char *digits = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
		std::string r;
		for (size_t k = 0; k < p_bytes.size(); k += 3) {
			unsigned v = (unsigned char)p_bytes[k] << 16;
			v |= k + 1 < p_bytes.size() ? (unsigned char)p_bytes[k + 1] << 8 : 0;
			v |= k + 2 < p_bytes.size() ? (unsigned char)p_bytes[k + 2] : 0;
			r += digits[(v >> 18) & 63];
			r += digits[(v >> 12) & 63];
			r += k + 1 < p_bytes.size() ? digits[(v >> 6) & 63] : '=';
			r += k + 2 < p_bytes.size() ? digits[v & 63] : '=';
		}
		return r;
	}
	std::string json(const std::string &p_name, const std::string &p_description) const {
		std::string r = "{\"v\":\"5.7.0\",\"fr\":30,\"ip\":0,\"op\":" + num(frames) + ",\"w\":" + num(width) + ",\"h\":" +
				num(height) + ",\"nm\":" + quote(p_name) + ",\"ddd\":0,\"assets\":[],\"fonts\":{\"list\":[" + font("Sans", "Inter", "Regular", 400, fonts[0]) + "," +
				font("SansBold", "Inter", "Bold", 700, fonts[1]) + "," + font("Mono", "Adwaita Mono", "Regular", 400, fonts[2]) + "]},\"layers\":[";
		for (size_t i = 0; i < layers.size(); ++i) {
			r += (i ? "," : "") + layers[layers.size() - 1 - i] + ",\"ind\":" + std::to_string(i + 1) + "}";
		}
		return r + "],\"markers\":[],\"meta\":{\"g\":\"vsrel_diagrams\",\"k\":\"KHR_interactivity\",\"d\":" + quote(p_description) + "}}";
	}
};
// The KHR_interactivity authoring tool's palette (KhronosGroup/glTF-InteractivityGraph-AuthoringTool,
// src/authoring/socketColors.ts and src/css).
enum : unsigned {
	CANVAS = 0xffffff,
	DOTS = 0xb1b1b7, // the canvas's dot grid
	BANNER = 0xdfe3ea, // the canvas's banner
	CARD = 0xffffff, // a node
	CARD_EDGE = 0x000000,
	INK = 0x1c1c1c, // a node's header text
	TEXT = 0x1c2430, // socket names
	MUTED = 0x5c6879,
	FLOW = 0xb18cd9, // flow sockets and wires
	ACTIVE = 0x2c882c, // a node's outline while it runs
	LOG_PANEL = 0x12161d, // the log
	LOG_TEXT = 0xe6e9ef,
	LOG_DIM = 0x8b95a5,
	TYPE_BOOL = 0xd05c65,
	TYPE_INT = 0x4e9a51,
	TYPE_FLOAT = 0x4a90d9,
	TYPE_FLOAT2 = 0x2bb0a3,
	TYPE_FLOAT3 = 0xe0913a,
	TYPE_FLOAT4 = 0xc264a8,
	TYPE_CUSTOM = 0x9b7653,
	TYPE_OTHER = 0x868484,
};
} // namespace lt

static std::string declaration_op(const JsonNode &p_node, const std::vector<JsonNode> &p_decls) {
	const JsonNode *d = p_node.find("declaration");
	size_t i = d && d->kind == JsonNode::N_NUM ? (size_t)d->num : p_decls.size();
	const JsonNode *op = i < p_decls.size() ? p_decls[i].find("op") : nullptr;
	return op && op->kind == JsonNode::N_STR ? op->text : std::string("?");
}

// A node header's color: its operation's category, the segment before the "/".
static unsigned category_color(const std::string &p_op) {
	std::string category = p_op.substr(0, p_op.find('/'));
	static const std::pair<const char *, unsigned> colors[] = { { "flow", 0xb18cd9 }, { "event", 0xf8a848 }, { "math", 0xbaf691 },
		{ "pointer", 0x7ddede }, { "animation", 0xe1b739 }, { "node", 0xd97aff }, { "variable", 0x59ef73 } };
	for (const auto &c : colors) {
		if (category == c.first) {
			return c.second;
		}
	}
	return lt::TYPE_OTHER;
}

static unsigned signature_color(const std::string &p_signature) {
	static const std::pair<const char *, unsigned> colors[] = { { "bool", lt::TYPE_BOOL }, { "int", lt::TYPE_INT },
		{ "float", lt::TYPE_FLOAT }, { "float2", lt::TYPE_FLOAT2 }, { "float3", lt::TYPE_FLOAT3 }, { "float4", lt::TYPE_FLOAT4 },
		{ "custom", lt::TYPE_CUSTOM } };
	for (const auto &c : colors) {
		if (p_signature == c.first) {
			return c.second;
		}
	}
	return lt::TYPE_OTHER;
}

// A literal or configuration value as the authoring tool shows it: elements joined by ", ", whole numbers
// without decimals.
static std::string value_text(const JsonNode &p_value) {
	if (p_value.kind != JsonNode::N_ARRAY) {
		return p_value.kind == JsonNode::N_STR ? p_value.text : std::string();
	}
	std::string text;
	for (size_t e = 0; e < p_value.vals.size(); ++e) {
		const JsonNode &x = p_value.vals[e];
		std::string one = x.kind == JsonNode::N_NUM ? lt::num(x.num) : x.kind == JsonNode::N_BOOL ? std::string(x.bval ? "true" : "false")
																								  : x.text;
		if (one.size() > 3 && one.substr(one.size() - 3) == ".00") {
			one = one.substr(0, one.size() - 3);
		}
		text += (e ? ", " : "") + one;
	}
	return text;
}

// The glTF nodes the run selects after start (--select), in order, each at its time in seconds after start.
static std::vector<std::pair<int, double>> selections;
// The glTF document the run's pointer/get reads (--model); without one, the program's own.
static JsonNode model_document;
static bool has_model = false;

namespace kd {
struct Pin {
	std::string name, type, note; // type: the signature, or "flow"; note: an unwired input's literal
	bool flow = false;
	double x = 0, y = 0;
};
struct Node {
	std::string op;
	bool flowing = false; // has a flow in or out
	int rank = -1000000; // unset until the layout places the node
	double x = 0, y = 0, w = 0, h = 0;
	std::vector<Pin> in, out;
	std::vector<std::string> config; // "name: value", one line per configuration entry
};
struct Wire {
	int from, to;
	size_t from_pin, to_pin;
	bool flow;
};
// The drawn graph as text (written beside the .lot as <name>.nodes.json): each node's operation, configuration,
// inputs and outputs with their types, and where each socket's wire comes from or goes to, for a reader who cannot
// see the drawing.
static std::string listing;
static double text_width(const std::string &p_text, double p_size) {
	return p_text.size() * p_size * 0.58;
}
static size_t pin(std::vector<Pin> &r_pins, const std::string &p_name, bool p_flow, const std::string &p_type) {
	for (size_t i = 0; i < r_pins.size(); ++i) {
		if (r_pins[i].name == p_name && r_pins[i].flow == p_flow) {
			if (r_pins[i].type.empty()) {
				r_pins[i].type = p_type;
			}
			return i;
		}
	}
	Pin p;
	p.name = p_name;
	p.flow = p_flow;
	p.type = p_flow ? "flow" : p_type;
	r_pins.push_back(p);
	return r_pins.size() - 1;
}
// React Flow's default edge: a cubic from a source handle rightward into a target handle from its left.
static std::string bezier(double p_x1, double p_y1, double p_x2, double p_y2) {
	double dx = std::max(40.0, std::abs(p_x2 - p_x1) * 0.5);
	return "{\"ty\":\"sh\",\"ks\":" +
			lt::fixed("{\"i\":[[0,0]," + lt::vec2(-dx, 0) + "],\"o\":[" + lt::vec2(dx, 0) + ",[0,0]],\"v\":[" + lt::vec2(p_x1, p_y1) + "," +
					lt::vec2(p_x2, p_y2) + "],\"c\":false}") +
			"}";
}
static std::string ellipse(double p_cx, double p_cy, double p_d) {
	return "{\"ty\":\"el\",\"d\":1,\"s\":" + lt::fixed(lt::vec2(p_d, p_d)) + ",\"p\":" + lt::fixed(lt::vec2(p_cx, p_cy)) + "}";
}
} // namespace kd

// The behavior graph as the KHR_interactivity authoring tool draws it: a white card per node with a header in its
// category's color, input sockets on the left and outputs on the right, each with a type badge and an 11 px handle,
// and 2 px wires (flows purple, values in their type's color), laid out left to right in columns ranked along the
// flows. Then the graph runs from event/onStart: each step outlines its node in green, each flow taken draws itself,
// and each debug/log adds its filled-in message to the log.
static bool render_graph(const JsonNode &g, const JsonNode *document, const std::string &p_title, const LocalVector<String> *p_answers, std::string &r_why) {
	using namespace lt;
	const JsonNode *nodes = g.find("nodes");
	const JsonNode *decls = g.find("declarations");
	const JsonNode *types = g.find("types");
	if (!nodes || nodes->kind != JsonNode::N_ARRAY) {
		lt::out.clear();
		r_why = "the graph has no nodes array";
		return false;
	}
	const std::vector<JsonNode> no_json;
	const std::vector<JsonNode> &dv = decls ? decls->vals : no_json;
	const int N = (int)nodes->vals.size();
	std::vector<kd::Node> b(N);
	std::vector<kd::Wire> wires;
	auto signature = [&](const JsonNode *p_type) {
		size_t i = p_type && p_type->kind == JsonNode::N_NUM ? (size_t)p_type->num : (size_t)-1;
		const JsonNode *sig = types && i < types->vals.size() ? types->vals[i].find("signature") : nullptr;
		return sig && sig->kind == JsonNode::N_STR ? sig->text : std::string();
	};
	auto declared = [&](int p_node, const char *p_side, const std::string &p_socket) {
		const JsonNode *d = nodes->vals[p_node].find("declaration");
		size_t i = d && d->kind == JsonNode::N_NUM ? (size_t)d->num : dv.size();
		const JsonNode *side = i < dv.size() ? dv[i].find(p_side) : nullptr;
		const JsonNode *sock = side ? side->find(p_socket) : nullptr;
		return sock ? signature(sock->find("type")) : std::string();
	};
	const JsonNode *variables = g.find("variables");
	for (int i = 0; i < N; ++i) {
		b[i].op = declaration_op(nodes->vals[i], dv);
		const JsonNode *cfg = nodes->vals[i].find("configuration");
		for (size_t k = 0; cfg && cfg->kind == JsonNode::N_OBJECT && k < cfg->vals.size(); ++k) {
			const JsonNode *value = cfg->vals[k].find("value");
			std::string text = value ? value_text(*value) : std::string();
			const std::string &key = cfg->keys[k];
			// Variables and custom events are indices into the graph's arrays: show the name each one stands for (its
			// name, else its id), then the index and a variable's type.
			const JsonNode *table = key == "variable" || key == "variables" ? variables : key == "event" ? g.find("events")
																										 : nullptr;
			if (table && value && value->kind == JsonNode::N_ARRAY) {
				text.clear();
				for (const JsonNode &x : value->vals) {
					size_t vi = x.kind == JsonNode::N_NUM ? (size_t)x.num : table->vals.size();
					const JsonNode *entry = vi < table->vals.size() ? &table->vals[vi] : nullptr;
					const JsonNode *name = entry ? entry->find("name") : nullptr;
					name = name && name->kind == JsonNode::N_STR ? name : entry ? entry->find("id")
																				: nullptr;
					std::string type = table == variables && entry ? signature(entry->find("type")) : std::string();
					text += (text.empty() ? "" : ", ") + (name && name->kind == JsonNode::N_STR ? name->text + " " : std::string()) + "(#" +
							std::to_string(vi) + (type.empty() ? "" : ", " + type) + ")";
				}
			}
			b[i].config.push_back(key + ": " + text);
		}
	}
	for (int i = 0; i < N; ++i) {
		const JsonNode *flows = nodes->vals[i].find("flows");
		if (!flows || flows->kind != JsonNode::N_OBJECT) {
			continue;
		}
		for (size_t k = 0; k < flows->vals.size(); ++k) {
			const JsonNode *nv = flows->vals[k].find("node");
			int to = nv ? (int)nv->num : -1;
			if (to < 0 || to >= N) {
				continue;
			}
			const JsonNode *sock = flows->vals[k].find("socket");
			std::string in_name = sock && sock->kind == JsonNode::N_STR ? sock->text : "in";
			b[i].flowing = b[to].flowing = true;
			wires.push_back({ i, to, kd::pin(b[i].out, flows->keys[k], true, ""), kd::pin(b[to].in, in_name, true, ""), true });
		}
	}
	for (int i = 0; i < N; ++i) {
		const JsonNode *values = nodes->vals[i].find("values");
		if (!values || values->kind != JsonNode::N_OBJECT) {
			continue;
		}
		for (size_t k = 0; k < values->vals.size(); ++k) {
			const JsonNode &v = values->vals[k];
			const JsonNode *nv = v.find("node");
			int from = nv && nv->kind == JsonNode::N_NUM ? (int)nv->num : -1;
			std::string type = declared(i, "inputValueSockets", values->keys[k]);
			if (from >= 0 && from < N) {
				const JsonNode *sock = v.find("socket");
				std::string out_name = sock && sock->kind == JsonNode::N_STR ? sock->text : "value";
				std::string out_type = declared(from, "outputValueSockets", out_name);
				if (out_type.empty()) {
					out_type = type;
				}
				size_t op = kd::pin(b[from].out, out_name, false, out_type);
				size_t ip = kd::pin(b[i].in, values->keys[k], false, type.empty() ? out_type : type);
				wires.push_back({ from, i, op, ip, false });
				continue;
			}
			if (type.empty()) {
				type = signature(v.find("type"));
			}
			size_t ip = kd::pin(b[i].in, values->keys[k], false, type);
			const JsonNode *lit = v.find("value");
			if (lit && lit->kind == JsonNode::N_ARRAY && !lit->vals.empty()) {
				b[i].in[ip].note = "= " + value_text(*lit);
			}
		}
	}
	// Socket types the declarations leave out, from the KHR_interactivity specification: a variable's get and set
	// carry its declared type; math operands share one type; a comparison yields bool; a branch's or a loop's condition
	// is bool and a switch's selection is int. They spread along wires and through math nodes until nothing changes.
	auto value_pin = [](std::vector<kd::Pin> &r_pins, const std::string &p_name) -> kd::Pin * {
		for (kd::Pin &pin : r_pins) {
			if (!pin.flow && pin.name == p_name) {
				return &pin;
			}
		}
		return nullptr;
	};
	auto variable_type = [&](size_t p_index) {
		return variables && p_index < variables->vals.size() ? signature(variables->vals[p_index].find("type")) : std::string();
	};
	auto settle = [](kd::Pin *p_pin, const std::string &p_type) {
		if (p_pin && p_pin->type.empty() && !p_type.empty()) {
			p_pin->type = p_type;
		}
	};
	for (int i = 0; i < N; ++i) {
		const std::string &op = b[i].op;
		const JsonNode *cfg = nodes->vals[i].find("configuration");
		auto indices = [&](const char *p_key) {
			std::vector<size_t> r;
			const JsonNode *entry = cfg ? cfg->find(p_key) : nullptr;
			const JsonNode *value = entry ? entry->find("value") : nullptr;
			for (size_t k = 0; value && k < value->vals.size(); ++k) {
				r.push_back((size_t)value->vals[k].num);
			}
			return r;
		};
		if (op == "variable/get") {
			for (size_t v : indices("variable")) {
				settle(value_pin(b[i].out, "value"), variable_type(v));
			}
		} else if (op == "variable/set") {
			for (size_t v : indices("variables")) {
				settle(value_pin(b[i].in, std::to_string(v)), variable_type(v));
			}
		} else if (op == "flow/branch" || op == "flow/while") {
			settle(value_pin(b[i].in, "condition"), "bool");
		} else if (op == "flow/switch") {
			settle(value_pin(b[i].in, "selection"), "int");
		} else if (op == "math/lt" || op == "math/le" || op == "math/gt" || op == "math/ge" || op == "math/eq") {
			settle(value_pin(b[i].out, "value"), "bool");
		}
	}
	for (int pass = 0; pass < N + 2; ++pass) {
		bool changed = false;
		auto spread = [&](kd::Pin *p_a, kd::Pin *p_b) {
			if (p_a && p_b && p_a->type.empty() != p_b->type.empty()) {
				(p_a->type.empty() ? p_a : p_b)->type = (p_a->type.empty() ? p_b : p_a)->type;
				changed = true;
			}
		};
		for (kd::Wire &w : wires) {
			if (!w.flow) {
				spread(&b[w.from].out[w.from_pin], &b[w.to].in[w.to_pin]);
			}
		}
		for (kd::Node &n : b) {
			bool compare = n.op == "math/lt" || n.op == "math/le" || n.op == "math/gt" || n.op == "math/ge" || n.op == "math/eq";
			if (n.op.rfind("math/", 0) == 0) {
				spread(value_pin(n.in, "a"), value_pin(n.in, "b"));
				if (!compare) {
					spread(value_pin(n.in, "a"), value_pin(n.out, "value"));
					spread(value_pin(n.in, "b"), value_pin(n.out, "value"));
				}
			}
		}
		if (!changed) {
			break;
		}
	}
	const int UNSET = -1000000;
	// Columns: flowing nodes by breadth-first depth along flows from the nodes nothing flows into; any other node one
	// column before its first consumer.
	std::vector<int> order;
	std::vector<char> has_in(N, 0);
	for (const kd::Wire &w : wires) {
		has_in[w.to] |= w.flow;
	}
	for (int pass = 0; pass < 2; ++pass) {
		for (int s = 0; s < N; ++s) {
			if (!b[s].flowing || b[s].rank != UNSET || (pass == 0 && has_in[s])) {
				continue;
			}
			b[s].rank = 0;
			order.push_back(s);
			for (size_t q = order.size() - 1; q < order.size(); ++q) {
				for (const kd::Wire &w : wires) {
					if (w.flow && w.from == order[q] && b[w.to].rank == UNSET) {
						b[w.to].rank = b[order[q]].rank + 1;
						order.push_back(w.to);
					}
				}
			}
		}
	}
	for (int it = 0; it < N; ++it) {
		for (const kd::Wire &w : wires) {
			if (!w.flow && !b[w.from].flowing && b[w.to].rank != UNSET && (b[w.from].rank == UNSET || b[w.to].rank - 1 < b[w.from].rank)) {
				b[w.from].rank = b[w.to].rank - 1;
			}
		}
	}
	// A pure node may sit left of column 0; shift every column so the leftmost is 0. A node nothing places goes there.
	int lowest = 0, highest = 0;
	for (const kd::Node &n : b) {
		lowest = n.rank == UNSET ? lowest : std::min(lowest, n.rank);
	}
	for (kd::Node &n : b) {
		n.rank = (n.rank == UNSET ? lowest : n.rank) - lowest;
		highest = std::max(highest, n.rank);
	}
	const double STEP = 16, START = 30, LOGROW = 20, PANELS_TOP = 68;
	// Run the graph from each event/onStart as a KHR_interactivity engine would: a flow runs to its end before the
	// next, values are pulled when an operation needs them, and a debug/log fills its {name} placeholders from its
	// inputs. The steps, the flows taken and the log drive the animation.
	struct Value {
		double v = 0; // the first component
		int kind = 0; // 0 int, 1 float, 2 bool, 3 float2, 4 float3, 5 float4, 6 ref
		double more[3] = { 0, 0, 0 };
		std::string ref; // a ref's JSON pointer, such as /nodes/4
	};
	auto count = [](int p_kind) { return p_kind >= 3 && p_kind <= 5 ? p_kind - 1 : 1; };
	auto comp = [](const Value &p_value, int p_k) { return p_k == 0 ? p_value.v : p_k < 4 && p_value.kind >= 3 && p_value.kind <= 5 ? p_value.more[p_k - 1]
																																	: p_value.v; };
	auto put = [](Value &r_value, int p_k, double p_x) {
		if (p_k == 0) {
			r_value.v = p_x;
		} else if (p_k < 4) {
			r_value.more[p_k - 1] = p_x;
		}
	};
	auto number = [](double p_x) -> std::string {
		if (p_x == (double)(long long)p_x) {
			return std::to_string((long long)p_x);
		}
		char buf[32];
		std::snprintf(buf, sizeof(buf), "%g", p_x);
		return buf;
	};
	auto show = [&](const Value &p_value) -> std::string {
		if (p_value.kind == 2) {
			return p_value.v != 0 ? "true" : "false";
		}
		if (p_value.kind == 6) {
			return p_value.ref;
		}
		if (p_value.kind >= 3 && p_value.kind <= 5) {
			std::string r = "(";
			for (int k = 0; k < count(p_value.kind); ++k) {
				r += (k ? ", " : "") + number(comp(p_value, k));
			}
			return r + ")";
		}
		return p_value.kind == 0 ? std::to_string((long long)p_value.v) : number(p_value.v);
	};
	auto kind_of = [](const std::string &p_signature) {
		return p_signature == "float" ? 1 : p_signature == "bool" ? 2
				: p_signature == "float2"						  ? 3
				: p_signature == "float3"						  ? 4
				: p_signature == "float4"						  ? 5
				: p_signature == "ref"							  ? 6
																  : 0;
	};
	// A literal's value array as a value of the given kind.
	auto literal = [&](const JsonNode *p_array, int p_kind) {
		Value r;
		r.kind = p_kind;
		for (size_t k = 0; p_array && p_array->kind == JsonNode::N_ARRAY && k < p_array->vals.size() && k < 4; ++k) {
			const JsonNode &x = p_array->vals[k];
			if (x.kind == JsonNode::N_STR) {
				r.ref = x.text;
			} else {
				put(r, (int)k, x.kind == JsonNode::N_BOOL ? (x.bval ? 1 : 0) : x.num);
			}
			if (k == 0 && x.kind == JsonNode::N_BOOL) {
				r.kind = 2;
			}
		}
		return r;
	};
	auto config_values = [&](int p_node, const char *p_key) -> const JsonNode * {
		const JsonNode *cfg = nodes->vals[p_node].find("configuration");
		const JsonNode *entry = cfg ? cfg->find(p_key) : nullptr;
		const JsonNode *value = entry ? entry->find("value") : nullptr;
		return value && value->kind == JsonNode::N_ARRAY ? value : nullptr;
	};
	auto config_number = [&](int p_node, const char *p_key, double p_default) {
		const JsonNode *value = config_values(p_node, p_key);
		return value && !value->vals.empty() && value->vals[0].kind == JsonNode::N_NUM ? value->vals[0].num : p_default;
	};
	std::vector<Value> vars;
	for (size_t k = 0; variables && k < variables->vals.size(); ++k) {
		vars.push_back(literal(variables->vals[k].find("value"), kind_of(signature(variables->vals[k].find("type")))));
	}
	std::string unsupported;
	// What event nodes produced when they last fired: their output values by socket.
	std::vector<std::vector<std::pair<std::string, Value>>> fired(N);
	// The glTF properties the graph writes, by JSON pointer; one it has not written reads from the document.
	std::vector<std::pair<std::string, Value>> written;
	std::function<Value(int, const std::string &)> eval;
	auto input = [&](int p_node, const std::string &p_socket) -> Value {
		const JsonNode *values = nodes->vals[p_node].find("values");
		const JsonNode *v = values ? values->find(p_socket) : nullptr;
		if (!v) {
			return Value();
		}
		const JsonNode *ref = v->find("node");
		if (ref && ref->kind == JsonNode::N_NUM && (int)ref->num >= 0 && (int)ref->num < N) {
			const JsonNode *socket = v->find("socket");
			return eval((int)ref->num, socket && socket->kind == JsonNode::N_STR ? socket->text : "value");
		}
		return literal(v->find("value"), kind_of(signature(v->find("type"))));
	};
	// A pointer template with its parameters filled from the node's inputs: [name] an int as itself, {name} a ref by its
	// last segment (/materials/4 fills {materialRef} with 4).
	auto pointer_path = [&](int p_node) {
		const JsonNode *templ = config_values(p_node, "pointer");
		std::string text = templ && !templ->vals.empty() ? templ->vals[0].text : std::string(), path;
		for (size_t k = 0; k < text.size(); ++k) {
			const char open = text[k];
			if (open != '[' && open != '{') {
				path += open;
				continue;
			}
			if (k + 1 < text.size() && text[k + 1] == open) { // a doubled bracket is a literal one
				path += open;
				++k;
				continue;
			}
			size_t close = text.find(open == '[' ? ']' : '}', k);
			if (close == std::string::npos) {
				path += text.substr(k);
				break;
			}
			Value p = input(p_node, text.substr(k + 1, close - k - 1));
			path += p.kind == 6 ? p.ref.substr(p.ref.rfind('/') + 1) : std::to_string((long long)p.v);
			k = close;
		}
		return path;
	};
	auto pointer_kind = [&](int p_node) {
		const JsonNode *type = config_values(p_node, "type");
		return kind_of(signature(type && !type->vals.empty() ? &type->vals[0] : nullptr));
	};
	auto read_pointer = [&](const std::string &p_path, int p_kind) {
		for (const auto &w : written) {
			if (w.first == p_path) {
				return w.second;
			}
		}
		const JsonNode *at = document;
		for (size_t k = 1; at && k <= p_path.size();) {
			size_t end = p_path.find('/', k);
			end = end == std::string::npos ? p_path.size() : end;
			std::string key = p_path.substr(k, end - k);
			at = at->kind == JsonNode::N_ARRAY		 ? (std::strtoul(key.c_str(), nullptr, 10) < at->vals.size() ? &at->vals[std::strtoul(key.c_str(), nullptr, 10)] : nullptr)
					: at->kind == JsonNode::N_OBJECT ? at->find(key)
													 : nullptr;
			k = end + 1;
		}
		if (at && at != document) {
			JsonNode one;
			one.kind = JsonNode::N_ARRAY;
			one.vals.push_back(*at);
			return literal(at->kind == JsonNode::N_ARRAY ? at : &one, p_kind);
		}
		// The glTF default: a scale is all ones, anything else zero.
		Value r;
		r.kind = p_kind;
		bool scale = p_path.size() >= 6 && p_path.substr(p_path.size() - 6) == "/scale";
		for (int k = 0; k < count(p_kind); ++k) {
			put(r, k, scale ? 1 : 0);
		}
		return r;
	};
	auto unary = [&](const Value &p_x, double (*p_f)(double)) {
		Value r = p_x;
		for (int k = 0; k < count(p_x.kind); ++k) {
			put(r, k, p_f(comp(p_x, k)));
		}
		return r;
	};
	eval = [&](int p_node, const std::string &p_socket) -> Value {
		const std::string &op = b[p_node].op;
		for (const auto &out : fired[p_node]) {
			if (out.first == p_socket) {
				return out.second;
			}
		}
		if (op == "variable/get") {
			const JsonNode *which = config_values(p_node, "variable");
			size_t i = which && !which->vals.empty() ? (size_t)which->vals[0].num : vars.size();
			return i < vars.size() ? vars[i] : Value();
		}
		if (op == "pointer/get") {
			Value r = read_pointer(pointer_path(p_node), pointer_kind(p_node));
			if (p_socket == "isValid") {
				r = Value();
				r.kind = 2;
				r.v = 1;
			}
			return r;
		}
		if (op == "math/select") {
			return input(p_node, "condition").v != 0 ? input(p_node, "a") : input(p_node, "b");
		}
		if (op == "math/switch") {
			Value selection = input(p_node, "selection");
			const JsonNode *cases = config_values(p_node, "cases");
			for (size_t k = 0; cases && k < cases->vals.size(); ++k) {
				if (cases->vals[k].num == selection.v) {
					return input(p_node, std::to_string((long long)cases->vals[k].num));
				}
			}
			return input(p_node, "default");
		}
		if (op == "math/combine2" || op == "math/combine3" || op == "math/combine4") {
			Value r;
			int n = op.back() - '0';
			r.kind = n + 1;
			const char *names[4] = { "a", "b", "c", "d" };
			for (int k = 0; k < n; ++k) {
				put(r, k, input(p_node, names[k]).v);
			}
			return r;
		}
		if (op == "math/extract2" || op == "math/extract3" || op == "math/extract4") {
			Value r;
			r.kind = 1;
			r.v = comp(input(p_node, "a"), std::atoi(p_socket.c_str()));
			return r;
		}
		if (op == "ref/eq") {
			Value r;
			r.kind = 2;
			r.v = input(p_node, "a").ref == input(p_node, "b").ref;
			return r;
		}
		Value x = input(p_node, "a"), y = input(p_node, "b"), r;
		r.kind = x.kind == 1 || y.kind == 1 ? 1 : x.kind;
		r.kind = x.kind >= 3 && x.kind <= 5 ? x.kind : y.kind >= 3 && y.kind <= 5 ? y.kind
																				  : r.kind;
		int n = count(r.kind);
		auto each = [&](double (*p_f)(double, double, int)) {
			for (int k = 0; k < n; ++k) {
				put(r, k, p_f(comp(x, k), comp(y, k), r.kind));
			}
		};
		if (op == "math/add") {
			each([](double a, double b, int) { return a + b; });
		} else if (op == "math/sub") {
			each([](double a, double b, int) { return a - b; });
		} else if (op == "math/mul") {
			each([](double a, double b, int) { return a * b; });
		} else if (op == "math/div") {
			// Floats divide as IEEE 754 does (a zero divisor gives an infinity or NaN); ints truncate, and a zero divisor
			// gives 0.
			each([](double a, double b, int kind) { return kind != 0 ? a / b : b == 0 ? 0
																					  : (double)((long long)a / (long long)b); });
		} else if (op == "math/rem") {
			each([](double a, double b, int kind) { return kind != 0 ? std::fmod(a, b) : b == 0 ? 0
																								: std::fmod(a, b); });
		} else if (op == "math/min") {
			each([](double a, double b, int) { return std::min(a, b); });
		} else if (op == "math/max") {
			each([](double a, double b, int) { return std::max(a, b); });
		} else if (op == "math/pow") {
			each([](double a, double b, int) { return std::pow(a, b); });
		} else if (op == "math/lt" || op == "math/le" || op == "math/gt" || op == "math/ge" || op == "math/eq") {
			bool all = true;
			for (int k = 0; k < n; ++k) {
				double a = comp(x, k), c = comp(y, k);
				all = all && (op == "math/lt" ? a < c : op == "math/le" ? a <= c
											 : op == "math/gt"			? a > c
											 : op == "math/ge"			? a >= c
																		: a == c);
			}
			r = Value();
			r.kind = 2;
			r.v = all;
		} else if (op == "math/neg") {
			r = unary(x, [](double a) { return -a; });
		} else if (op == "math/abs") {
			r = unary(x, [](double a) { return std::fabs(a); });
		} else if (op == "math/floor") {
			r = unary(x, [](double a) { return std::floor(a); });
		} else if (op == "math/ceil") {
			r = unary(x, [](double a) { return std::ceil(a); });
		} else if (op == "math/not") {
			r.kind = x.kind;
			r.v = x.kind == 2 ? (x.v == 0) : (double)~(long long)x.v;
		} else if (op == "math/and" || op == "math/or" || op == "math/xor") {
			// bool as logic; int as KHR's (32-bit two's complement), as the kernel's arith (Search.lean)
			uint32_t a = (uint32_t)(long long)x.v, b = (uint32_t)(long long)y.v;
			r.v = x.kind == 2 ? (op == "math/and" ? (x.v != 0 && y.v != 0) : op == "math/or" ? (x.v != 0 || y.v != 0)
																							 : ((x.v != 0) != (y.v != 0)))
							  : (double)(int32_t)(op == "math/and" ? (a & b) : op == "math/or" ? (a | b)
																							   : (a ^ b));
		} else if (op == "math/lsl" || op == "math/asr") {
			// a shift takes its amount's low 5 bits; asr keeps the sign
			uint32_t a = (uint32_t)(long long)x.v, b = (uint32_t)(long long)y.v & 31u;
			r.kind = 0;
			r.v = op == "math/lsl" ? (double)(int32_t)(a << b) : (double)((int32_t)a >> b);
		} else if (unsupported.empty()) {
			unsupported = op;
		}
		return r;
	};
	struct Step {
		int node;
		double t;
	};
	struct Hop {
		size_t wire;
		double t;
	};
	struct Said {
		std::string text;
		double t;
	};
	std::vector<Step> steps;
	std::vector<Hop> hops;
	std::vector<Said> said;
	// The variables, as a debugger's watch list: each one's value from the start, then each write and when. The
	// glTF properties the run writes follow them, each from its first write.
	std::vector<std::vector<std::pair<double, std::string>>> watch(vars.size());
	for (size_t k = 0; k < vars.size(); ++k) {
		watch[k].push_back({ 0, show(vars[k]) });
	}
	std::vector<std::string> watched_pointers;
	// Each activation from outside (the start, a selection, a tick, a delay done) runs at most LIMIT steps.
	const size_t LIMIT = 2000;
	size_t limit_at = LIMIT;
	auto now = [&]() { return START + (steps.empty() ? 0 : steps.size() - 1) * STEP; };
	std::function<void(int)> run;
	auto follow = [&](int p_node, const std::string &p_socket) {
		for (size_t w = 0; w < wires.size(); ++w) {
			if (wires[w].flow && wires[w].from == p_node && b[p_node].out[wires[w].from_pin].name == p_socket) {
				hops.push_back({ w, now() });
				run(wires[w].to);
				return;
			}
		}
	};
	// The run's clock in seconds, and the flow/setDelay nodes whose done is still to come, each with when it is due.
	double clock = 0;
	std::vector<std::pair<double, int>> delays;
	// Custom events sent and not yet received, by event index with their values.
	std::vector<std::pair<size_t, std::vector<std::pair<std::string, Value>>>> sent;
	const JsonNode *events = g.find("events");
	run = [&](int p_node) {
		if (steps.size() >= limit_at) {
			return;
		}
		steps.push_back({ p_node, START + steps.size() * STEP });
		const std::string &op = b[p_node].op;
		if (op == "flow/branch") {
			follow(p_node, input(p_node, "condition").v != 0 ? "true" : "false");
		} else if (op == "flow/while") {
			while (steps.size() < limit_at && input(p_node, "condition").v != 0) {
				follow(p_node, "loopBody");
				steps.push_back({ p_node, START + steps.size() * STEP });
			}
			follow(p_node, "completed");
		} else if (op == "flow/switch") {
			Value selection = input(p_node, "selection");
			const JsonNode *cases = config_values(p_node, "cases");
			std::string taken = "default";
			for (size_t k = 0; cases && k < cases->vals.size(); ++k) {
				if (cases->vals[k].num == selection.v) {
					taken = std::to_string((long long)cases->vals[k].num);
					break;
				}
			}
			follow(p_node, taken);
		} else if (op == "flow/sequence") {
			// Outputs run in the order of their socket ids, compared as UTF-16 code units.
			auto utf16 = [](const std::string &p_text) {
				std::vector<unsigned> units;
				for (size_t k = 0; k < p_text.size();) {
					unsigned char c = p_text[k];
					int extra = c >= 0xf0 ? 3 : c >= 0xe0 ? 2
							: c >= 0xc0					  ? 1
														  : 0;
					unsigned code = extra ? c & (0x3f >> extra) : c;
					for (int e = 1; e <= extra && k + e < p_text.size(); ++e) {
						code = (code << 6) | (p_text[k + e] & 0x3f);
					}
					k += extra + 1;
					if (code >= 0x10000) {
						units.push_back(0xd800 + ((code - 0x10000) >> 10));
						units.push_back(0xdc00 + ((code - 0x10000) & 0x3ff));
					} else {
						units.push_back(code);
					}
				}
				return units;
			};
			std::vector<std::string> outs;
			for (const kd::Pin &pin : b[p_node].out) {
				outs.push_back(pin.name);
			}
			std::sort(outs.begin(), outs.end(), [&](const std::string &p_a, const std::string &p_b) { return utf16(p_a) < utf16(p_b); });
			for (const std::string &o : outs) {
				follow(p_node, o);
			}
		} else {
			if (op == "variable/set") {
				const JsonNode *which = config_values(p_node, "variables");
				for (size_t k = 0; which && k < which->vals.size(); ++k) {
					size_t i = (size_t)which->vals[k].num;
					if (i < vars.size()) {
						int kind = vars[i].kind;
						vars[i] = input(p_node, std::to_string(i));
						vars[i].kind = kind;
						watch[i].push_back({ now(), show(vars[i]) });
					}
				}
			} else if (op == "pointer/set") {
				std::string path = pointer_path(p_node);
				Value value = input(p_node, "value");
				value.kind = pointer_kind(p_node);
				size_t k = 0;
				while (k < written.size() && written[k].first != path) {
					++k;
				}
				if (k == written.size()) {
					written.push_back({ path, value });
				}
				written[k].second = value;
				size_t row = std::find(watched_pointers.begin(), watched_pointers.end(), path) - watched_pointers.begin();
				if (row == watched_pointers.size()) {
					watched_pointers.push_back(path);
					watch.push_back({});
				}
				watch[vars.size() + row].push_back({ now(), show(value) });
			} else if (op == "flow/setDelay") {
				delays.push_back({ clock + std::max(0.0, input(p_node, "duration").v), p_node });
			} else if (op == "event/send") {
				size_t e = (size_t)config_number(p_node, "event", -1);
				const JsonNode *declared = events && e < events->vals.size() ? events->vals[e].find("values") : nullptr;
				std::vector<std::pair<std::string, Value>> values;
				for (size_t k = 0; declared && k < declared->keys.size(); ++k) {
					values.push_back({ declared->keys[k], input(p_node, declared->keys[k]) });
				}
				sent.push_back({ e, values });
			} else if (op.rfind("debug/", 0) == 0) {
				const JsonNode *message = config_values(p_node, "message");
				std::string text = message && !message->vals.empty() ? message->vals[0].text : std::string();
				std::string filled;
				for (size_t k = 0; k < text.size(); ++k) {
					size_t close = text[k] == '{' ? text.find('}', k) : std::string::npos;
					if (close == std::string::npos) {
						filled += text[k];
						continue;
					}
					filled += show(input(p_node, text.substr(k + 1, close - k - 1)));
					k = close;
				}
				said.push_back({ filled, now() });
			} else if (op.rfind("event/", 0) != 0 && unsupported.empty()) {
				unsupported = op;
			}
			follow(p_node, "out");
		}
	};
	// After a flow ends, each custom event it sent reaches every event/receive for it, in the order sent; then each
	// delay is done, in the order set; until nothing is left.
	size_t delivered = 0;
	// After a flow ends, each custom event it sent reaches every event/receive for it, in the order sent, until none
	// is left.
	auto drain = [&]() {
		while (steps.size() < limit_at && delivered < sent.size()) {
			auto event = sent[delivered++];
			for (int n = 0; n < N; ++n) {
				if (b[n].op == "event/receive" && (size_t)config_number(n, "event", -1) == event.first) {
					fired[n] = event.second;
					run(n);
				}
			}
		}
	};
	// The clock moves to p_to. On the way, each delay due is done at its time, the earliest first (in the order set when
	// two are due together), and each 64 Hz tick runs the graph's event/onTick, as the resident runtime ticks
	// (vkr_native --ticks): tick k at k/64 s, timeSinceLastTick NaN on the first and 1/64 after. What each sends is
	// delivered before the next.
	bool ticking = false;
	for (int n = 0; n < N; ++n) {
		ticking = ticking || b[n].op == "event/onTick";
	}
	long tick = 0;
	auto advance = [&](double p_to, bool p_ticks) {
		for (;;) {
			limit_at = steps.size() + LIMIT;
			size_t next = delays.size();
			for (size_t k = 0; k < delays.size(); ++k) {
				if (next == delays.size() || delays[k].first < delays[next].first) {
					next = k;
				}
			}
			const bool delay = next < delays.size(), ticks = ticking && p_ticks;
			const double due = delay ? delays[next].first : 0, tick_at = tick / 64.0;
			if ((!delay || due > p_to) && (!ticks || tick_at > p_to)) {
				break;
			}
			if (delay && due <= p_to && (!ticks || due <= tick_at)) {
				clock = due;
				int d = delays[next].second;
				delays.erase(delays.begin() + next);
				follow(d, "done");
			} else {
				clock = tick_at;
				Value since_start, since_last;
				since_start.kind = since_last.kind = 1;
				since_start.v = tick_at;
				since_last.v = tick ? 1.0 / 64.0 : std::nan("");
				++tick;
				for (int n = 0; n < N; ++n) {
					if (b[n].op == "event/onTick") {
						fired[n] = { { "timeSinceStart", since_start }, { "timeSinceLastTick", since_last } };
						run(n);
					}
				}
			}
			drain();
		}
		clock = std::max(clock, p_to);
	};
	// Each event/onStart runs; then the selections (--select), each at its time, running the event/onSelect for its node;
	// then a second of ticks, and every delay still to come.
	for (int n = 0; n < N; ++n) {
		if (b[n].op == "event/onStart") {
			run(n);
		}
	}
	drain();
	// A selection reaches the selected node first, then each of its ancestors (KHR_node_selectability's propagation);
	// at each, its event/onSelect nodes run in the order of the graph, with the selected node as selectedNode.
	std::vector<int> parent;
	const JsonNode *gltf_nodes = document ? document->find("nodes") : nullptr;
	for (size_t i = 0; gltf_nodes && i < gltf_nodes->vals.size(); ++i) {
		parent.resize(std::max(parent.size(), i + 1), -1);
		const JsonNode *children = gltf_nodes->vals[i].find("children");
		for (size_t k = 0; children && k < children->vals.size(); ++k) {
			size_t child = (size_t)children->vals[k].num;
			parent.resize(std::max(parent.size(), child + 1), -1);
			parent[child] = (int)i;
		}
	}
	for (const auto &[selected, at_time] : selections) {
		advance(at_time, true);
		limit_at = steps.size() + LIMIT;
		Value selected_node;
		selected_node.kind = 6;
		selected_node.ref = "/nodes/" + std::to_string(selected);
		Value controller;
		for (int at = selected, hops = 0; at >= 0 && hops < 1000; at = at < (int)parent.size() ? parent[at] : -1, ++hops) {
			for (int n = 0; n < N; ++n) {
				if (b[n].op == "event/onSelect" && (int)config_number(n, "nodeIndex", -1) == at) {
					fired[n] = { { "selectedNode", selected_node }, { "controllerIndex", controller } };
					run(n);
					drain();
				}
			}
		}
	}
	// One more second of ticks after the last selection, then whatever delays are left.
	advance((selections.empty() ? 0 : selections.back().second) + 1, true);
	advance(1e300, false);
	if (!unsupported.empty()) {
		std::fprintf(stderr, "%s: the run does not model %s, so its log may be incomplete\n", p_title.c_str(), unsupported.c_str());
	}
	// The answers are the program's own output: the log must say exactly them.
	if (p_answers) {
		size_t want = p_answers->size();
		for (size_t k = 0; k < std::max(want, said.size()); ++k) {
			std::string expect = k < want ? std::string((*p_answers)[k].get_data()) : std::string("(nothing)");
			std::string got = k < said.size() ? said[k].text : std::string("(nothing)");
			if (expect != got) {
				r_why = "log line " + std::to_string(k + 1) + " is \"" + got + "\", the answers say \"" + expect + "\"";
				return false;
			}
		}
	}
	// A variable by its name when it has one, else by its index; a glTF property by its JSON pointer.
	auto variable_name = [&](size_t p_k) {
		if (p_k >= vars.size()) {
			return watched_pointers[p_k - vars.size()];
		}
		const JsonNode *name = variables->vals[p_k].find("name");
		std::string type = signature(variables->vals[p_k].find("type"));
		return (name && name->kind == JsonNode::N_STR ? name->text : "variable " + std::to_string(p_k)) + (type.empty() ? "" : " (" + type + ")");
	};
	double log_h = said.empty() ? 0 : 44 + said.size() * LOGROW;
	double vars_h = watch.empty() ? 0 : 44 + watch.size() * LOGROW;
	double panels_h = std::max(log_h, vars_h);
	// The debugging panels sit under the title; the graph starts below them.
	const double HEAD = 32, CFG = 20, ROW = 26, PAD = 10, GAPX = 120, GAPY = 30, LEFT = 50, TOP = PANELS_TOP + (panels_h > 0 ? panels_h + 24 : 8);
	for (kd::Node &n : b) {
		double pins = 0;
		for (size_t r = 0; r < std::max(n.in.size(), n.out.size()); ++r) {
			double l = r < n.in.size() ? kd::text_width(n.in[r].name + " " + n.in[r].note, 13) + kd::text_width(n.in[r].type, 11) + 26 : 0;
			double o = r < n.out.size() ? kd::text_width(n.out[r].name, 13) + kd::text_width(n.out[r].type, 11) + 26 : 0;
			pins = std::max(pins, l + o + 40);
		}
		double config = 0;
		for (const std::string &line : n.config) {
			config = std::max(config, kd::text_width(line, 13) + 30);
		}
		n.w = std::max({ 240.0, kd::text_width(n.op, 15) + 30, pins, config });
		n.h = HEAD + n.config.size() * CFG + std::max<size_t>(1, std::max(n.in.size(), n.out.size())) * ROW + PAD;
	}
	std::vector<double> col_w(highest + 1, 0), col_x(highest + 1, LEFT), col_y(highest + 1, TOP);
	for (const kd::Node &n : b) {
		col_w[n.rank] = std::max(col_w[n.rank], n.w);
	}
	double right = LEFT, bottom = TOP;
	for (int c = 0; c <= highest; ++c) {
		col_x[c] = right;
		right += col_w[c] + GAPX;
	}
	for (kd::Node &n : b) {
		n.x = col_x[n.rank];
		n.y = col_y[n.rank];
		col_y[n.rank] += n.h + GAPY;
		bottom = std::max(bottom, col_y[n.rank]);
		for (size_t r = 0; r < n.in.size(); ++r) {
			n.in[r].x = n.x;
			n.in[r].y = n.y + HEAD + n.config.size() * CFG + ROW * (r + 0.5);
		}
		for (size_t r = 0; r < n.out.size(); ++r) {
			n.out[r].x = n.x + n.w;
			n.out[r].y = n.y + HEAD + n.config.size() * CFG + ROW * (r + 0.5);
		}
	}
	{
		auto socket = [](const kd::Pin &p_pin) { return "\"name\":" + json_quote(p_pin.name) + ",\"type\":" + json_quote(p_pin.type); };
		auto end = [&](int p_node, const std::string &p_socket) { return "{\"node\":" + std::to_string(p_node) + ",\"socket\":" + json_quote(p_socket) + "}"; };
		std::string list = "{\"nodes\":[";
		for (size_t i = 0; i < b.size(); ++i) {
			const kd::Node &n = b[i];
			list += (i ? "," : "") + std::string("{\"op\":") + json_quote(n.op) + ",\"config\":[";
			for (size_t k = 0; k < n.config.size(); ++k) {
				list += (k ? "," : "") + json_quote(n.config[k]);
			}
			list += "],\"in\":[";
			for (size_t k = 0; k < n.in.size(); ++k) {
				list += (k ? "," : "") + std::string("{") + socket(n.in[k]) + ",\"value\":" + json_quote(n.in[k].note.empty() ? "" : n.in[k].note.substr(2)) + ",\"from\":[";
				bool first = true;
				for (const kd::Wire &w : wires) {
					if (w.to == (int)i && w.to_pin == k) {
						list += (first ? "" : ",") + end(w.from, b[w.from].out[w.from_pin].name);
						first = false;
					}
				}
				list += "]}";
			}
			list += "],\"out\":[";
			for (size_t k = 0; k < n.out.size(); ++k) {
				list += (k ? "," : "") + std::string("{") + socket(n.out[k]) + ",\"to\":[";
				bool first = true;
				for (const kd::Wire &w : wires) {
					if (w.from == (int)i && w.from_pin == k) {
						list += (first ? "" : ",") + end(w.to, b[w.to].in[w.to_pin].name);
						first = false;
					}
				}
				list += "]}";
			}
			list += "]}";
		}
		kd::listing = list + "]}";
	}
	lt::Composition c;
	c.width = std::max(960.0, right + 10);
	c.height = std::max(540.0, bottom + 30);
	c.frames = START + std::max<size_t>(1, steps.size()) * STEP + 60;
	// Wires, handles and badges are graphical objects: at least 3:1 against the canvas (WCAG 1.4.11).
	auto type_color = [](const kd::Pin &p) { return at_least(p.flow ? FLOW : signature_color(p.type), CANVAS, 3.0); };
	// The canvas: white with a dot every 20 px (dashed lines of round, zero-length dashes).
	std::string rows;
	for (double y = 20; y < c.height; y += 20) {
		rows += (rows.empty() ? "" : ",") + path({ { 0, y }, { c.width, y } }, false);
	}
	c.shapes("canvas", -1, 0, group(rect(c.width / 2, c.height / 2, c.width, c.height, 0) + "," + fill(CANVAS)));
	c.shapes("dots", -1, 0,
			group(rows + ",{\"ty\":\"st\",\"c\":" + fixed("[" + rgb(DOTS) + ",1]") + ",\"o\":" + fixed("100") + ",\"w\":" + fixed("1.6") +
					",\"lc\":2,\"lj\":2,\"d\":[{\"n\":\"d\",\"nm\":\"dash\",\"v\":" + fixed("0.01") + "},{\"n\":\"g\",\"nm\":\"gap\",\"v\":" +
					fixed("19.99") + "},{\"n\":\"o\",\"nm\":\"offset\",\"v\":" + fixed("0") + "}]}"));
	// The graph's kind as a banner in the canvas's lower right, under everything else, as Unreal Engine's Blueprint
	// editor marks its graphs.
	c.text_with("banner", c.width - 28, c.height - 26, fixed("100"), "KHR_interactivity", 60, BANNER, 1, 1);
	for (const kd::Wire &w : wires) {
		const kd::Pin &a = b[w.from].out[w.from_pin], &z = b[w.to].in[w.to_pin];
		std::string name = std::to_string(w.from) + "." + a.name + " -> " + std::to_string(w.to) + "." + z.name;
		double appear = 6 + b[w.from].rank * 4;
		c.shapes((w.flow ? "flow " : "value ") + name, appear, appear + 14, group(kd::bezier(a.x, a.y, z.x, z.y) + "," + stroke(type_color(a), 2, 2)));
	}
	for (int i = 0; i < N; ++i) {
		const kd::Node &n = b[i];
		double appear = 4 + n.rank * 4;
		std::string id = std::to_string(i);
		c.shapes("node " + id, appear, appear + 12,
				group(rect(n.x + n.w / 2, n.y + n.h / 2, n.w, n.h, 5) + "," + fill(CARD) + "," + stroke(CARD_EDGE, 1, 2)) + "," +
						group(rect(n.x + n.w / 2, n.y + HEAD / 2 + 0.5, n.w - 1, HEAD - 1, 4) + "," + fill(category_color(n.op))));
		std::string handles;
		auto handle = [&](const kd::Pin &p) {
			handles += (handles.empty() ? "" : ",") + group(kd::ellipse(p.x, p.y, 15) + "," + fill(0xffffff) + "," + stroke(0x404040, 0.6, 2)) + "," +
					group(kd::ellipse(p.x, p.y, 11) + "," + fill(type_color(p)));
		};
		for (const kd::Pin &p : n.in) {
			handle(p);
		}
		for (const kd::Pin &p : n.out) {
			handle(p);
		}
		c.text("op " + id, n.x + 10, n.y + 21, appear, n.op, 15, INK, 0, 1);
		for (size_t k = 0; k < n.config.size(); ++k) {
			c.text("config " + id + "." + std::to_string(k), n.x + 12, n.y + HEAD + 14 + k * CFG, appear, n.config[k], 13, MUTED, 0);
		}
		// A socket row: a colored type badge, then the name, read inward from the handle.
		auto badge = [&](const kd::Pin &p, bool p_left) {
			std::string label = p.type.empty() ? std::string("?") : p.type;
			for (char &ch : label) {
				ch = (char)std::toupper((unsigned char)ch);
			}
			double bw = kd::text_width(label, 11) + 12;
			double bx = p_left ? p.x + 12 : p.x - 12 - bw;
			c.shapes("badge " + id + "." + p.name, appear, appear + 12, group(rect(bx + bw / 2, p.y, bw, 17, 8) + "," + fill(type_color(p))));
			c.text("type " + id + "." + p.name, bx + bw / 2, p.y + 4, appear, label, 11, readable_on(type_color(p)), 2, 1);
			std::string name = p.name + (p.note.empty() ? "" : " " + p.note);
			c.text("socket " + id + "." + p.name, p_left ? bx + bw + 6 : bx - 6, p.y + 4, appear, name, 13, TEXT, p_left ? 0 : 1);
		};
		for (const kd::Pin &p : n.in) {
			badge(p, true);
		}
		for (const kd::Pin &p : n.out) {
			badge(p, false);
		}
	}
	// The run: each step outlines its node in green, and each flow taken draws itself along its wire.
	for (size_t k = 0; k < hops.size(); ++k) {
		const kd::Wire &w = wires[hops[k].wire];
		const kd::Pin &from = b[w.from].out[w.from_pin], &to = b[w.to].in[w.to_pin];
		double t = hops[k].t;
		c.shapes_with("run " + std::to_string(k), blink(t, t + STEP * 2),
				group(kd::bezier(from.x, from.y, to.x, to.y) + "," + trim(t, t + STEP) + "," + stroke(ACTIVE, 4, 2)));
	}
	for (size_t k = 0; k < steps.size(); ++k) {
		const kd::Node &n = b[steps[k].node];
		c.shapes_with("running " + std::to_string(k), blink(steps[k].t, steps[k].t + STEP),
				group(rect(n.x + n.w / 2, n.y + n.h / 2, n.w + 6, n.h + 6, 8) + "," + stroke(ACTIVE, 3, 2)));
	}
	// Debugging panels above the graph, which stays stateless: Variables (each variable's value, changing as the run
	// writes it) on the left, and the Log (each debug node's filled-in message, as it is written) on the right.
	double panel_top = PANELS_TOP;
	double vars_w = 0;
	for (size_t k = 0; k < watch.size(); ++k) {
		for (const auto &v : watch[k]) {
			vars_w = std::max(vars_w, kd::text_width(variable_name(k) + "  " + v.second, 14) * 1.1 + 40);
		}
	}
	vars_w = watch.empty() ? 0 : std::max(260.0, vars_w);
	double log_x = said.empty() ? 30 : (watch.empty() ? 30 : 30 + vars_w + 20);
	if (!watch.empty()) {
		double w = said.empty() ? c.width - 60 : vars_w;
		c.shapes("variables", 2, 14, group(rect(30 + w / 2, panel_top + panels_h / 2, w, panels_h, 6) + "," + fill(LOG_PANEL)));
		c.text("variables title", 44, panel_top + 24, 2, "Variables", 14, LOG_DIM, 0, 1);
		for (size_t k = 0; k < watch.size(); ++k) {
			double y = panel_top + 46 + k * LOGROW;
			c.text("variable " + std::to_string(k), 44, y, 2, variable_name(k), 14, LOG_DIM, 0, 2);
			c.text_keys("value " + std::to_string(k), 44 + kd::text_width(variable_name(k), 14) * 1.1 + 16, y, 2, watch[k], 14, LOG_TEXT, 0, 2);
		}
	}
	if (!said.empty()) {
		double w = c.width - 30 - log_x;
		c.shapes("log", 2, 14, group(rect(log_x + w / 2, panel_top + panels_h / 2, w, panels_h, 6) + "," + fill(LOG_PANEL)));
		c.text("log title", log_x + 14, panel_top + 24, 2, "Log", 14, LOG_DIM, 0, 1);
		for (size_t k = 0; k < said.size(); ++k) {
			double t = said[k].t;
			c.text_with("log " + std::to_string(k), log_x + 14, panel_top + 46 + k * LOGROW, ramp(t, t + 6), said[k].text, 14, LOG_TEXT, 0, 2);
		}
	}
	c.text("title", 30, 44, 0, p_title, 22, INK, 0, 1);
	// The text alternative: the counts, how many steps the run takes, and what the log says.
	std::string description = p_title + ": a KHR_interactivity graph of " + std::to_string(N) + " nodes, " +
			std::to_string(std::count_if(wires.begin(), wires.end(), [](const kd::Wire &w) { return w.flow; })) + " flows and " +
			std::to_string(std::count_if(wires.begin(), wires.end(), [](const kd::Wire &w) { return !w.flow; })) + " value wires.";
	if (!steps.empty()) {
		description += " On start it runs " + std::to_string(steps.size()) + " steps.";
	}
	if (!watch.empty()) {
		description += " Its variables end as";
		for (size_t k = 0; k < watch.size(); ++k) {
			description += (k ? ", " : " ") + variable_name(k) + " = " + watch[k].back().second;
		}
		description += ".";
	}
	if (!said.empty()) {
		description += " The log says:";
		for (size_t k = 0; k < said.size(); ++k) {
			description += (k ? "; " : " ") + said[k].text;
		}
		description += ".";
	}
	lt::out = c.json(p_title, description);
	return true;
}

// The graph to draw: KHR_interactivity's own default graph (its `graph` property). A graph may use operations from
// other Khronos extensions (KHR_node_selectability's event/onSelect); one that uses a vendor extension's operations is
// not portable, and is refused: bake the program for its plain graph.
static const JsonNode *program_graph(const JsonNode &p_root, std::string &r_why) {
	const JsonNode *ext = p_root.find("extensions");
	const JsonNode *khri = ext ? ext->find("KHR_interactivity") : nullptr;
	const JsonNode *graphs = khri ? khri->find("graphs") : nullptr;
	if (!graphs || graphs->kind != JsonNode::N_ARRAY || graphs->vals.empty()) {
		r_why = "no KHR_interactivity graph";
		return nullptr;
	}
	const JsonNode *index = khri->find("graph");
	size_t i = index && index->kind == JsonNode::N_NUM ? (size_t)index->num : 0;
	if (i >= graphs->vals.size()) {
		r_why = "KHR_interactivity names a graph it does not have";
		return nullptr;
	}
	const JsonNode *decls = graphs->vals[i].find("declarations");
	for (size_t d = 0; decls && d < decls->vals.size(); ++d) {
		const JsonNode *extension = decls->vals[d].find("extension");
		if (extension && extension->kind == JsonNode::N_STR && extension->text.rfind("KHR_", 0) != 0) {
			const JsonNode *op = decls->vals[d].find("op");
			r_why = "not plain KHR_interactivity: " + (op ? op->text : std::string("an operation")) + " is from " + extension->text;
			return nullptr;
		}
	}
	return &graphs->vals[i];
}

// A run's output, as vsrel_to_json --bake reads it: one answer per line, "--" between answers.
static bool read_answers(const std::string &p_path, LocalVector<String> &r_answers) {
	FILE *f = std::fopen(p_path.c_str(), "rb");
	if (!f) {
		return false;
	}
	std::string line;
	for (int ch = std::fgetc(f); ch != EOF; ch = std::fgetc(f)) {
		if (ch != '\n') {
			line += (char)ch;
			continue;
		}
		if (line != "--") {
			r_answers.push_back(String(line.c_str()));
		}
		line.clear();
	}
	std::fclose(f);
	return true;
}

static bool read_text(const std::string &p_path, std::string &r_text) {
	FILE *f = std::fopen(p_path.c_str(), "rb");
	if (!f) {
		return false;
	}
	char buf[4096];
	size_t n;
	while ((n = std::fread(buf, 1, sizeof(buf), f)) > 0) {
		r_text.append(buf, n);
	}
	std::fclose(f);
	return true;
}

static bool use_model(const std::string &p_path) {
	std::string text;
	if (!read_text(p_path, text)) {
		std::fprintf(stderr, "vsrel_diagrams: cannot read %s\n", p_path.c_str());
		return false;
	}
	model_document = json_parse(text);
	has_model = true;
	return true;
}

static bool render_file(const std::string &in, const std::string &out, const LocalVector<String> *p_baked) {
	FILE *f = std::fopen(in.c_str(), "rb");
	if (!f) {
		std::fprintf(stderr, "cannot open %s\n", in.c_str());
		return false;
	}
	std::vector<char> buf(4096);
	std::string src;
	size_t n;
	while ((n = std::fread(buf.data(), 1, buf.size(), f)) > 0) {
		src.append(buf.data(), n);
	}
	std::fclose(f);
	JsonNode root;
	if (in.size() > 5 && in.substr(in.size() - 5) == ".gltf") {
		root = json_parse(src);
	} else {
		String srcc(src.c_str());
		String outc;
		VkrErrorText e;
		if (!vsrel_to_json(srcc, outc, e, p_baked)) {
			std::fprintf(stderr, "%s: %s\n", in.c_str(), e.text);
			return false;
		}
		root = json_parse(std::string(outc.get_data()));
	}
	std::string why;
	const JsonNode *graph = program_graph(root, why);
	if (!graph) {
		std::fprintf(stderr, "%s: %s%s\n", in.c_str(), why.c_str(),
				p_baked ? "" : " (bake it with --bake <answers> for the portable KHR_interactivity graph)");
		return false;
	}
	if (!render_graph(*graph, has_model ? &model_document : &root, std::filesystem::path(in).filename().string(), p_baked, why)) {
		std::fprintf(stderr, "%s: %s\n", in.c_str(), why.c_str());
		return false;
	}
	if (lt::out.empty()) {
		std::fprintf(stderr, "%s: the graph has no nodes array\n", in.c_str());
		return false;
	}
	FILE *o = std::fopen(out.c_str(), "wb");
	if (!o) {
		std::fprintf(stderr, "cannot write %s\n", out.c_str());
		return false;
	}
	std::fwrite(lt::out.data(), 1, lt::out.size(), o);
	std::fclose(o);
	std::string listing_path = (std::filesystem::path(out).parent_path() / std::filesystem::path(out).stem()).string() + ".nodes.json";
	if (FILE *l = std::fopen(listing_path.c_str(), "wb")) {
		std::fwrite(kd::listing.data(), 1, kd::listing.size(), l);
		std::fclose(l);
	}
	std::fprintf(stderr, "wrote %s (%zu bytes)\n", out.c_str(), lt::out.size());
	return true;
}

int main(int argc, char **argv) {
	const char *usage = "usage: vsrel_diagrams [--fonts <dir>] [--model <in.gltf>] [--select n[@seconds],...] [--bake <answers.txt>] <in.vsrel|in.gltf> [out.lot] | vsrel_diagrams --all\n";
	std::string font_dir = "tools/fonts";
	if (argc >= 3 && std::string_view(argv[1]) == "--fonts") {
		font_dir = argv[2];
		argv += 2;
		argc -= 2;
	}
	const char *font_files[3] = { "Inter-Regular.ttf", "Inter-Bold.ttf", "AdwaitaMono-Regular.ttf" };
	for (int k = 0; k < 3; ++k) {
		read_text(font_dir + "/" + font_files[k], lt::fonts[k]);
	}
	if (argc >= 2 && std::string_view(argv[1]) == "--all") {
		// Each example is drawn as its portable graph, baked from its examples/<name>.expected answers.
		std::string dir = "diagrams/";
		std::filesystem::create_directories(dir);
		bool ok = true;
		for (const auto &entry : std::filesystem::directory_iterator("examples")) {
			std::string nm = entry.path().filename().string();
			if (nm.size() <= 6 || nm.substr(nm.size() - 6) != ".vsrel") {
				continue;
			}
			std::string stem = nm.substr(0, nm.size() - 6);
			LocalVector<String> answers;
			bool baked = read_answers("examples/" + stem + ".expected", answers);
			ok &= render_file(entry.path().string(), dir + stem + ".lot", baked ? &answers : nullptr);
		}
		// Each vsrel program in models/<name>/ is drawn with that folder's glTF model as its document.
		if (std::filesystem::is_directory("models")) {
			for (const auto &folder : std::filesystem::directory_iterator("models")) {
				std::string model, program;
				for (const auto &entry : std::filesystem::directory_iterator(folder.path())) {
					if (entry.path().extension() == ".gltf") {
						model = entry.path().string();
					} else if (entry.path().extension() == ".vsrel") {
						program = entry.path().string();
					}
				}
				if (!program.empty()) {
					has_model = !model.empty() && use_model(model);
					ok &= render_file(program, dir + std::filesystem::path(program).stem().string() + ".lot", nullptr);
					has_model = false;
				}
			}
		}
		return ok ? 0 : 1;
	}
	LocalVector<String> answers;
	bool baked = false;
	int a = 1;
	if (argc >= 3 && std::string_view(argv[1]) == "--model") {
		if (!use_model(argv[2])) {
			return 2;
		}
		argv += 2;
		argc -= 2;
	}
	if (argc >= 3 && std::string_view(argv[1]) == "--select") {
		// n or n@seconds: a node index, and when it is selected (by default one second after the one before).
		double previous = 0;
		for (const char *at = argv[2]; *at;) {
			char *end;
			int node = (int)std::strtol(at, &end, 10);
			double when = previous + 1;
			if (end != at && *end == '@') {
				char *time_end;
				when = std::strtod(end + 1, &time_end);
				end = time_end;
			}
			if (end == at || (*end && *end != ',')) {
				std::fprintf(stderr, "vsrel_diagrams: --select takes node indices, each with an optional @seconds: 5,6@1.05,19\n");
				return 2;
			}
			selections.push_back({ node, when });
			previous = when;
			at = *end == ',' ? end + 1 : end;
		}
		argv += 2;
		argc -= 2;
	}
	if (argc >= 3 && std::string_view(argv[1]) == "--bake") {
		if (!read_answers(argv[2], answers)) {
			std::fprintf(stderr, "vsrel_diagrams: cannot read %s\n", argv[2]);
			return 2;
		}
		baked = true;
		a = 3;
	}
	if (argc - a < 1 || argc - a > 2) {
		std::fprintf(stderr, "%s", usage);
		return 2;
	}
	std::string in = argv[a];
	std::string out = argc - a == 2 ? argv[a + 1] : (std::filesystem::path(in).parent_path() / std::filesystem::path(in).stem()).string() + ".lot";
	return render_file(in, out, baked ? &answers : nullptr) ? 0 : 1;
}

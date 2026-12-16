// SPDX-License-Identifier: Apache-2.0
// vkr_core.h - the few containers the compiler and the reader need, with the names and behaviour of the Godot
// engine's (LocalVector, String, RBMap, Pair, KeyValue, itos, memnew), so the code moves into the engine's sandbox
// module unchanged and uses the engine's own there. No STL: the C library and <initializer_list> only.
//
// Errors cost what C++ exceptions cost, without exceptions (the engine builds with -fno-exceptions): nothing on the
// success path but one setjmp at the public entry point (VKR_TRY), and on failure vkr_fail() jumps straight back
// there. Every container allocates from a bump arena, so the jump unwinds nothing and leaks nothing; the entry
// point copies its result out and resets the arena.
#pragma once

#include <csetjmp>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <initializer_list>
#include <new>

#define memnew(m_class) new m_class

// ---- the arena every container allocates from ----
struct VkrArenaBlock {
	VkrArenaBlock *next;
	size_t used, size;
	alignas(16) char bytes[1];
};
inline VkrArenaBlock *&vkr_arena_head() {
	static VkrArenaBlock *head = nullptr;
	return head;
}
inline void *vkr_alloc(size_t p_bytes) {
	p_bytes = (p_bytes + 15) & ~(size_t)15;
	VkrArenaBlock *b = vkr_arena_head();
	if (!b || b->used + p_bytes > b->size) {
		size_t size = p_bytes > ((size_t)1 << 20) ? p_bytes : ((size_t)1 << 20);
		VkrArenaBlock *n = static_cast<VkrArenaBlock *>(malloc(sizeof(VkrArenaBlock) + size));
		if (!n) {
			fprintf(stderr, "vkr: out of memory\n");
			abort();
		}
		n->next = b;
		n->used = 0;
		n->size = size;
		vkr_arena_head() = b = n;
	}
	void *p = b->bytes + b->used;
	b->used += p_bytes;
	return p;
}
// Frees everything allocated since the arena was last reset; call it once a result has been copied out.
inline void vkr_arena_reset() {
	for (VkrArenaBlock *b = vkr_arena_head(); b;) {
		VkrArenaBlock *next = b->next;
		free(b);
		b = next;
	}
	vkr_arena_head() = nullptr;
}

// ---- errors ----
struct VkrError {
	jmp_buf jump;
	bool active = false;
	char message[1024] = {};
};
inline VkrError &vkr_error() {
	static VkrError error;
	return error;
}
// Ends the current compile with p_message: back to its VKR_TRY, or, outside one, the tool exits.
[[noreturn]] inline void vkr_fail(const char *p_message) {
	VkrError &e = vkr_error();
	if (e.active) {
		snprintf(e.message, sizeof e.message, "%s", p_message);
		e.active = false;
		longjmp(e.jump, 1);
	}
	fprintf(stderr, "%s\n", p_message);
	exit(1);
}
struct VkrErrorText {
	char text[1024] = {};
};
// In a function returning bool: `VKR_TRY(r_error);` (r_error a VkrErrorText) before the work. A vkr_fail() under it returns false from that
// function with the message in r_error (a char buffer), as a caught exception would.
#define VKR_TRY(r_error) \
	if (setjmp(vkr_error().jump) != 0) { \
		snprintf(r_error.text, sizeof(r_error.text), "%s", vkr_error().message); \
		return false; \
	} \
	vkr_error().active = true
#define VKR_END_TRY() vkr_error().active = false

template <typename T>
class LocalVector {
	T *data = nullptr;
	uint32_t count = 0;
	uint32_t capacity = 0;

public:
	void reserve(uint32_t p_size) {
		if (p_size <= capacity) {
			return;
		}
		uint32_t c = capacity ? capacity : 4;
		while (c < p_size) {
			c *= 2;
		}
		T *d = static_cast<T *>(vkr_alloc(sizeof(T) * c));
		for (uint32_t i = 0; i < count; i++) {
			new (&d[i]) T(static_cast<T &&>(data[i]));
			data[i].~T();
		}
		data = d; // the old block stays in the arena until it is reset
		capacity = c;
	}
	void push_back(const T &p_value) {
		T copy(p_value); // p_value may live in this vector
		reserve(count + 1);
		new (&data[count++]) T(static_cast<T &&>(copy));
	}
	void append_array(const LocalVector<T> &p_other) {
		LocalVector<T> copy(p_other);
		for (uint32_t i = 0; i < copy.count; i++) {
			push_back(copy.data[i]);
		}
	}
	void append_array(std::initializer_list<T> p_list) {
		for (const T &v : p_list) {
			push_back(v);
		}
	}
	void resize(uint32_t p_size) {
		reserve(p_size);
		while (count > p_size) {
			data[--count].~T();
		}
		while (count < p_size) {
			new (&data[count++]) T();
		}
	}
	void clear() { resize(0); }
	void pop_back() { resize(count - 1); }
	uint32_t size() const { return count; }
	bool is_empty() const { return count == 0; }
	T &operator[](uint32_t p_index) {
		if (p_index >= count) {
			vkr_fail("LocalVector: index out of range");
		}
		return data[p_index];
	}
	const T &operator[](uint32_t p_index) const {
		if (p_index >= count) {
			vkr_fail("LocalVector: index out of range");
		}
		return data[p_index];
	}
	T &back() { return (*this)[count - 1]; }
	const T &back() const { return (*this)[count - 1]; }
	T *ptr() { return data; }
	const T *ptr() const { return data; }
	T *begin() { return data; }
	T *end() { return data + count; }
	const T *begin() const { return data; }
	const T *end() const { return data + count; }
	// Insertion sort: the vectors sorted here are a node's few socket ids.
	void sort() {
		for (uint32_t i = 1; i < count; i++) {
			for (uint32_t j = i; j > 0 && data[j] < data[j - 1]; j--) {
				T t(static_cast<T &&>(data[j]));
				data[j] = static_cast<T &&>(data[j - 1]);
				data[j - 1] = static_cast<T &&>(t);
			}
		}
	}
	LocalVector() {}
	LocalVector(std::initializer_list<T> p_list) { append_array(p_list); }
	LocalVector(const LocalVector &p_from) {
		reserve(p_from.count);
		for (uint32_t i = 0; i < p_from.count; i++) {
			new (&data[count++]) T(p_from.data[i]);
		}
	}
	LocalVector(LocalVector &&p_from) :
			data(p_from.data), count(p_from.count), capacity(p_from.capacity) {
		p_from.data = nullptr;
		p_from.count = p_from.capacity = 0;
	}
	LocalVector &operator=(const LocalVector &p_from) {
		if (this != &p_from) {
			LocalVector copy(p_from);
			*this = static_cast<LocalVector &&>(copy);
		}
		return *this;
	}
	LocalVector &operator=(LocalVector &&p_from) {
		if (this != &p_from) {
			clear();
			data = p_from.data;
			count = p_from.count;
			capacity = p_from.capacity;
			p_from.data = nullptr;
			p_from.count = p_from.capacity = 0;
		}
		return *this;
	}
	~LocalVector() { clear(); }
};

// A byte string (the engine's String holds UTF-32; the text here is UTF-8 and compared byte by byte).
class String {
	LocalVector<char> chars; // always ends with '\0'

public:
	String() { chars.push_back('\0'); }
	String(const char *p_text) {
		for (const char *c = p_text; *c; c++) {
			chars.push_back(*c);
		}
		chars.push_back('\0');
	}
	String(const char *p_text, int p_length) {
		for (int i = 0; i < p_length; i++) {
			chars.push_back(p_text[i]);
		}
		chars.push_back('\0');
	}
	static String chr(char p_char) { return String(&p_char, 1); }
	// Whether p_what occurs at p_at (the reader's lookahead).
	bool matches_at(int p_at, const char *p_what) const { return p_at <= length() && strncmp(get_data() + p_at, p_what, strlen(p_what)) == 0; }
	int length() const { return (int)chars.size() - 1; }
	bool is_empty() const { return length() == 0; }
	const char *get_data() const { return chars.ptr(); }
	char operator[](int p_index) const { return chars[(uint32_t)p_index]; }
	String &operator+=(const String &p_other) {
		chars.pop_back();
		for (int i = 0; i < p_other.length(); i++) {
			chars.push_back(p_other[i]);
		}
		chars.push_back('\0');
		return *this;
	}
	String &operator+=(char p_char) { return *this += chr(p_char); }
	String operator+(char p_char) const { return *this + chr(p_char); }
	String operator+(const String &p_other) const {
		String s(*this);
		s += p_other;
		return s;
	}
	bool operator==(const String &p_other) const { return strcmp(get_data(), p_other.get_data()) == 0; }
	bool operator!=(const String &p_other) const { return !(*this == p_other); }
	bool operator<(const String &p_other) const { return strcmp(get_data(), p_other.get_data()) < 0; }
	String substr(int p_from, int p_chars = -1) const {
		if (p_chars < 0 || p_from + p_chars > length()) {
			p_chars = length() - p_from;
		}
		return String(get_data() + p_from, p_chars);
	}
	int find(const String &p_what, int p_from = 0) const {
		const char *hit = strstr(get_data() + p_from, p_what.get_data());
		return hit ? (int)(hit - get_data()) : -1;
	}
	int find_char(char p_char, int p_from = 0) const {
		for (int i = p_from; i < length(); i++) {
			if ((*this)[i] == p_char) {
				return i;
			}
		}
		return -1;
	}
	bool begins_with(const String &p_prefix) const { return strncmp(get_data(), p_prefix.get_data(), p_prefix.length()) == 0; }
	bool contains(const String &p_what) const { return find(p_what) >= 0; }
	int64_t to_int() const { return strtoll(get_data(), nullptr, 10); }
	double to_float() const { return strtod(get_data(), nullptr); }
};
inline String operator+(const char *p_left, const String &p_right) {
	return String(p_left) + p_right;
}
inline String itos(int64_t p_value) {
	char buffer[32];
	snprintf(buffer, sizeof buffer, "%lld", (long long)p_value);
	return String(buffer);
}

template <typename A, typename B>
struct Pair {
	A first;
	B second;
};
template <typename K, typename V>
struct KeyValue {
	K key;
	V value;
};

// A map kept sorted by key, so iteration is in key order as with the engine's RBMap.
template <typename K, typename V>
class RBMap {
	LocalVector<KeyValue<K, V>> entries;
	uint32_t lower(const K &p_key) const {
		uint32_t lo = 0, hi = entries.size();
		while (lo < hi) {
			uint32_t mid = (lo + hi) / 2;
			if (entries[mid].key < p_key) {
				lo = mid + 1;
			} else {
				hi = mid;
			}
		}
		return lo;
	}

public:
	bool has(const K &p_key) const {
		uint32_t i = lower(p_key);
		return i < entries.size() && !(p_key < entries[i].key);
	}
	V *getptr(const K &p_key) {
		uint32_t i = lower(p_key);
		return (i < entries.size() && !(p_key < entries[i].key)) ? &entries[i].value : nullptr;
	}
	const V *getptr(const K &p_key) const {
		uint32_t i = lower(p_key);
		return (i < entries.size() && !(p_key < entries[i].key)) ? &entries[i].value : nullptr;
	}
	V &operator[](const K &p_key) {
		uint32_t i = lower(p_key);
		if (i < entries.size() && !(p_key < entries[i].key)) {
			return entries[i].value;
		}
		entries.push_back(KeyValue<K, V>{ p_key, V() });
		for (uint32_t j = entries.size() - 1; j > i; j--) {
			KeyValue<K, V> t = entries[j];
			entries[j] = entries[j - 1];
			entries[j - 1] = t;
		}
		return entries[i].value;
	}
	void clear() { entries.clear(); }
	bool is_empty() const { return entries.is_empty(); }
	uint32_t size() const { return entries.size(); }
	const KeyValue<K, V> *begin() const { return entries.begin(); }
	const KeyValue<K, V> *end() const { return entries.end(); }
	KeyValue<K, V> *begin() { return entries.begin(); }
	KeyValue<K, V> *end() { return entries.end(); }
};

inline bool read_file(const char *p_path, LocalVector<char> &r_bytes) {
	FILE *f = fopen(p_path, "rb");
	if (!f) {
		return false;
	}
	char buffer[65536];
	size_t n;
	while ((n = fread(buffer, 1, sizeof buffer, f)) > 0) {
		for (size_t i = 0; i < n; i++) {
			r_bytes.push_back(buffer[i]);
		}
	}
	fclose(f);
	return true;
}
inline bool write_file(const char *p_path, const char *p_bytes, size_t p_count) {
	FILE *f = fopen(p_path, "wb");
	if (!f) {
		return false;
	}
	const bool ok = fwrite(p_bytes, 1, p_count, f) == p_count;
	fclose(f);
	return ok;
}

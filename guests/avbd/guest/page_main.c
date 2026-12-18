// The page's entry points around Cube/Page.lean: start the Lean runtime once, then one tick per call. The frame
// stays owned here until the next call, so JavaScript reads it straight out of the wasm heap.
#include <lean/lean.h>
#include <stdio.h>
#include <string.h>
void lean_initialize_runtime_module(void);
void lean_io_mark_end_initialization(void);
lean_object *initialize_Cube_Page(uint8_t builtin);
lean_object *cube_page_tick(lean_obj_arg input); // Lean 4.34 passes no IO world token
static lean_object *frame;

int page_init(void) {
	lean_initialize_runtime_module();
	lean_set_panic_messages(false);
	lean_object *r = initialize_Cube_Page(1);
	if (lean_io_result_is_error(r)) return 1;
	lean_dec_ref(r);
	lean_io_mark_end_initialization();
	return 0;
}

// Returns the frame's address; its length goes to *size.
const uint8_t *page_tick(const uint8_t *ops, size_t length, size_t *size) {
	lean_object *input = lean_alloc_sarray(1, length, length);
	memcpy(lean_sarray_cptr(input), ops, length);
	lean_object *r = cube_page_tick(input);
	if (frame) lean_dec(frame);
	frame = NULL;
	*size = 0;
	if (!lean_io_result_is_ok(r)) return NULL;
	frame = lean_io_result_get_value(r);
	lean_inc(frame);
	lean_dec(r);
	*size = lean_sarray_size(frame);
	return lean_sarray_cptr(frame);
}

#ifdef PAGE_SELFTEST
// 300 ticks with no ops; prints the last frame's FNV-1a hash, which native and wasm must agree on.
int main(void) {
	if (page_init()) return 1;
	size_t size = 0;
	const uint8_t *f = NULL;
	for (int t = 0; t < 300; t++) f = page_tick(NULL, 0, &size);
	uint64_t h = 1469598103934665603ull;
	for (size_t i = 0; i < size; i++) h = (h ^ f[i]) * 1099511628211ull;
	printf("frame %zu bytes hash %llu\n", size, (unsigned long long)h);
	return 0;
}
#endif

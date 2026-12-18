// The wasm build has no libuv: Lean's runtime names uv_strerror only to word an IO error it then raises.
const char *uv_strerror(int error) { (void)error; return "libuv is not part of the wasm build"; }

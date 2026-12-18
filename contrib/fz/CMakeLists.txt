# Spike 5014 (in-sim) — build only the fz WebTransport/QUIC + session-CA libraries, for linking into
# fdbserver's HidamaWt workload. Upstream fz's zone/asset layer (its SQLite journal + casync) is NOT
# vendored here: it is ported to hidama's spec/Hidama/Zone.lean, where the cross-zone hand-over is one
# strict-serializable commit and the SQLite journal becomes relational-logic programming in
# FoundationDB (the ETNF relations are the log, not SQLite). fz's session CA and QUIC now run on FoundationDB's
# own OpenSSL; cert validity is still verified deterministically under the Flow simulator -- the handshake's
# verifier is pinned to a fixed logical clock (fz_set_fixed_time -> X509_VERIFY_PARAM_set_time), not the wall
# clock. mbedTLS is still built here for netphysd's metrics TLS client until it too moves to OpenSSL.
# fz's CMake stands alone: a project may add this directory without the fork's root CMakeLists, and the
# root is what otherwise finds OpenSSL for everyone. Define the imported target here, so both work.
if(NOT TARGET OpenSSL::SSL)
  find_package( OpenSSL REQUIRED )
endif()

include(${CMAKE_CURRENT_LIST_DIR}/cmake/fz_mbedtls.cmake)

add_library(fz_ca STATIC src/ca/fz_ca.cpp src/ca/fz_entropy.cpp src/ca/fz_simtime.cpp)
target_include_directories(fz_ca PUBLIC src/ca)
target_link_libraries(fz_ca PUBLIC fz_mbedtls OpenSSL::SSL)
# mbedTLS's entropy poll calls back into fz_entropy.cpp, so the two archives link as a cycle.
target_link_libraries(fz_mbedtls PUBLIC fz_ca)

include(${CMAKE_CURRENT_LIST_DIR}/cmake/fz_picoquic.cmake)
add_library(fz_quic STATIC src/transport/fz_quic.cpp)
target_include_directories(fz_quic PUBLIC src/transport)
target_link_libraries(fz_quic PUBLIC fz_picoquic fz_ca OpenSSL::SSL)

# --- casync content-addressed asset store (spike 5014) -------------------------------------------
# Off by default on the 8.0 base: it needs cmake/CompileZstd.cmake, which 8.0 dropped (zstd handling
# restructured). casync is unused by the HidamaWt/FlowRVStore BUGGIFY workloads; re-home its zstd onto
# the 8.0 path before enabling. The ChunkStore is re-homed onto FoundationDB (src/casync/casync_fdb.h);
# SHA-512/256 is FDB's OpenSSL (EVP), compression the fork's bundled zstd.
if(FZ_BUILD_CASYNC)
  if(NOT TARGET libzstd_static)
    include(${CMAKE_SOURCE_DIR}/cmake/CompileZstd.cmake)
    compile_zstd()
  endif()
  add_library(fz_casync STATIC src/casync/casync.cpp)
  target_include_directories(fz_casync PUBLIC src/casync src/transport ${ZSTD_LIB_INCLUDE_DIR})
  target_link_libraries(fz_casync PUBLIC libzstd_static OpenSSL::SSL)
endif()

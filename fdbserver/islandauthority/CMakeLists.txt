fdb_find_sources(FDBSERVER_ISLANDAUTHORITY_SRCS)

add_flow_target(STATIC_LIBRARY NAME fdbserver_islandauthority SRCS ${FDBSERVER_ISLANDAUTHORITY_SRCS})
add_fdbserver_link_test(fdbserver_islandauthoritylinktest
  fdbserver_islandauthority
  fdbserver_core)
# No add_fdbserver_unit_test: this library has no TEST_CASE yet, so there is no suite to register.

# The netphys lease/keys templates and the seam-A Flow adapter (fdbserver/workloads/NetphysFlowTxn.h) are
# header-only and resolve through the common source-root includes, so this role links only fdbserver_core
# (for openDBOnServer/traceRole/waitFailureServer/Role and, transitively, fdbclient) and does NOT link the
# netphys library — it never reaches NetphysCore.h or the fz_quic edge at Level 1.
configure_fdbserver_common_includes(fdbserver_islandauthority)
target_include_directories(fdbserver_islandauthority
  PUBLIC
    ${CMAKE_CURRENT_SOURCE_DIR}/include
  PRIVATE
    ${CMAKE_SOURCE_DIR})                 # so #include "fdbserver/netphys/*.h" and "fdbserver/workloads/*.h" resolve
target_link_libraries(fdbserver_islandauthority PRIVATE fdbserver_core)

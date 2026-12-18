# tidepool-fire: Tidepool (the MMO server challenge's reference game) as a FoundationDB layer, built apart from the
# fork against .#fdb-runtime, the way the fdb-runtime probe is: find_package(FdbRuntime CONFIG) and fdb::client.
cmake_minimum_required(VERSION 3.24)
project(tidepool_fire LANGUAGES C CXX)

find_package(FdbRuntime CONFIG REQUIRED)

add_executable(tidepool_server
  server/tidepool_server.cpp
  server/world.cpp
  udp/udp.cpp
  tidecore/core.cpp
  tidepool/tidepool.cpp
  ../fdb/fdb_layer_fdb.cpp
  ../morton/morton2d_gen.c
  ../morton/row_gen.c
  ../morton/scan_run_gen.c)
target_compile_features(tidepool_server PRIVATE cxx_std_20)
target_compile_options(tidepool_server PRIVATE $<$<COMPILE_LANGUAGE:CXX>:-O2 -mavx2>)
target_link_libraries(tidepool_server PRIVATE fdb::client)
install(TARGETS tidepool_server RUNTIME DESTINATION bin)
install(DIRECTORY web data DESTINATION share/tidepool-fire)
install(FILES terrain.txt DESTINATION share/tidepool-fire)

# The browser's line: WebSocket in, UDP out. The authority is a UDP server whose rows are in FoundationDB
# and a browser cannot speak UDP, so this terminates WebSocket on one TCP port through Flow's own listener
# and connections, and forwards the frame stream to the authority's first port untouched.
add_executable(ws_bridge web/ws_bridge.cpp)
target_compile_features(ws_bridge PRIVATE cxx_std_20)
target_compile_options(ws_bridge PRIVATE -O2)
target_link_libraries(ws_bridge PRIVATE fdb::client)
install(TARGETS ws_bridge RUNTIME DESTINATION bin)

# RZ.0 gate: the canonical fabric codec (fabric.hpp) round-tripped against the golden vectors
# and the Hlc.lean guards, with planted controls. Links fdb::client only for the Tuple layer.
add_executable(fabric_test server/fabric_test.cpp)
target_compile_features(fabric_test PRIVATE cxx_std_20)
target_compile_options(fabric_test PRIVATE -O2)
target_link_libraries(fabric_test PRIVATE fdb::client)
install(TARGETS fabric_test RUNTIME DESTINATION bin)

# RZ.3 gate: the Player sim-row codec (sim_row.hpp) round-tripped bit-identically, with planted controls.
# sim_row.hpp includes world.hpp for the Player/Cast types, so it links fdb::client like the server.
add_executable(sim_row_test server/sim_row_test.cpp)
target_compile_features(sim_row_test PRIVATE cxx_std_20)
target_compile_options(sim_row_test PRIVATE -O2)
target_link_libraries(sim_row_test PRIVATE fdb::client)
install(TARGETS sim_row_test RUNTIME DESTINATION bin)

# tide_mako: the tidepool-fabric load client (single shard), for the capacity checkpoint. Writes the
# canonical ent rows from fabric.hpp and reports client-measured commit-latency percentiles.
add_executable(tide_mako tool/tide_mako.cpp)
target_compile_features(tide_mako PRIVATE cxx_std_20)
target_compile_options(tide_mako PRIVATE $<$<COMPILE_LANGUAGE:CXX>:-O2 -mavx2>)
target_link_libraries(tide_mako PRIVATE fdb::client)
install(TARGETS tide_mako RUNTIME DESTINATION bin)

# The local referee: bots over the real UDP transport, checking the core's pass marks.
add_executable(tidepool_bot bot/tidepool_bot.cpp tidecore/core.cpp)
target_compile_features(tidepool_bot PRIVATE cxx_std_20)
target_compile_options(tidepool_bot PRIVATE -O2)
target_link_libraries(tidepool_bot PRIVATE fdb::client)
install(TARGETS tidepool_bot RUNTIME DESTINATION bin)

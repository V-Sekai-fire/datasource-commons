# hidama-netphysd: the netphysd server, its tools and its simulation workloads, over the five vendored
# hidama repositories. netphysd and the FDB tools link a prebuilt libfdb_c (NETPHYS_LIBFDB_C_PREFIX); the
# simulation workloads in workloads/ are not built here.
cmake_minimum_required(VERSION 3.24)
project(hidama_netphysd LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
set(CMAKE_RUNTIME_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/bin)
# The fork's code generation flags; libstdc++ and libgcc link statically, so netphysd needs only libfdb_c
# and glibc.
add_compile_options(-mavx -fno-omit-frame-pointer)
add_link_options($<$<OR:$<LINK_LANGUAGE:CXX>,$<LINK_LANGUAGE:C>>:-static-libstdc++>
                 $<$<OR:$<LINK_LANGUAGE:CXX>,$<LINK_LANGUAGE:C>>:-static-libgcc>)

# The store first: the copies nested in the language and island trees then find its target and stay out.
add_subdirectory(third_party/hidama-logic-store)
add_subdirectory(third_party/hidama-logic-language)
add_subdirectory(third_party/hidama-island)
add_subdirectory(third_party/hidama-flowrv)
add_subdirectory(third_party/hidama-wt)

set(NETPHYS_LIBFDB_C_PREFIX "" CACHE PATH "Prefix of a prebuilt libfdb_c for netphysd to link")
if(NOT NETPHYS_LIBFDB_C_PREFIX)
  message(FATAL_ERROR "set NETPHYS_LIBFDB_C_PREFIX to a libfdb_c prefix (lib/libfdb_c.so, include/foundationdb)")
endif()
add_library(netphys_fdb_c SHARED IMPORTED)
set_target_properties(netphys_fdb_c PROPERTIES
  IMPORTED_LOCATION "${NETPHYS_LIBFDB_C_PREFIX}/lib/libfdb_c.so"
  IMPORTED_NO_SONAME TRUE # NEEDED records libfdb_c.so, not a store path
  INTERFACE_INCLUDE_DIRECTORIES "${NETPHYS_LIBFDB_C_PREFIX}/include")

add_library(netphys STATIC src/NetphysWire.cpp)
target_include_directories(netphys PUBLIC ${CMAKE_CURRENT_SOURCE_DIR}/include)
target_link_libraries(netphys PUBLIC hidama::logic_language hidama::island hidama::flowrv hidama::wt)

add_executable(netphysd src/netphysd_main.cpp)
target_link_libraries(netphysd PRIVATE netphys netphys_fdb_c)
add_executable(netphys_wtclient src/netphys_wtclient.cpp)
target_link_libraries(netphys_wtclient PRIVATE netphys)
add_executable(netphys_loadclient tools/netphys_loadclient.cpp)
target_link_libraries(netphys_loadclient PRIVATE netphys)
add_executable(seed tools/seed.cpp)
target_link_libraries(seed PRIVATE hidama::island netphys_fdb_c)
add_executable(conflict_probe tools/conflict_probe.cpp)
target_link_libraries(conflict_probe PRIVATE hidama::island netphys_fdb_c)
add_executable(resident_proof tools/resident_proof.cpp)
target_link_libraries(resident_proof PRIVATE netphys)
add_executable(space_feed_proof tools/space_feed_proof.cpp)
target_link_libraries(space_feed_proof PRIVATE netphys)
# Header-only: the position predictor against Predict.lean's vectors (tools/predict_golden.csv).
add_executable(predict_differential tools/predict_differential.cpp)
target_include_directories(predict_differential PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/include)

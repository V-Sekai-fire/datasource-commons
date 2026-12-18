# hidama-wt: fz (WebTransport over QUIC, with its vendored mbedTLS and picoquic) and the space feed, the
# WebTransport sessions of a space on one node. No FoundationDB.
cmake_minimum_required(VERSION 3.24)
project(hidama_wt LANGUAGES C CXX)

if(NOT TARGET fz_quic)
  add_subdirectory(fz)
endif()

if(NOT TARGET hidama::wt)
  add_library(hidama_wt STATIC src/NetphysFeed.cpp)
  add_library(hidama::wt ALIAS hidama_wt)
  target_include_directories(hidama_wt PUBLIC ${CMAKE_CURRENT_SOURCE_DIR}/include)
  target_link_libraries(hidama_wt PUBLIC fz_ca fz_quic)
  target_compile_features(hidama_wt PUBLIC cxx_std_20)
endif()

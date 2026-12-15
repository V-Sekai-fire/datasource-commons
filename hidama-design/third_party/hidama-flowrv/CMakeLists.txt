# hidama-flowrv: the FlowRV RISC-V interpreter and its IIoDriver seam. Header-only; no FoundationDB.
cmake_minimum_required(VERSION 3.24)
project(hidama_flowrv LANGUAGES CXX)

if(NOT TARGET hidama::flowrv)
  add_library(hidama_flowrv INTERFACE)
  add_library(hidama::flowrv ALIAS hidama_flowrv)
  target_include_directories(hidama_flowrv INTERFACE ${CMAKE_CURRENT_SOURCE_DIR}/include)
  target_compile_features(hidama_flowrv INTERFACE cxx_std_20)
endif()

if(PROJECT_IS_TOP_LEVEL)
  enable_testing()
  add_executable(conformance tests/conformance.cpp)
  target_link_libraries(conformance PRIVATE hidama::flowrv)
  add_test(NAME mjc_canary COMMAND conformance ${CMAKE_CURRENT_SOURCE_DIR}/guests/mjc_canary_guest.elf)
  # Runs a hidama-logic-language behavior-graph guest on FlowRV; its relations tests call it.
  add_executable(vkr_flowrv tools/vkr_flowrv.cpp)
  target_link_libraries(vkr_flowrv PRIVATE hidama::flowrv)
endif()

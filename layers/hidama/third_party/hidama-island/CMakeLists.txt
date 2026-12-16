# hidama-island: the island layer: the authority, lease, route, merge and hold transactions over the
# NetphysTxn concept, the keys they own, and the differentials that check them against the Lean model.
# The headers are an interface target; the tools are defined wherever this tree is added, so a server that
# vendors it builds them, and only a top-level build registers them as tests.
cmake_minimum_required(VERSION 3.24)
project(hidama_island LANGUAGES CXX)

if(NOT TARGET hidama::logic_store)
  add_subdirectory(third_party/hidama-logic-store)
endif()

set(island_tools
    lease_differential
    merge_differential
    route_differential
    ghost_differential
    ghost_replay_proof
    throw_across_proof
    use_differential)

if(NOT TARGET hidama::island)
  add_library(hidama_island INTERFACE)
  add_library(hidama::island ALIAS hidama_island)
  target_include_directories(hidama_island INTERFACE ${CMAKE_CURRENT_SOURCE_DIR}/include)
  target_link_libraries(hidama_island INTERFACE hidama::logic_store)
  foreach(tool ${island_tools})
    add_executable(${tool} tools/${tool}.cpp)
    target_link_libraries(${tool} PRIVATE hidama::island)
  endforeach()
endif()

if(PROJECT_IS_TOP_LEVEL)
  enable_testing()
  foreach(tool ${island_tools})
    add_test(NAME ${tool} COMMAND ${tool})
  endforeach()
endif()

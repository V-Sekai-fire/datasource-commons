# hidama-logic-store: the relations the logic store owns, their FDB tuple codec, the NetphysTxn concept
# and MemTxn. Header-only. A repository that vendors this tree and another tree that nests a copy of it
# adds this one first, so the nested copy finds the target and stays out.
cmake_minimum_required(VERSION 3.24)
project(hidama_logic_store LANGUAGES CXX)

if(NOT TARGET hidama::logic_store)
  add_library(hidama_logic_store INTERFACE)
  add_library(hidama::logic_store ALIAS hidama_logic_store)
  target_include_directories(hidama_logic_store INTERFACE ${CMAKE_CURRENT_SOURCE_DIR}/include)
  target_compile_features(hidama_logic_store INTERFACE cxx_std_20)
endif()

if(PROJECT_IS_TOP_LEVEL)
  enable_testing()
  file(GLOB store_tests CONFIGURE_DEPENDS ${CMAKE_CURRENT_SOURCE_DIR}/tests/*.cpp)
  foreach(test_source ${store_tests})
    get_filename_component(test_name ${test_source} NAME_WE)
    add_executable(${test_name} ${test_source})
    target_link_libraries(${test_name} PRIVATE hidama::logic_store)
    add_test(NAME ${test_name} COMMAND ${test_name})
  endforeach()
endif()

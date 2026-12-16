# hidama-logic-language: the rules-as-data evaluator. It reads facts and rules only through the store's
# API (third_party/hidama-logic-store) and owns no keys. Header-only.
cmake_minimum_required(VERSION 3.24)
project(hidama_logic_language LANGUAGES CXX)

if(NOT TARGET hidama::logic_store)
  add_subdirectory(third_party/hidama-logic-store)
endif()

if(NOT TARGET hidama::logic_language)
  add_library(hidama_logic_language INTERFACE)
  add_library(hidama::logic_language ALIAS hidama_logic_language)
  target_include_directories(hidama_logic_language INTERFACE ${CMAKE_CURRENT_SOURCE_DIR}/include)
  target_link_libraries(hidama_logic_language INTERFACE hidama::logic_store)
endif()

if(PROJECT_IS_TOP_LEVEL)
  enable_testing()
  file(GLOB language_tests CONFIGURE_DEPENDS ${CMAKE_CURRENT_SOURCE_DIR}/tests/*.cpp)
  foreach(test_source ${language_tests})
    get_filename_component(test_name ${test_source} NAME_WE)
    add_executable(${test_name} ${test_source})
    target_link_libraries(${test_name} PRIVATE hidama::logic_language)
    add_test(NAME ${test_name} COMMAND ${test_name})
  endforeach()
endif()

# hidama R1 spike host harness. Builds against a vendored/checked-out libriscv.
# Configure with: -DLIBRISCV_DIR=/path/to/libriscv (defaults to $HOME/fire/6-datasource/libriscv).
cmake_minimum_required(VERSION 3.5)
project(hidama_r1_spike CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

if(NOT DEFINED LIBRISCV_DIR)
  set(LIBRISCV_DIR "$ENV{HOME}/fire/6-datasource/libriscv" CACHE PATH "libriscv source tree")
endif()

# JIT/binary-translation is the whole point of R1. Use the design's preferred backend:
# emit-C -> external compiler ($CC) -> .so -> dlopen (auditable, reproducible, and it
# loads executable code from a file so it is not blocked by SELinux W^X like libtcc's
# in-process JIT is). libtcc is therefore disabled.
set(RISCV_BINARY_TRANSLATION ON  CACHE BOOL "" FORCE)
set(RISCV_LIBTCC             OFF CACHE BOOL "" FORCE)
set(RISCV_64I                ON  CACHE BOOL "" FORCE)
set(RISCV_32I                OFF CACHE BOOL "" FORCE)

add_subdirectory(${LIBRISCV_DIR} ${CMAKE_BINARY_DIR}/libriscv-build)

add_executable(host host.cpp)
target_link_libraries(host PRIVATE riscv)

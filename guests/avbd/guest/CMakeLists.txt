# cube.elf, the AVBD netphys guest: a riscv64 static ELF whose body is Lean (lean/Cube) and whose hot loops are
# the Slang kernels that slang/gen.sh emits as C++ (guest/avbd_solve.cpp, guest/avbd_contacts.cpp).
#
#   cmake -S guest -B build -G Ninja -DCMAKE_BUILD_TYPE=Release \
#     -DCMAKE_TOOLCHAIN_FILE=<repository-riscv64-sysroot>/toolchain.cmake \
#     -DLEAN_GUEST_DIR=<interactor-lean-guest> -DNETPHYS_SOURCE=<dir holding fdbserver/netphys/NetphysKeys.h>
#   cmake --build build --target cube
#
# tools/build-guest.sh does all of it. This replaces guest/build-scratch.sh, which points at desk paths.
cmake_minimum_required(VERSION 3.20)
project(avbd_guest C CXX)
set(LEAN_GUEST_DIR "" CACHE PATH "interactor-lean-guest checkout")
set(NETPHYS_SOURCE "" CACHE PATH "directory holding fdbserver/netphys/NetphysKeys.h")
if(NOT LEAN_GUEST_DIR OR NOT NETPHYS_SOURCE)
  message(FATAL_ERROR "pass -DLEAN_GUEST_DIR=<interactor-lean-guest> and -DNETPHYS_SOURCE=<netphys headers>")
endif()
set(GUEST_ROOT ${CMAKE_CURRENT_LIST_DIR}/..)
foreach(_k solve contacts)
  if(NOT EXISTS ${CMAKE_CURRENT_LIST_DIR}/avbd_${_k}.cpp)
    message(FATAL_ERROR "guest/avbd_${_k}.cpp is missing: run slang/gen.sh first")
  endif()
endforeach()
# The Lean release is pinned in interactor-lean-guest; lean/lean-toolchain must name the same one.
file(STRINGS ${LEAN_GUEST_DIR}/CMakeLists.txt _pins REGEX "^set\\((LEAN|LIBUV)_VERSION ")
foreach(_pin IN LISTS _pins)
  string(REGEX MATCH "set\\(([A-Z]+)_VERSION \"([^\"]+)\"" _match "${_pin}")
  set(${CMAKE_MATCH_1}_VERSION "${CMAKE_MATCH_2}" CACHE STRING "")
endforeach()
file(STRINGS ${GUEST_ROOT}/lean/lean-toolchain _toolchain)
string(REGEX REPLACE "^leanprover/lean4:v" "" _guest_lean "${_toolchain}")
if(NOT _guest_lean STREQUAL LEAN_VERSION)
  message(FATAL_ERROR "lean/lean-toolchain is ${_guest_lean} and the guest runtime is ${LEAN_VERSION}")
endif()
include(${LEAN_GUEST_DIR}/cmake/lean_guest.cmake)

set(RV_FLAGS -O2 -ffp-contract=off)
# Lean modules to C, in import order, the way build-scratch.sh does it (lean/ has no lakefile).
set(LEAN_DIR ${GUEST_ROOT}/lean)
set(IR ${CMAKE_BINARY_DIR}/ir)
set(_lean_c)
set(_prev_olean)
foreach(_m Cube.Engine Cube.Guest)
  string(REPLACE "." "/" _p ${_m})
  add_custom_command(OUTPUT ${IR}/${_p}.c ${IR}/${_p}.olean
    COMMAND ${CMAKE_COMMAND} -E make_directory ${IR}/Cube
    COMMAND ${CMAKE_COMMAND} -E env LEAN_PATH=${IR} ${LEAN_TOOLCHAIN_LEAN} -o ${IR}/${_p}.olean -c ${IR}/${_p}.c ${_p}.lean
    WORKING_DIRECTORY ${LEAN_DIR}
    DEPENDS ${LEAN_DIR}/${_p}.lean ${_prev_olean}
    VERBATIM)
  list(APPEND _lean_c ${IR}/${_p}.c)
  set(_prev_olean ${IR}/${_p}.olean)
endforeach()

add_executable(cube ${_lean_c} shim.c avbd_host.cpp avbd_contacts_host.cpp)
set_target_properties(cube PROPERTIES SUFFIX ".elf" LINKER_LANGUAGE CXX)
target_compile_options(cube PRIVATE ${RV_FLAGS})
target_compile_options(cube PRIVATE $<$<COMPILE_LANGUAGE:CXX>:-fno-exceptions -fno-rtti>)
target_include_directories(cube PRIVATE ${CMAKE_CURRENT_LIST_DIR} ${NETPHYS_SOURCE})
target_link_options(cube PRIVATE -static -Wl,--gc-sections)
target_link_libraries(cube PRIVATE leaninit_guest pthread)

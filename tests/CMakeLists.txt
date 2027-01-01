# The tests that run inside nexit. Configured by the CMakeLists.txt above with
# the toolchain of nexit-qt; `install` lays them out as run.sh expects.
cmake_minimum_required(VERSION 3.25)
project(nexit-tests LANGUAGES C CXX)

set(CMAKE_C_STANDARD 23)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_CXX_STANDARD 23)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
set(CMAKE_SKIP_RPATH ON)
add_compile_options(-Wall -Wextra)

set(NEXIT_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/.." CACHE PATH "The directory with nexit-core and the others")
set(NEXIT_APPLE "" CACHE PATH "Apple's system layer, as build/apple.sh made it")
if(NOT EXISTS "${NEXIT_APPLE}/usr/lib/system")
  message(FATAL_ERROR "NEXIT_APPLE has to be the result of build/apple.sh")
endif()

find_package(Qt6 REQUIRED COMPONENTS Core Network Gui Qml Quick)
set(CMAKE_AUTOMOC ON)

# mach: the tests of nexit-core, without libraries.
file(GLOB mach_tests "${NEXIT_ROOT}/nexit-core/tests/mach/*.c")
foreach(source ${mach_tests})
  get_filename_component(name "${source}" NAME_WE)
  add_executable(mach-${name} "${source}")
  set_target_properties(mach-${name} PROPERTIES OUTPUT_NAME ${name} RUNTIME_OUTPUT_DIRECTORY mach AUTOMOC OFF)
  target_link_options(mach-${name} PRIVATE -static)
  install(TARGETS mach-${name} DESTINATION mach)
endforeach()

# kernel: the tests of nexit-core for what Apple's services need of the kernel.
file(GLOB kernel_tests "${NEXIT_ROOT}/nexit-core/tests/kernel/*.c")
foreach(source ${kernel_tests})
  get_filename_component(name "${source}" NAME_WE)
  add_executable(kernel-${name} "${source}")
  set_target_properties(kernel-${name} PROPERTIES OUTPUT_NAME ${name} RUNTIME_OUTPUT_DIRECTORY kernel AUTOMOC OFF)
  # For Apple's headers that FreeBSD does not have, such as sys/kern_event.h.
  target_compile_options(kernel-${name} PRIVATE
    "SHELL:-idirafter ${NEXIT_ROOT}/nexit-core/kernel/nextbsd-kernel/src-overlay/sys")
  target_link_options(kernel-${name} PRIVATE -static)
  install(TARGETS kernel-${name} DESTINATION kernel)
endforeach()

# apple: NextBSD's tests of the libraries, one by one.
foreach(name test_libmach test_mach_port test_evfilt_machport test_evfilt_machport_concurrent
    test_task_special_port test_host_bootstrap test_busystate test_bootstrap
    test_libdispatch test_libdispatch_mach test_libxpc test_corefoundation)
  install(PROGRAMS "${NEXIT_APPLE}/usr/tests/freebsd-launchd-mach/${name}" DESTINATION apple)
endforeach()

# qt
add_executable(qt-core qt/core.cpp)
target_link_libraries(qt-core PRIVATE Qt6::Core Qt6::Network)
add_executable(qt-quick qt/quick.cpp)
target_link_libraries(qt-quick PRIVATE Qt6::Gui Qt6::Qml Qt6::Quick)
add_executable(qt-dispatch qt/dispatch.cpp)
target_compile_options(qt-dispatch PRIVATE -fblocks "SHELL:-idirafter ${NEXIT_APPLE}/usr/include")
target_link_libraries(qt-dispatch PRIVATE Qt6::Core)
target_link_options(qt-dispatch PRIVATE "-L${NEXIT_APPLE}/usr/lib/system"
  "LINKER:-rpath,/usr/lib/system" "LINKER:--allow-shlib-undefined")
target_link_libraries(qt-dispatch PRIVATE -lCoreFoundation -lsystem_dispatch -lsystem_blocks -lsystem_kernel)
foreach(name core quick dispatch)
  set_target_properties(qt-${name} PROPERTIES OUTPUT_NAME ${name} RUNTIME_OUTPUT_DIRECTORY qt)
  install(TARGETS qt-${name} DESTINATION qt)
endforeach()

# wayland
find_program(WAYLAND_SCANNER wayland-scanner REQUIRED)
set(xml "${NEXIT_ROOT}/nexit-wayland/third_party/wlroots/protocol/wlr-screencopy-unstable-v1.xml")
set(protocol "${CMAKE_CURRENT_BINARY_DIR}/wlr-screencopy-unstable-v1")
add_custom_command(OUTPUT ${protocol}-client-protocol.h ${protocol}.c
  COMMAND ${WAYLAND_SCANNER} client-header ${xml} ${protocol}-client-protocol.h
  COMMAND ${WAYLAND_SCANNER} private-code ${xml} ${protocol}.c
  DEPENDS ${xml} VERBATIM)
find_library(WAYLAND_CLIENT wayland-client REQUIRED)
add_executable(wayland-screenshot wayland/screenshot.cpp ${protocol}.c ${protocol}-client-protocol.h)
target_include_directories(wayland-screenshot PRIVATE ${CMAKE_CURRENT_BINARY_DIR})
target_include_directories(wayland-screenshot SYSTEM PRIVATE "${CMAKE_SYSROOT}/usr/local/include")
target_link_libraries(wayland-screenshot PRIVATE ${WAYLAND_CLIENT})
add_executable(wayland-window wayland/window.cpp)
target_link_libraries(wayland-window PRIVATE Qt6::Gui Qt6::Qml Qt6::Quick)
# What the compositor needs of the kernel, of seatd and of Apple's services.
foreach(name kernel input seat services)
  add_executable(wayland-${name} wayland/${name}.cpp)
  target_include_directories(wayland-${name} SYSTEM PRIVATE
    "${CMAKE_SYSROOT}/usr/local/include" "${CMAKE_SYSROOT}/usr/local/include/libevdev-1.0")
endforeach()
foreach(library wayland-server evdev input udev seat)
  find_library(LIB_${library} ${library} REQUIRED)
endforeach()
target_link_libraries(wayland-kernel PRIVATE ${LIB_wayland-server} ${WAYLAND_CLIENT})
target_link_libraries(wayland-input PRIVATE ${LIB_input} ${LIB_evdev} ${LIB_udev})
target_link_libraries(wayland-seat PRIVATE ${LIB_seat})
# notify.h includes os/base.h, which NextBSD does not install.
target_compile_options(wayland-services PRIVATE -fblocks "SHELL:-idirafter ${NEXIT_APPLE}/usr/include"
  "SHELL:-idirafter ${NEXIT_ROOT}/nexit-core/lib/nextbsd-userland/src/Libnotify/freebsd-shims")
target_link_options(wayland-services PRIVATE "-L${NEXIT_APPLE}/usr/lib/system"
  "LINKER:-rpath,/usr/lib/system" "LINKER:--allow-shlib-undefined")
target_link_libraries(wayland-services PRIVATE ${WAYLAND_CLIENT} -lnotify -lsystem_dispatch -lsystem_blocks -lsystem_kernel)
foreach(name kernel input)
  set_target_properties(wayland-${name} PROPERTIES OUTPUT_NAME ${name} RUNTIME_OUTPUT_DIRECTORY wayland)
  install(TARGETS wayland-${name} DESTINATION wayland)
endforeach()
install(TARGETS wayland-screenshot wayland-window wayland-seat wayland-services DESTINATION bin)

install(PROGRAMS run.sh DESTINATION .)
install(PROGRAMS system/base.sh system/libraries.sh system/paths.sh DESTINATION system)
# The list that build/libraries.py checks as well.
install(FILES ../build/places DESTINATION .)
install(PROGRAMS launchd/services.sh launchd/hostname.sh launchd/nextbsd.sh DESTINATION launchd)
install(PROGRAMS wayland/compositor.sh wayland/services.sh DESTINATION wayland)
install(PROGRAMS shell/session.sh DESTINATION shell)

# All of nexit in one build, on Linux with LLVM:
#
#   cmake --preset default
#   cmake --build --preset os      compiles everything and makes the disk image
#   cmake --build --preset test    the same, then boots it in QEMU and tests it
#
#   kernel -> world -> apple --+
#   sysroot -> qt -------+-----+-> tests -> image -> qemu, smoke, test
#         \--> wayland --+-> shell, apps
#
# Every part has a build of its own (FreeBSD's make, Qt's CMake, Meson), so the
# targets run those. Each knows what is up to date, so the targets always run.
cmake_minimum_required(VERSION 3.25)
project(nexit-os LANGUAGES NONE)

if(NOT CMAKE_HOST_SYSTEM_NAME STREQUAL "Linux")
  message(FATAL_ERROR "nexit is built on Linux; on Windows use WSL 2.")
endif()
if(CMAKE_BINARY_DIR STREQUAL CMAKE_SOURCE_DIR)
  message(FATAL_ERROR "Build outside the sources: cmake --preset default")
endif()
foreach(part core qt wayland shell apps)
  if(NOT EXISTS "${CMAKE_SOURCE_DIR}/nexit-${part}/CMakeLists.txt")
    message(FATAL_ERROR "nexit-${part} is missing; clone it here")
  endif()
endforeach()

set(NEXIT_LLVM 21 CACHE STRING "LLVM version, the one FreeBSD stable/15 comes with")
set(NEXIT_LLVM_ROOT "/usr/lib/llvm-${NEXIT_LLVM}" CACHE PATH "Where that LLVM is")
set(NEXIT_JOBS "" CACHE STRING "Parallel jobs (empty: one for each processor)")
set(NEXIT_PNP_IDS "" CACHE FILEPATH "pnp.ids (empty: that of the package hwdata)")
# The same directories as when the parts are built on their own.
set(NEXIT_CORE_BUILD "$ENV{HOME}/nexit-build" CACHE PATH "Build directory of nexit-core")
set(NEXIT_QT_BUILD "$ENV{HOME}/nexit-qt-build" CACHE PATH "Build directory of nexit-qt")
set(NEXIT_WAYLAND_BUILD "$ENV{HOME}/nexit-wayland-build" CACHE PATH "Build directory of nexit-wayland")
set(NEXIT_SHELL_BUILD "$ENV{HOME}/nexit-shell-build" CACHE PATH "Build directory of nexit-shell")
set(NEXIT_APPS_BUILD "$ENV{HOME}/nexit-apps-build" CACHE PATH "Build directory of nexit-apps")

if(NEXIT_JOBS)
  set(jobs "${NEXIT_JOBS}")
else()
  cmake_host_system_information(RESULT jobs QUERY NUMBER_OF_LOGICAL_CORES)
endif()
set(out "${CMAKE_BINARY_DIR}")
set(common ${CMAKE_COMMAND} -E env LLVM=${NEXIT_LLVM} LLVM_BIN=${NEXIT_LLVM_ROOT}/bin JOBS=${jobs}
  KERNEL_BUILD_DIR=${NEXIT_CORE_BUILD}/kernel OS_BUILD_DIR=${out} WORLD_BUILD_DIR=${out}/world
  QT_BUILD_DIR=${NEXIT_QT_BUILD} WAYLAND_BUILD_DIR=${NEXIT_WAYLAND_BUILD}
  SHELL_BUILD_DIR=${NEXIT_SHELL_BUILD} APPS_BUILD_DIR=${NEXIT_APPS_BUILD})

# nexit_part(<name> <comment> [DEPENDS <targets>] COMMAND <command> [THEN <command>]...)
function(nexit_part name comment)
  cmake_parse_arguments(PARSE_ARGV 2 arg "" "" "DEPENDS;COMMAND")
  list(TRANSFORM arg_COMMAND REPLACE "^THEN$" "COMMAND")
  add_custom_target(${name} COMMAND ${arg_COMMAND} COMMENT "${comment}" USES_TERMINAL VERBATIM)
  if(arg_DEPENDS)
    add_dependencies(${name} ${arg_DEPENDS})
  endif()
endfunction()

# The core: the kernel, the base system, Apple's services.
nexit_part(kernel "Kernel (nexit-core)"
  COMMAND ${common} KERNCONF=NEXIT BUILD_DIR=${NEXIT_CORE_BUILD}/kernel
    sh ${CMAKE_SOURCE_DIR}/nexit-core/build/kernel.sh kernel)
nexit_part(world "Base system (nexit-core)" DEPENDS kernel
  COMMAND ${common} BUILD_DIR=${out}/world sh ${CMAKE_SOURCE_DIR}/build/world.sh)
nexit_part(apple "Apple's system layer (nexit-core)" DEPENDS world
  COMMAND ${common} BUILD_DIR=${out}/apple sh ${CMAKE_SOURCE_DIR}/build/apple.sh)

# The layers above it.
nexit_part(sysroot "Libraries that Qt and Wayland are compiled against"
  COMMAND ${common} BUILD_DIR=${NEXIT_QT_BUILD} sh ${CMAKE_SOURCE_DIR}/nexit-qt/build/qt.sh sysroot)
nexit_part(qt "Qt (nexit-qt)" DEPENDS sysroot
  COMMAND ${common} BUILD_DIR=${NEXIT_QT_BUILD} sh ${CMAKE_SOURCE_DIR}/nexit-qt/build/qt.sh qt)

set(wayland_args -DLLVM_ROOT=${NEXIT_LLVM_ROOT} -DNEXIT_SYSROOT=${NEXIT_QT_BUILD}/sysroot)
if(NEXIT_PNP_IDS)
  list(APPEND wayland_args -DNEXIT_PNP_IDS=${NEXIT_PNP_IDS})
endif()
nexit_part(wayland "Compositor (nexit-wayland)" DEPENDS sysroot
  COMMAND ${CMAKE_COMMAND} -S ${CMAKE_SOURCE_DIR}/nexit-wayland -B ${NEXIT_WAYLAND_BUILD} -G Ninja
    -DCMAKE_TOOLCHAIN_FILE=${CMAKE_SOURCE_DIR}/nexit-wayland/cmake/nexit.cmake
    -DCMAKE_BUILD_TYPE=RelWithDebInfo -DCMAKE_INSTALL_PREFIX=/usr/local ${wayland_args}
  THEN ${CMAKE_COMMAND} --build ${NEXIT_WAYLAND_BUILD} --parallel ${jobs}
  THEN ${CMAKE_COMMAND} -E env DESTDIR=${NEXIT_WAYLAND_BUILD}/nexit
    ${CMAKE_COMMAND} --install ${NEXIT_WAYLAND_BUILD})

# The desktop: drawn with Qt, shown by the compositor.
nexit_part(shell "Desktop (nexit-shell)" DEPENDS qt wayland apple
  COMMAND ${CMAKE_COMMAND} -E env NEXIT_SYSROOT=${NEXIT_QT_BUILD}/sysroot NEXIT_LLVM_BIN=${NEXIT_LLVM_ROOT}/bin
    ${CMAKE_COMMAND} -S ${CMAKE_SOURCE_DIR}/nexit-shell -B ${NEXIT_SHELL_BUILD} -G Ninja
    -DCMAKE_TOOLCHAIN_FILE=${NEXIT_QT_BUILD}/nexit/usr/local/lib/cmake/Qt6/qt.toolchain.cmake
    -DCMAKE_BUILD_TYPE=RelWithDebInfo -DCMAKE_INSTALL_PREFIX=/usr/local -DCMAKE_SKIP_INSTALL_RPATH=ON
    -DBUILD_TESTING=OFF -DKLARA_WAYLAND=ON
  THEN ${CMAKE_COMMAND} --build ${NEXIT_SHELL_BUILD} --parallel ${jobs}
  THEN ${CMAKE_COMMAND} -E env DESTDIR=${NEXIT_SHELL_BUILD}/nexit
    ${CMAKE_COMMAND} --install ${NEXIT_SHELL_BUILD} --strip)

# The programs: Skal, Klara Files.
nexit_part(apps "Programs (nexit-apps)" DEPENDS qt apple
  COMMAND ${CMAKE_COMMAND} -E env NEXIT_SYSROOT=${NEXIT_QT_BUILD}/sysroot NEXIT_LLVM_BIN=${NEXIT_LLVM_ROOT}/bin
    ${CMAKE_COMMAND} -S ${CMAKE_SOURCE_DIR}/nexit-apps -B ${NEXIT_APPS_BUILD} -G Ninja
    -DCMAKE_TOOLCHAIN_FILE=${NEXIT_QT_BUILD}/nexit/usr/local/lib/cmake/Qt6/qt.toolchain.cmake
    -DCMAKE_BUILD_TYPE=RelWithDebInfo -DCMAKE_INSTALL_PREFIX=/usr/local -DCMAKE_SKIP_INSTALL_RPATH=ON
    -DBUILD_TESTING=OFF -DNEXIT_WAYLAND=ON -DNEXIT_APPLE=${out}/apple/root
  THEN ${CMAKE_COMMAND} --build ${NEXIT_APPS_BUILD} --parallel ${jobs}
  THEN ${CMAKE_COMMAND} -E env DESTDIR=${NEXIT_APPS_BUILD}/nexit
    ${CMAKE_COMMAND} --install ${NEXIT_APPS_BUILD} --strip)

# What needs those libraries, but belongs to the core: nexit's own services, and
# programs that are neither Apple's nor FreeBSD's.
nexit_part(services "nexit's services (nexit-core)" DEPENDS apple sysroot
  COMMAND ${CMAKE_COMMAND} -S ${CMAKE_SOURCE_DIR}/nexit-core/services -B ${out}/services/obj -G Ninja
    -DCMAKE_TOOLCHAIN_FILE=${CMAKE_SOURCE_DIR}/nexit-wayland/cmake/nexit.cmake -DCMAKE_BUILD_TYPE=Release
    -DCMAKE_INSTALL_PREFIX=/ -DNEXIT_APPLE=${out}/apple/root ${wayland_args}
  THEN ${CMAKE_COMMAND} --build ${out}/services/obj --parallel ${jobs}
  THEN ${CMAKE_COMMAND} -E env DESTDIR=${out}/services/root ${CMAKE_COMMAND} --install ${out}/services/obj)
nexit_part(contrib "sudo and zsh (nexit-core)" DEPENDS sysroot
  COMMAND ${common} BUILD_DIR=${out}/contrib sh ${CMAKE_SOURCE_DIR}/build/contrib.sh)

# The programs in tests/, then the disk image with everything.
nexit_part(tests "Tests" DEPENDS apple qt
  COMMAND ${CMAKE_COMMAND} -E env NEXIT_SYSROOT=${NEXIT_QT_BUILD}/sysroot NEXIT_LLVM_BIN=${NEXIT_LLVM_ROOT}/bin
    ${CMAKE_COMMAND} -S ${CMAKE_SOURCE_DIR}/tests -B ${out}/tests/obj -G Ninja -DCMAKE_BUILD_TYPE=Release
    -DCMAKE_TOOLCHAIN_FILE=${NEXIT_QT_BUILD}/nexit/usr/local/lib/cmake/Qt6/qt.toolchain.cmake
    -DCMAKE_INSTALL_PREFIX=${out}/tests/out -DCMAKE_STAGING_PREFIX=${out}/tests/out
    -DNEXIT_ROOT=${CMAKE_SOURCE_DIR} -DNEXIT_APPLE=${out}/apple/root
  THEN ${CMAKE_COMMAND} --build ${out}/tests/obj --parallel ${jobs}
  THEN ${CMAKE_COMMAND} --install ${out}/tests/obj)
nexit_part(image "Disk image" DEPENDS tests shell apps services contrib
  COMMAND ${common} BUILD_DIR=${out}/image sh ${CMAKE_SOURCE_DIR}/build/image.sh)
add_custom_target(os ALL DEPENDS image)

# In QEMU: qemu with the screen in a window and the console in the terminal,
# smoke until the desktop is on the screen, test runs the tests. The vm- targets use the image as it is.
foreach(action run smoke test)
  nexit_part(vm-${action} "nexit in QEMU"
    COMMAND ${CMAKE_COMMAND} -E env BUILD_DIR=${out}/vm IMAGE=${out}/image/nexit.raw
      python3 ${CMAKE_SOURCE_DIR}/build/vm.py ${action})
endforeach()
foreach(pair "qemu run" "smoke smoke" "test-os test")
  separate_arguments(pair)
  list(GET pair 0 name)
  list(GET pair 1 action)
  nexit_part(${name} "nexit in QEMU" DEPENDS image
    COMMAND ${CMAKE_COMMAND} -E env BUILD_DIR=${out}/vm IMAGE=${out}/image/nexit.raw
      python3 ${CMAKE_SOURCE_DIR}/build/vm.py ${action})
endforeach()

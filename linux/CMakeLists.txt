# pxs-core's C interface (libpxs_c.so), built from the submodule and bundled next to the application: dart:ffi opens it by name.
cmake_minimum_required(VERSION 3.14)
set(PROJECT_NAME "pxs_flutter")
project(${PROJECT_NAME} LANGUAGES CXX)

set(PXS_CORE_BUILD_SHARED_C ON CACHE BOOL "" FORCE)
add_subdirectory("${CMAKE_CURRENT_SOURCE_DIR}/../third_party/pxs-core" pxs-core)

# The libraries Flutter's runner installs in the bundle
set(pxs_flutter_bundled_libraries $<TARGET_FILE:pxs_c> PARENT_SCOPE)

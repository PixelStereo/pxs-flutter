# pxs-core's C interface (libpxs_c.so), built from the submodule by Gradle and packed in the application: dart:ffi opens it by name.
cmake_minimum_required(VERSION 3.21)
project(pxs_flutter LANGUAGES CXX)

set(PXS_CORE_BUILD_SHARED_C ON CACHE BOOL "" FORCE)
set(PXS_CORE_BUILD_NET OFF CACHE BOOL "" FORCE) # the sockets are dart:io's
add_subdirectory("${CMAKE_CURRENT_SOURCE_DIR}/../third_party/pxs-core" pxs-core)

if(ANDROID)
    target_link_options(pxs_c PRIVATE "-Wl,-z,max-page-size=16384") # Android 15: memory pages of 16 KB
endif()

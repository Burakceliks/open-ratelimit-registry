cmake_minimum_required(VERSION 3.14)
project(open_ratelimit_registry VERSION 3.0.0 LANGUAGES CXX)

add_library(open_ratelimit_registry INTERFACE)
add_library(open_ratelimit_registry::open_ratelimit_registry ALIAS open_ratelimit_registry)

target_compile_features(open_ratelimit_registry INTERFACE cxx_std_17)
target_include_directories(
    open_ratelimit_registry
    INTERFACE
        $<BUILD_INTERFACE:${CMAKE_CURRENT_SOURCE_DIR}/include>
        $<INSTALL_INTERFACE:include>
)

option(OPEN_RATELIMIT_REGISTRY_BUILD_TESTS "Build open_ratelimit_registry test runner" OFF)

if(OPEN_RATELIMIT_REGISTRY_BUILD_TESTS OR CMAKE_CURRENT_SOURCE_DIR STREQUAL CMAKE_SOURCE_DIR)
    enable_testing()
    add_executable(open_ratelimit_registry_runner tests/runner.cpp)
    target_link_libraries(open_ratelimit_registry_runner PRIVATE open_ratelimit_registry)
    add_test(NAME open_ratelimit_registry_tests COMMAND open_ratelimit_registry_runner --test)
endif()

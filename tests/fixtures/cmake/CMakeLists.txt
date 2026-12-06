# A small project with C and C++ targets. tests/run.sh installs the package into a copy
# of it, then rewrites src/scenario.cpp or src/cutil.c to inject each kind of bug.
cmake_minimum_required(VERSION 3.19)
project(fixture C CXX)
include(${PROJECT_SOURCE_DIR}/.agents/skills/c-cpp-guardrails/assets/cmake/AgentGuardrails.cmake)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_C_STANDARD 11)
find_package(Threads REQUIRED)
enable_testing()

add_library(cutil src/cutil.c)
target_include_directories(cutil PUBLIC src)

add_library(scenario src/scenario.cpp)
target_include_directories(scenario PUBLIC src)
target_link_libraries(scenario PUBLIC Threads::Threads)

add_executable(fixture_test test/main.cpp)
target_link_libraries(fixture_test PRIVATE scenario cutil)
add_test(NAME fixture_test COMMAND fixture_test)

agent_guardrails(cutil scenario fixture_test)

# AgentGuardrails.cmake (part of c-cpp-guardrails)
#
# Strict warnings, warnings as errors, and standard-library hardening for your
# own targets, plus optional sanitizers for every target.
#
# Usage, right after project():
#
#   include(${PROJECT_SOURCE_DIR}/.agents/skills/c-cpp-guardrails/assets/cmake/AgentGuardrails.cmake)
#   ...
#   agent_guardrails(mylib myapp mytests)   # your own targets only, never third-party ones
#
# Cache options:
#   AGENT_GUARDRAILS_WERROR    ON  Treat warnings as errors on guarded targets.
#   AGENT_GUARDRAILS_HARDEN    ON  Standard-library assertions on guarded targets
#                                  (non-Release builds): bounds-checked operator[] and similar.
#   AGENT_GUARDRAILS_SANITIZE  ""  Sanitizers for ALL targets created after this include,
#                                  e.g. "address;undefined" or "thread".
#
# scripts/check.sh sets sanitizer flags itself, so it doesn't need
# AGENT_GUARDRAILS_SANITIZE. That option is for IDE presets and CI.
#
# This file is managed by install.sh, so don't edit it in place. Re-running the
# installer replaces it. Override behavior with the cache options above.

if(CMAKE_VERSION VERSION_LESS 3.19)
  message(FATAL_ERROR "AgentGuardrails.cmake needs CMake 3.19 or newer")
endif()
include_guard(GLOBAL)
include(CheckCompilerFlag)

option(AGENT_GUARDRAILS_WERROR "Treat warnings as errors on targets passed to agent_guardrails()" ON)
option(AGENT_GUARDRAILS_HARDEN "Standard-library assertions on guarded targets in non-Release builds" ON)
set(AGENT_GUARDRAILS_SANITIZE "" CACHE STRING
  "Sanitizers for all targets, e.g. address;undefined or thread (empty = off)")

# scripts/check.sh reads this from CMakeCache.txt to confirm that the module is in use.
set(AGENT_GUARDRAILS_TARGETS "" CACHE INTERNAL "Targets passed to agent_guardrails()")

if(AGENT_GUARDRAILS_SANITIZE)
  list(JOIN AGENT_GUARDRAILS_SANITIZE "," _ag_sanitizers)
  if(MSVC)
    if(NOT AGENT_GUARDRAILS_SANITIZE STREQUAL "address")
      message(FATAL_ERROR "AgentGuardrails: MSVC supports only AGENT_GUARDRAILS_SANITIZE=address")
    endif()
    add_compile_options(/fsanitize=address)
  else()
    add_compile_options(-fsanitize=${_ag_sanitizers} -fno-omit-frame-pointer -fno-sanitize-recover=all)
    add_link_options(-fsanitize=${_ag_sanitizers})
  endif()
  unset(_ag_sanitizers)
endif()

# Returns the warning flags for one language, keeping only the ones the compiler
# supports. The result is computed once per configure.
function(_agent_guardrails_flags lang out)
  get_property(known GLOBAL PROPERTY _AGENT_GUARDRAILS_FLAGS_${lang} SET)
  if(known)
    get_property(flags GLOBAL PROPERTY _AGENT_GUARDRAILS_FLAGS_${lang})
    set(${out} "${flags}" PARENT_SCOPE)
    return()
  endif()

  if(MSVC)
    set(flags /W4 /w14242 /w14254 /w14263 /w14265 /w14287 /w14296 /w14311 /w14826 /w14905 /w14906)
    if(lang STREQUAL "CXX")
      list(APPEND flags /permissive-)
    endif()
  else()
    set(candidates
      -Wall -Wextra -Wpedantic -Wshadow -Wconversion -Wsign-conversion
      -Wformat=2 -Wcast-qual -Wundef -Wimplicit-fallthrough -Wvla)
    if(lang STREQUAL "CXX")
      list(APPEND candidates
        -Wold-style-cast -Wnon-virtual-dtor -Woverloaded-virtual -Wextra-semi)
    else()
      list(APPEND candidates
        -Wstrict-prototypes -Wmissing-prototypes -Wold-style-definition
        -Werror=implicit-function-declaration -Werror=incompatible-pointer-types
        -Werror=int-conversion)
    endif()
    set(CMAKE_REQUIRED_QUIET ON)
    set(flags "")
    foreach(flag IN LISTS candidates)
      string(MAKE_C_IDENTIFIER "AGENT_GUARDRAILS_${lang}_HAS${flag}" var)
      check_compiler_flag(${lang} "${flag}" ${var})
      if(${var})
        list(APPEND flags "${flag}")
      endif()
    endforeach()
  endif()

  set_property(GLOBAL PROPERTY _AGENT_GUARDRAILS_FLAGS_${lang} "${flags}")
  set(${out} "${flags}" PARENT_SCOPE)
endfunction()

# agent_guardrails(<target>...)
# Applies the guardrails to each target. Call it for your own targets only.
function(agent_guardrails)
  if(ARGC EQUAL 0)
    message(FATAL_ERROR "agent_guardrails(): pass one or more target names")
  endif()

  get_property(languages GLOBAL PROPERTY ENABLED_LANGUAGES)
  set(c_flags "")
  set(cxx_flags "")
  if("C" IN_LIST languages)
    _agent_guardrails_flags(C c_flags)
  endif()
  if("CXX" IN_LIST languages)
    _agent_guardrails_flags(CXX cxx_flags)
  endif()

  set(guarded ${AGENT_GUARDRAILS_TARGETS})
  foreach(target IN LISTS ARGN)
    if(NOT TARGET ${target})
      message(FATAL_ERROR "agent_guardrails(): no target named '${target}'")
    endif()
    get_target_property(type ${target} TYPE)
    if(type STREQUAL "INTERFACE_LIBRARY")
      message(WARNING "agent_guardrails(): '${target}' is an INTERFACE library; "
                      "guard the targets that compile its headers instead")
      continue()
    endif()

    if(c_flags)
      target_compile_options(${target} PRIVATE "$<$<COMPILE_LANGUAGE:C>:${c_flags}>")
    endif()
    if(cxx_flags)
      target_compile_options(${target} PRIVATE "$<$<COMPILE_LANGUAGE:CXX>:${cxx_flags}>")
    endif()
    if(AGENT_GUARDRAILS_WERROR)
      if(MSVC)
        target_compile_options(${target} PRIVATE /WX)
      else()
        target_compile_options(${target} PRIVATE -Werror)
      endif()
    endif()
    if(AGENT_GUARDRAILS_HARDEN)
      # libstdc++ and libc++ assertions. Neither changes the ABI.
      target_compile_definitions(${target} PRIVATE
        "$<$<NOT:$<CONFIG:Release,MinSizeRel>>:_GLIBCXX_ASSERTIONS;_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_EXTENSIVE>")
    endif()

    list(APPEND guarded ${target})
  endforeach()

  list(REMOVE_DUPLICATES guarded)
  set(AGENT_GUARDRAILS_TARGETS "${guarded}" CACHE INTERNAL "Targets passed to agent_guardrails()")
endfunction()

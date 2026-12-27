# Applies the arcv patches to the slang sources (run by the FetchContent
# PATCH_COMMAND in CIRCT's top-level CMakeLists.txt, in slang's source
# directory). See README.md in this directory.
#
# A patch that applies is applied. A patch that is already applied (a
# re-configure of an existing build tree) is skipped. A patch that neither
# applies nor is already applied stops the configuration with an error: the
# slang version changed and the patch must be refreshed.
#
# -DPATCH_DIR=<dir>   directory with the *.patch files (applied in name order)
# -DPATCH_HASH=<hash> unused here; part of the command line so that a change
#                     to a patch re-runs the patch step

if(NOT PATCH_DIR)
  message(FATAL_ERROR "apply-patches.cmake: PATCH_DIR is not set")
endif()
find_program(GIT_EXECUTABLE git REQUIRED)
file(GLOB patches "${PATCH_DIR}/*.patch")
list(SORT patches)
foreach(patch IN LISTS patches)
  get_filename_component(name "${patch}" NAME)
  execute_process(
    COMMAND "${GIT_EXECUTABLE}" apply --check "${patch}"
    RESULT_VARIABLE applies OUTPUT_QUIET ERROR_QUIET)
  if(applies EQUAL 0)
    execute_process(
      COMMAND "${GIT_EXECUTABLE}" apply "${patch}"
      RESULT_VARIABLE rc)
    if(NOT rc EQUAL 0)
      message(FATAL_ERROR "arcv: slang patch ${name} failed to apply")
    endif()
    message(STATUS "arcv: applied slang patch ${name}")
    continue()
  endif()
  execute_process(
    COMMAND "${GIT_EXECUTABLE}" apply --reverse --check "${patch}"
    RESULT_VARIABLE applied OUTPUT_QUIET ERROR_QUIET)
  if(applied EQUAL 0)
    message(STATUS "arcv: slang patch ${name} is already applied")
    continue()
  endif()
  message(FATAL_ERROR
    "arcv: slang patch ${name} does not apply to this slang version. "
    "Refresh it (see arcv/patches/slang/README.md) or remove it. If this "
    "build tree has an older version of the patch applied, delete the "
    "fetched slang sources (_deps/slang-src, _deps/slang-subbuild) and "
    "configure again.")
endforeach()

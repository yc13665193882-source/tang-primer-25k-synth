# Checked in on purpose. PlatformIO generates this file only when it is
# missing, and its default body globs ${CMAKE_SOURCE_DIR}/src/*.* recursively.
# That would sweep non-source files up as if they were sources, so this file
# globs *.c explicitly. cc_www_assets.c is one of them: it is generated from
# app/* by tools/gen_www_assets.py, which the extra_scripts hook in
# platformio.ini runs before every build.

FILE(GLOB app_sources ${CMAKE_CURRENT_LIST_DIR}/*.c)

idf_component_register(
    SRCS ${app_sources}
    INCLUDE_DIRS ${CMAKE_CURRENT_LIST_DIR}
)

cmake_minimum_required(VERSION 3.16.0)
# Keep the firmware metadata independent of enclosing Git repositories and tags.
set(PROJECT_VER "HOLD01-20261101")
include($ENV{IDF_PATH}/tools/cmake/project.cmake)
project(esp32c3)

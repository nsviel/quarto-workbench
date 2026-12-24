cmake_minimum_required(VERSION 3.25)
project(quarto_workbench_plugins LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(QT_QML_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/qml")
# Relative RUNPATH: the build directory can move without breaking a plugin.
set(CMAKE_BUILD_RPATH_USE_ORIGIN ON)

find_package(Qt6 6.9 REQUIRED COMPONENTS Core Gui Qml Quick)
qt_standard_project_setup(REQUIRES 6.9)

add_subdirectory(workbench)
add_subdirectory(terminal)

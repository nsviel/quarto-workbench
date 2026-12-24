include(ExternalProject)

find_program(QMAKE6_EXECUTABLE NAMES qmake6 REQUIRED)
find_program(TERMINAL_MAKE_EXECUTABLE NAMES gmake make REQUIRED)
find_package(Git REQUIRED)

# Same revision as Arch qmltermwidget 2.0.0.git1-1.
set(revision ce8e09ad4daeb9fe59b60d6b228b0f7cf4055e16)
set(patch "${CMAKE_CURRENT_SOURCE_DIR}/linear-text-blending.patch")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${patch}")
file(SHA256 "${patch}" patch_hash)
set(output "${QT_QML_OUTPUT_DIRECTORY}/QMLTermWidget")

set(TERMINAL_DOWNLOAD_DIR "${CMAKE_BINARY_DIR}/downloads" CACHE PATH "Cache for the pinned Terminal sources")
ExternalProject_Add(terminal_backend
    PREFIX "${CMAKE_CURRENT_BINARY_DIR}/${revision}-${Qt6_VERSION}-${patch_hash}"
    DOWNLOAD_DIR "${TERMINAL_DOWNLOAD_DIR}"
    DOWNLOAD_NAME "qmltermwidget-${revision}.tar.gz"
    URL "https://codeload.github.com/Swordfish90/qmltermwidget/tar.gz/${revision}"
    URL_HASH SHA256=928b7791269f275d953ef0a38d14d1b7196654812243e9cf7b03975b12022c76
    TLS_VERIFY TRUE
    PATCH_COMMAND "${GIT_EXECUTABLE}" apply "${patch}"
    CONFIGURE_COMMAND "${QMAKE6_EXECUTABLE}" <SOURCE_DIR>/qmltermwidget.pro
    BUILD_COMMAND "${TERMINAL_MAKE_EXECUTABLE}" -j2
        COMMAND "${CMAKE_COMMAND}" -E create_symlink <BINARY_DIR>/QMLTermWidget "${output}"
    INSTALL_COMMAND ""
    BUILD_BYPRODUCTS <BINARY_DIR>/QMLTermWidget/libqmltermwidget.so "${output}"
)

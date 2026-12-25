# One library, inside the module: only the qml folder is published, so nothing may be left beside it.
qt_add_qml_module(quarto-workbench-highlight
    URI QuartoWorkbench
    PLUGIN_TARGET quarto-workbench-highlight
    OUTPUT_DIRECTORY "${QT_QML_OUTPUT_DIRECTORY}/QuartoWorkbench"
    SOURCES qmdhighlighter.cpp qmdhighlighter.hpp
)
target_include_directories(quarto-workbench-highlight PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
target_link_libraries(quarto-workbench-highlight PRIVATE Qt6::Core Qt6::Gui Qt6::Qml Qt6::Quick)

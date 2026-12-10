# FORK: The build without the Qt frontend (LADYBIRD_ENABLE_QT off, LAD-19): the part of UI/CMakeLists.txt after
#       add_subdirectory("Qt") that the engine's helpers, the tests and Spinne still need.

if (NOT APPLE)
    message(FATAL_ERROR "Without the Qt frontend there is only the SwiftUI one, which is for macOS. Configure with -DLADYBIRD_ENABLE_QT=ON.")
endif()

# The helpers and the resources keep their places in Ladybird.app, which is no browser any more, only the engine's
# directory: test-web and TestLibWebView start the helpers from there and read the resources next to them, and Spinne.app
# takes its copies of the helpers from there (UI/SwiftUI/CMakeLists.txt).
set(ladybird_engine_contents_dir "${LADYBIRD_BUNDLE_DIR}/Contents")

# NB: The tests name the helpers' directory and the resources by the browser's target, as $<TARGET_FILE_DIR:ladybird>
#     and ladybird_build_resource_files. This stands in for it: an executable that nothing builds, in the place where
#     the Qt browser was. What depends on it depends on the resources instead.
add_executable(ladybird IMPORTED GLOBAL)
set_target_properties(ladybird PROPERTIES IMPORTED_LOCATION "${ladybird_engine_contents_dir}/MacOS/ladybird")
copy_resources_to_build("${ladybird_engine_contents_dir}/Resources" ladybird)

set_target_properties(${ladybird_helper_processes} WebDriver PROPERTIES
    RUNTIME_OUTPUT_DIRECTORY "${ladybird_engine_contents_dir}/MacOS")

# The helpers find the engine's libraries through this link, as they did in the Qt bundle.
set(ladybird_engine_lib_link_stamp "${CMAKE_CURRENT_BINARY_DIR}/ladybird_engine_lib_link.stamp")
add_custom_command(
    OUTPUT "${ladybird_engine_lib_link_stamp}"
    COMMAND "${CMAKE_COMMAND}" -E make_directory "${ladybird_engine_contents_dir}"
    COMMAND "${CMAKE_COMMAND}" -E create_symlink "${CMAKE_LIBRARY_OUTPUT_DIRECTORY}" "${ladybird_engine_contents_dir}/lib"
    COMMAND "${CMAKE_COMMAND}" -E touch "${ladybird_engine_lib_link_stamp}"
    VERBATIM
)
add_custom_target(ladybird_engine_lib_link ALL DEPENDS "${ladybird_engine_lib_link_stamp}")
add_dependencies(ladybird_build_resource_files ladybird_engine_lib_link)

# NB: Keep in sync with the end of UI/CMakeLists.txt.
option(LADYBIRD_ENABLE_SWIFTUI "Build the SwiftUI frontend next to the Qt one" ON)
if (LADYBIRD_ENABLE_SWIFTUI)
    add_subdirectory("SwiftUI")
endif()

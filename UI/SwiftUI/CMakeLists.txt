# The SwiftUI frontend for macOS. It builds next to the Qt frontend, into its own app bundle, so the Qt browser keeps
# building and running unchanged.

include(CheckLanguage)
check_language(Swift)
if (NOT CMAKE_Swift_COMPILER)
    message(FATAL_ERROR "The SwiftUI frontend needs a Swift compiler. Install Xcode, or turn off LADYBIRD_ENABLE_SWIFTUI.")
endif()

# CMake builds Swift for one architecture at a time, and only for the deployment target the rest of the build uses.
list(LENGTH CMAKE_OSX_ARCHITECTURES ladybird_swiftui_architecture_count)
if (ladybird_swiftui_architecture_count GREATER 1)
    message(FATAL_ERROR "The SwiftUI frontend does not support universal builds yet")
endif()
set(ladybird_swiftui_architecture "${CMAKE_SYSTEM_PROCESSOR}")
if (CMAKE_OSX_ARCHITECTURES)
    set(ladybird_swiftui_architecture "${CMAKE_OSX_ARCHITECTURES}")
endif()
set(CMAKE_Swift_COMPILER_TARGET "${ladybird_swiftui_architecture}-apple-macosx${CMAKE_OSX_DEPLOYMENT_TARGET}")
enable_language(Swift)

# The bridge is the only place where Swift meets the engine's C++. Swift sees nothing but the plain Objective-C header
# in Bridge/LadybirdBridge.h, through Bridge/module.modulemap.
add_library(ladybird_swiftui_bridge STATIC
    Bridge/LadybirdBridge.mm
)
set_source_files_properties(Bridge/LadybirdBridge.mm PROPERTIES COMPILE_FLAGS "-fobjc-arc")
target_include_directories(ladybird_swiftui_bridge PRIVATE ${LADYBIRD_SOURCE_DIR} ${LADYBIRD_SOURCE_DIR}/Services)
target_link_libraries(ladybird_swiftui_bridge PUBLIC AK LibCore LibWebCommon "-framework Foundation")

set(ladybird_swiftui_bundle_dir "${CMAKE_RUNTIME_OUTPUT_DIRECTORY}/Ladybird SwiftUI.app")

add_executable(ladybird_swiftui
    App/LadybirdApp.swift
    App/BrowserWindowView.swift
)
set_target_properties(ladybird_swiftui PROPERTIES
    OUTPUT_NAME "ladybird-swiftui"
    RUNTIME_OUTPUT_DIRECTORY "${ladybird_swiftui_bundle_dir}/Contents/MacOS"
    # The engine's libraries live in Build/<preset>/lib, which the bundle reaches through its Contents/lib link.
    BUILD_RPATH "@executable_path/../lib"
)
target_compile_options(ladybird_swiftui PRIVATE
    "$<$<COMPILE_LANGUAGE:Swift>:SHELL:-I ${CMAKE_CURRENT_SOURCE_DIR}/Bridge>"
)
target_link_libraries(ladybird_swiftui PRIVATE ladybird_swiftui_bridge "-framework SwiftUI" "-framework AppKit")

# The bundle's Info.plist.
set(LADYBIRD_SWIFTUI_BUNDLE_IDENTIFIER "${LADYBIRD_BUNDLE_IDENTIFIER}.SwiftUI")
set(ladybird_swiftui_info_plist "${CMAKE_CURRENT_BINARY_DIR}/Info.plist")
configure_file("${CMAKE_CURRENT_SOURCE_DIR}/Info.plist" "${ladybird_swiftui_info_plist}")
set_property(TARGET ladybird_swiftui APPEND PROPERTY LINK_DEPENDS "${ladybird_swiftui_info_plist}")

# NB: For now the bundle borrows the helper processes and resources that the Qt bundle (Ladybird.app) already holds,
#     through links. The engine looks for both next to the running executable (WebView::get_paths_for_helper_process,
#     WebView::platform_init), so the links are all it needs. A bundle we ship will need real copies, and signing.
set(ladybird_swiftui_link_commands)
foreach (helper IN LISTS ladybird_helper_processes)
    list(APPEND ladybird_swiftui_link_commands
        COMMAND "${CMAKE_COMMAND}" -E create_symlink "$<TARGET_FILE:${helper}>" "${ladybird_swiftui_bundle_dir}/Contents/MacOS/$<TARGET_FILE_NAME:${helper}>"
    )
endforeach()

add_custom_command(TARGET ladybird_swiftui POST_BUILD
    # NB: The Swift driver leaves a dependency file next to the executable when it links. It has no place in a bundle.
    COMMAND "${CMAKE_COMMAND}" -E rm -f "${ladybird_swiftui_bundle_dir}/Contents/MacOS/main.d"
    COMMAND "${CMAKE_COMMAND}" -E copy_if_different "${ladybird_swiftui_info_plist}" "${ladybird_swiftui_bundle_dir}/Contents/Info.plist"
    COMMAND "${CMAKE_COMMAND}" -E create_symlink "${CMAKE_LIBRARY_OUTPUT_DIRECTORY}" "${ladybird_swiftui_bundle_dir}/Contents/lib"
    COMMAND "${CMAKE_COMMAND}" -E create_symlink "${LADYBIRD_BUNDLE_DIR}/Contents/Resources" "${ladybird_swiftui_bundle_dir}/Contents/Resources"
    ${ladybird_swiftui_link_commands}
    VERBATIM
)

# The helpers and the Qt bundle's resources have to exist before the links to them are useful.
add_dependencies(ladybird_swiftui ladybird ${ladybird_helper_processes})

add_custom_target(run-swiftui
    COMMAND open -W --stdout "/dev/stdout" --stderr "/dev/stderr" "${ladybird_swiftui_bundle_dir}"
    USES_TERMINAL
    VERBATIM
)
add_dependencies(run-swiftui ladybird_swiftui)

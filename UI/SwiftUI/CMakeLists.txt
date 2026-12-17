# The SwiftUI frontend for macOS: Spinne, the browser of this fork. It builds into its own app bundle, next to the Qt
# frontend in a build that asks for that one (LADYBIRD_ENABLE_QT), which then builds and runs unchanged.

# NB: With CMP0157 NEW, Ninja compiles Swift in its own edges and links in another. Under OLD, one edge both compiles and
#     links, and reads the bridge library; swiftc leaves unchanged objects untouched, so that edge stayed dirty and the
#     app relinked on every build.
cmake_policy(SET CMP0157 NEW)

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
# The Hub sends the UI many kinds of message, and upstream changes them most days. The SwiftUI HubConnection overrides
# only those it handles; HubClientDefaults, generated from the Hub's endpoint, logs the rest (Engine/HubConnection.h).
set(ladybird_swiftui_hub_client_endpoint "${CMAKE_BINARY_DIR}/Services/Hub/HubClientEndpoint.h")
set(ladybird_swiftui_hub_client_defaults "${CMAKE_CURRENT_BINARY_DIR}/HubClientDefaults.h")
add_custom_command(
    OUTPUT "${ladybird_swiftui_hub_client_defaults}"
    COMMAND "${CMAKE_COMMAND}" -DINPUT=${ladybird_swiftui_hub_client_endpoint} -DOUTPUT=${ladybird_swiftui_hub_client_defaults}
        -P "${CMAKE_CURRENT_SOURCE_DIR}/Engine/GenerateHubClientDefaults.cmake"
    DEPENDS "${ladybird_swiftui_hub_client_endpoint}" Engine/GenerateHubClientDefaults.cmake
    COMMENT "Generating HubClientDefaults.h"
    VERBATIM
)

add_library(ladybird_swiftui_bridge STATIC
    Bridge/EventLoopImplementationMacOS.mm
    Bridge/LadybirdBridge.mm
    Bridge/InputEvents.mm
    Bridge/LBPageView.mm
    Bridge/LBSession.mm
    Bridge/LBOmnibox.mm
    Bridge/LBSettings.mm
    Bridge/PageContextMenu.mm
    Bridge/PictureInPicture.mm
    Bridge/TaskManager.mm
    Bridge/DebugMenu.mm
    Bridge/LBBookmarks.mm
    Bridge/LBImport.mm
    Engine/WebUIPages.mm
    Bridge/LBTab.mm
    Engine/Clipboard.mm
    Engine/BrowserData.cpp
    Engine/HubConnection.cpp
    Engine/HubLauncher.mm
    Engine/View.mm
    "${ladybird_swiftui_hub_client_defaults}"
)
# NB: The Objective-C++ files use ARC, as the AppKit port did. ARC leaves CoreFoundation objects alone, so the event loop's CFRelease
#     calls still apply.
target_compile_options(ladybird_swiftui_bridge PRIVATE -fobjc-arc)
target_include_directories(ladybird_swiftui_bridge PRIVATE ${LADYBIRD_SOURCE_DIR} ${LADYBIRD_SOURCE_DIR}/Services)
target_link_libraries(ladybird_swiftui_bridge PUBLIC AK LibCore LibIPC LibWebCommon LibWebView ladybird_swiftui_shared hubipc "-framework Foundation" "-framework AppKit" "-framework QuartzCore" "-framework UniformTypeIdentifiers" "-framework IOKit")

# LAD-6: Qt-free files of the Qt frontend, compiled where they are rather than moved, so upstream's fixes to them reach us
# with no merge conflicts. Qt is not on this library's include path, so a file that starts using Qt fails here, loudly.
# Add a file only once a feature needs it, and only if it builds without any other UI/Qt file that uses Qt.
set(ladybird_swiftui_shared_qt_files
    BookmarkStore.cpp
    DownloadPresentation.cpp
    LaunchURLsMacOS.cpp
    SessionHistorySnapshotStorage.cpp
    SessionStore.cpp
    WindowCloseCoordinator.cpp
    # NB: These are built without ARC, as in UI/Qt.
    Conversions.mm
    DictionaryLookup.mm
    ExternalURLHandler.mm
    ScrollbarPreferencesMac.mm
    # NB: These are built with ARC, as in UI/Qt (see the set_source_files_properties below).
    CaptureAuthorizerMacOS.mm
    DefaultBrowserMacOS.mm
    PlatformColorsMac.mm
    LadybirdAccessibilityElement.mm
    SpellCheckerMac.mm
)
list(TRANSFORM ladybird_swiftui_shared_qt_files PREPEND "${LADYBIRD_SOURCE_DIR}/UI/Qt/")
# NB: Keep this list as UI/Qt/CMakeLists.txt has it: a file written for ARC leaks or crashes without it.
set_source_files_properties("${LADYBIRD_SOURCE_DIR}/UI/Qt/CaptureAuthorizerMacOS.mm" "${LADYBIRD_SOURCE_DIR}/UI/Qt/DefaultBrowserMacOS.mm" "${LADYBIRD_SOURCE_DIR}/UI/Qt/PlatformColorsMac.mm" "${LADYBIRD_SOURCE_DIR}/UI/Qt/SpellCheckerMac.mm" "${LADYBIRD_SOURCE_DIR}/UI/Qt/TranslatorMac.mm" "${LADYBIRD_SOURCE_DIR}/UI/Qt/LadybirdAccessibilityElement.mm" PROPERTIES COMPILE_FLAGS "-fobjc-arc")
add_library(ladybird_swiftui_shared STATIC ${ladybird_swiftui_shared_qt_files})
target_include_directories(ladybird_swiftui_shared PUBLIC ${LADYBIRD_SOURCE_DIR} ${LADYBIRD_SOURCE_DIR}/Services)
# NB: As for the Qt UI (UI/CMakeLists.txt): on macOS the Hub is a process of its own, which the UI reaches only by IPC.
target_compile_definitions(ladybird_swiftui_shared PUBLIC LADYBIRD_HUB_IN_OWN_PROCESS)
target_link_libraries(ladybird_swiftui_shared PUBLIC
    AK LibCore LibDatabase LibFileSystem LibGfx LibIPC LibThreading LibURL LibWebView hubipc
    "-framework AVFoundation" "-framework Carbon" "-framework Cocoa")

set(ladybird_swiftui_bundle_dir "${CMAKE_RUNTIME_OUTPUT_DIRECTORY}/Spinne.app")

# Swift reads the bridge through its module map, but Ninja doesn't track those headers for Swift sources (and CMake
# ignores OBJECT_DEPENDS for Swift). So an empty generated source, rewritten whenever the bridge's interface changes, is
# an input of the Swift compile and makes it rerun.
set(ladybird_swiftui_bridge_stamp "${CMAKE_CURRENT_BINARY_DIR}/BridgeInterface.swift")
add_custom_command(
    OUTPUT "${ladybird_swiftui_bridge_stamp}"
    COMMAND "${CMAKE_COMMAND}" -E echo "// Generated: rewritten when the bridge's headers or Bridge/module.modulemap change." > "${ladybird_swiftui_bridge_stamp}"
    DEPENDS Bridge/LadybirdBridge.h Bridge/LBSession.h Bridge/module.modulemap
    VERBATIM
)

add_executable(ladybird_swiftui
    App/LadybirdApp.swift
    App/Welcome.swift
    App/WelcomeSteps.swift
    App/WindowModel.swift
    App/BrowserWindowView.swift
    App/TabModel.swift
    App/PageView.swift
    App/SidebarStore.swift
    App/Spaces.swift
    App/ThemePicker.swift
    App/SpaceCreation.swift
    App/SpinneStyle.swift
    App/SettingsWindow.swift
    App/LibraryWindows.swift
    App/TabFolders.swift
    App/SidebarMenu.swift
    App/SplitView.swift
    App/ContentBlocking.swift
    App/PageDialogs.swift
    App/AddressSuggestions.swift
    App/BrowserCommands.swift
    App/SiteRules.swift
    App/Containers.swift
    App/BrowserImport.swift
    App/Importer.swift
    App/ImportView.swift
    App/Passwords.swift
    App/PasswordStore.swift
    App/CommandBar.swift
    App/CommandBarRanking.swift
    App/FindBar.swift
    App/DownloadsButton.swift
    App/Bookmarks.swift
    App/PermissionPrompt.swift
    App/PasskeyPrompt.swift
    App/TaskManager.swift
    App/DebugMenu.swift
    # NB: Qt's bridge to Apple's Translation framework, which has no Objective-C API. Its classes are TranslatorMac.mm's.
    ${LADYBIRD_SOURCE_DIR}/UI/Qt/TranslationServiceMac.swift
    # NB: Its Objective-C++ half, here with the Swift classes it uses rather than in ladybird_swiftui_shared, so that
    #     the libraries link without the app. App/PlatformTranslator.mm gives it to the bridge.
    ${LADYBIRD_SOURCE_DIR}/UI/Qt/TranslatorMac.mm
    App/PlatformTranslator.mm
    "${ladybird_swiftui_bridge_stamp}"
)
set_target_properties(ladybird_swiftui PROPERTIES
    OUTPUT_NAME "Spinne"
    RUNTIME_OUTPUT_DIRECTORY "${ladybird_swiftui_bundle_dir}/Contents/MacOS"
    # The engine's libraries live in Build/<preset>/lib, which the bundle reaches through its Contents/lib link.
    BUILD_RPATH "@executable_path/../lib"
)
target_compile_options(ladybird_swiftui PRIVATE
    "$<$<COMPILE_LANGUAGE:Swift>:SHELL:-I ${CMAKE_CURRENT_SOURCE_DIR}/Bridge>"
)
# NB: Built with ARC, as in UI/Qt.
set_source_files_properties("${LADYBIRD_SOURCE_DIR}/UI/Qt/TranslatorMac.mm" App/PlatformTranslator.mm PROPERTIES COMPILE_FLAGS "-fobjc-arc")
target_link_libraries(ladybird_swiftui PRIVATE ladybird_swiftui_bridge "-framework SwiftUI" "-framework AppKit" "-framework NaturalLanguage" "-framework Security" "-framework LocalAuthentication")
# NB: The Translation framework only exists from macOS 15, and the browser runs on older versions without it.
target_link_options(ladybird_swiftui PRIVATE "LINKER:-weak_framework,Translation")

# The bundle's Info.plist.
# NB: The build is the development copy, with an identity of its own: its settings, saved windows, permissions and
#     passkeys never touch those of the Spinne the user installed, which Scripts/install-spinne.sh makes
#     org.spinne.Spinne, with the "Spinne Passkeys" keychain service.
set(LADYBIRD_SWIFTUI_BUNDLE_IDENTIFIER "org.spinne.Spinne.Development")
set(LADYBIRD_SWIFTUI_PASSKEY_KEYCHAIN_SERVICE "Spinne Passkeys (Development)")
set(ladybird_swiftui_info_plist "${CMAKE_CURRENT_BINARY_DIR}/Info.plist")
configure_file("${CMAKE_CURRENT_SOURCE_DIR}/Info.plist" "${ladybird_swiftui_info_plist}")
set_property(TARGET ladybird_swiftui APPEND PROPERTY LINK_DEPENDS "${ladybird_swiftui_info_plist}")

set(ladybird_swiftui_macos_dir "${ladybird_swiftui_bundle_dir}/Contents/MacOS")
set(ladybird_swiftui_resources_dir "${ladybird_swiftui_bundle_dir}/Contents/Resources")

# The icon is made after linking, so a changed icon relinks the app.
set(ladybird_swiftui_icon_images)
foreach (size IN ITEMS 16 32 128 256 512)
    list(APPEND ladybird_swiftui_icon_images
        "${CMAKE_CURRENT_SOURCE_DIR}/Icon/Spinne.iconset/icon_${size}x${size}.png"
        "${CMAKE_CURRENT_SOURCE_DIR}/Icon/Spinne.iconset/icon_${size}x${size}@2x.png")
endforeach()
set_property(TARGET ladybird_swiftui APPEND PROPERTY LINK_DEPENDS ${ladybird_swiftui_icon_images})

add_custom_command(TARGET ladybird_swiftui POST_BUILD
    # NB: The Swift driver leaves a dependency file and the debug symbols next to the executable when it links. Neither
    #     belongs in a bundle: the dependency file goes, and the symbols move out next to the bundle, where lldb and
    #     crash reports still find them by UUID.
    COMMAND "${CMAKE_COMMAND}" -E rm -f "${ladybird_swiftui_macos_dir}/main.d"
    COMMAND "${CMAKE_COMMAND}" -E rm -rf "${CMAKE_RUNTIME_OUTPUT_DIRECTORY}/Spinne.dSYM"
    COMMAND "${CMAKE_COMMAND}" -E rename "${ladybird_swiftui_macos_dir}/Spinne.dSYM" "${CMAKE_RUNTIME_OUTPUT_DIRECTORY}/Spinne.dSYM"
    COMMAND "${CMAKE_COMMAND}" -E copy_if_different "${ladybird_swiftui_info_plist}" "${ladybird_swiftui_bundle_dir}/Contents/Info.plist"
    # NB: Like the Qt bundle, the bundle reaches the engine's libraries in the build directory through this link, which
    #     makes it not relocatable. Installing is a later step.
    COMMAND "${CMAKE_COMMAND}" -E create_symlink "${CMAKE_LIBRARY_OUTPUT_DIRECTORY}" "${ladybird_swiftui_bundle_dir}/Contents/lib"
    COMMAND "${CMAKE_COMMAND}" -E make_directory "${ladybird_swiftui_resources_dir}"
    # Spinne's own icon (UI/SwiftUI/Icon, drawn by Scripts/make-icon.sh), not Ladybird's.
    COMMAND iconutil --convert icns "${CMAKE_CURRENT_SOURCE_DIR}/Icon/Spinne.iconset" --output "${ladybird_swiftui_resources_dir}/app_icon.icns"
    VERBATIM
)

# The bundle holds its own copies of the helper processes. The engine finds them next to the running executable
# (WebView::get_paths_for_helper_process). Each copy is redone whenever its helper is rebuilt. The helpers are already
# signed with their own entitlements when they link, and copying keeps their signatures.
# A signing identity of this machine's keychain, for a build whose permissions macOS keeps from one build to the next.
# With the ad-hoc signature ("-"), each build is a new app to macOS, which asks again for what it allowed the last one,
# as for the Downloads folder, and a prompt that no one answers stops downloads in a background run.
set(LADYBIRD_SWIFTUI_CODESIGN_IDENTITY "-" CACHE STRING "Identity to sign Spinne.app with, or - for ad-hoc")
set(ladybird_swiftui_helper_copies)
foreach (helper IN LISTS ladybird_helper_processes)
    # NB: With an identity, each helper's copy is signed with it too, keeping its own entitlements and hardened runtime:
    #     the Hub keeps the browser's keychain items, which a helper of another identity can't use without asking.
    set(helper_resign_command "")
    if (NOT LADYBIRD_SWIFTUI_CODESIGN_IDENTITY STREQUAL "-")
        set(helper_resign_command COMMAND codesign -s "${LADYBIRD_SWIFTUI_CODESIGN_IDENTITY}" -f --preserve-metadata=entitlements,flags "${ladybird_swiftui_macos_dir}/$<TARGET_FILE_NAME:${helper}>")
    endif()
    set(helper_copy "${ladybird_swiftui_macos_dir}/$<TARGET_FILE_NAME:${helper}>")
    add_custom_command(
        OUTPUT "${CMAKE_CURRENT_BINARY_DIR}/helper_copies/${helper}.copied"
        COMMAND "${CMAKE_COMMAND}" -E make_directory "${ladybird_swiftui_macos_dir}"
        COMMAND "${CMAKE_COMMAND}" -E copy "$<TARGET_FILE:${helper}>" "${helper_copy}"
        ${helper_resign_command}
        COMMAND "${CMAKE_COMMAND}" -E make_directory "${CMAKE_CURRENT_BINARY_DIR}/helper_copies"
        COMMAND "${CMAKE_COMMAND}" -E touch "${CMAKE_CURRENT_BINARY_DIR}/helper_copies/${helper}.copied"
        DEPENDS ${helper}
        COMMENT "Copying ${helper} into Spinne.app"
        VERBATIM
    )
    # NB: The build tracks each copy through a marker outside the bundle, so nothing extra ends up sealed in it.
    list(APPEND ladybird_swiftui_helper_copies "${CMAKE_CURRENT_BINARY_DIR}/helper_copies/${helper}.copied")
endforeach()

# The bundle holds its own copy of the resources too (fonts, themes, icons, internal pages). The engine loads them from
# the bundle's Contents/Resources (WebView::platform_init).
get_property(ladybird_resource_outputs_before GLOBAL PROPERTY LADYBIRD_RESOURCE_OUTPUTS)
copy_resources_to_build("${ladybird_swiftui_resources_dir}" ladybird_swiftui)
get_property(ladybird_resource_outputs_after GLOBAL PROPERTY LADYBIRD_RESOURCE_OUTPUTS)
set(ladybird_swiftui_resource_outputs ${ladybird_resource_outputs_after})
if (ladybird_resource_outputs_before)
    list(REMOVE_ITEM ladybird_swiftui_resource_outputs ${ladybird_resource_outputs_before})
endif()

# Sign the whole bundle once everything is in place, with the same entitlements as the Qt browser (camera, microphone,
# Bluetooth, location). Signing is the app target's own last step, as for the Qt bundle, so building ladybird_swiftui
# alone leaves a valid bundle. A changed helper copy or resource relinks the app, which signs the bundle again.
add_custom_target(ladybird_swiftui_bundle_contents DEPENDS ${ladybird_swiftui_helper_copies} ${ladybird_swiftui_resource_outputs})
add_dependencies(ladybird_swiftui ladybird_swiftui_bundle_contents)
set_property(TARGET ladybird_swiftui APPEND PROPERTY LINK_DEPENDS
    ${ladybird_swiftui_helper_copies} ${ladybird_swiftui_resource_outputs} "${LADYBIRD_ENTITLEMENTS_FILE}")
ladybird_codesign_command(ladybird_swiftui_codesign_command ladybird-swiftui-bundle --entitlements "${LADYBIRD_ENTITLEMENTS_FILE}" -v "${ladybird_swiftui_bundle_dir}")
if (NOT LADYBIRD_SWIFTUI_CODESIGN_IDENTITY STREQUAL "-")
    list(FIND ladybird_swiftui_codesign_command "-s" ladybird_swiftui_identity_index)
    math(EXPR ladybird_swiftui_identity_index "${ladybird_swiftui_identity_index} + 1")
    list(REMOVE_AT ladybird_swiftui_codesign_command ${ladybird_swiftui_identity_index})
    list(INSERT ladybird_swiftui_codesign_command ${ladybird_swiftui_identity_index} "${LADYBIRD_SWIFTUI_CODESIGN_IDENTITY}")
endif()
# NB: POST_BUILD commands run in the order they are added, so this runs after the bundle layout steps above.
add_custom_command(TARGET ladybird_swiftui POST_BUILD
    COMMAND ${ladybird_swiftui_codesign_command}
    COMMENT "Signing Spinne.app"
    VERBATIM
)
# NB: Kept as a name for "the whole bundle", which scripts and run-swiftui use.
add_custom_target(sign_ladybird_swiftui_bundle DEPENDS ladybird_swiftui)

add_custom_target(run-swiftui
    COMMAND open -W --stdout "/dev/stdout" --stderr "/dev/stderr" "${ladybird_swiftui_bundle_dir}"
    USES_TERMINAL
    VERBATIM
)
add_dependencies(run-swiftui sign_ladybird_swiftui_bundle)

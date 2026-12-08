# FORK: Tests for the SwiftUI frontend's engine side (UI/SwiftUI/Bridge). Restored from the AppKit port's tests, which
# upstream removed in commit 6fede798.

add_library(SwiftUIEventLoopTestMain OBJECT
    SwiftUIEventLoopTestMain.mm
    "${LADYBIRD_SOURCE_DIR}/Libraries/LibTest/AssertionHandler.cpp"
)
target_compile_options(SwiftUIEventLoopTestMain PRIVATE -fobjc-arc)
target_link_libraries(SwiftUIEventLoopTestMain PRIVATE AK LibCore LibTest "-framework Cocoa")

ladybird_test("TestEventLoopImplementation.cpp" UI/SwiftUI
    CUSTOM_MAIN "$<TARGET_OBJECTS:SwiftUIEventLoopTestMain>"
    NAME TestSwiftUIEventLoopImplementation
    LIBS LibThreading
)
target_sources(TestSwiftUIEventLoopImplementation PRIVATE "${LADYBIRD_SOURCE_DIR}/UI/SwiftUI/Bridge/EventLoopImplementationMacOS.mm")
set_source_files_properties("${LADYBIRD_SOURCE_DIR}/UI/SwiftUI/Bridge/EventLoopImplementationMacOS.mm"
    TARGET_DIRECTORY TestSwiftUIEventLoopImplementation PROPERTIES COMPILE_OPTIONS "-fobjc-arc")
target_link_libraries(TestSwiftUIEventLoopImplementation PRIVATE "-framework Cocoa")

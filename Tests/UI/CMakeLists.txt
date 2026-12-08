add_subdirectory(Qt)

# FORK: The SwiftUI frontend's tests, built when the frontend is. NB: Tests/ is configured before UI/, which declares
#       LADYBIRD_ENABLE_SWIFTUI (ON by default), so on a fresh configure the option is not defined here yet.
if (APPLE AND (LADYBIRD_ENABLE_SWIFTUI OR NOT DEFINED LADYBIRD_ENABLE_SWIFTUI))
    add_subdirectory(SwiftUI)
endif()

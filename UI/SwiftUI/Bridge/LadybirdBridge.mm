/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <AK/ByteString.h>
#include <AK/OwnPtr.h>
#include <LibCore/EventLoop.h>
#include <LibCore/System.h>
#include <LibCore/Timer.h>
#include <LibWebCommon/WebView/Utilities.h>

#include "EventLoopImplementationMacOS.h"

#import "LadybirdBridge.h"

// The main thread's Core::EventLoop. It never runs exec(): AppKit runs the main run loop, and the loop's timers,
// notifiers and deferred work are sources on that run loop.
static OwnPtr<Core::EventLoop> s_main_event_loop;
static RefPtr<Core::Timer> s_heartbeat_timer;

static NSString* to_ns_string(ByteString const& string)
{
    return [[NSString alloc] initWithBytes:string.characters() length:string.length() encoding:NSUTF8StringEncoding];
}

static ByteString to_byte_string(NSString* string)
{
    return ByteString { string.UTF8String };
}

@implementation LBEnvironment

+ (void)initializePlatform
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        VERIFY([NSThread isMainThread]);
        WebView::platform_init();

        Core::EventLoopManager::install(*new Ladybird::EventLoopManagerMacOS);
        s_main_event_loop = make<Core::EventLoop>();
        static_cast<Ladybird::EventLoopImplementationMacOS&>(s_main_event_loop->impl()).set_main_loop();
    });
}

+ (void)startHeartbeatWithInterval:(NSTimeInterval)interval handler:(void (^)(NSInteger count))handler
{
    VERIFY(s_main_event_loop);
    auto milliseconds = static_cast<i64>(interval * 1000);
    s_heartbeat_timer = Core::Timer::create_repeating(AK::Duration::from_milliseconds(milliseconds), [handler, count = static_cast<NSInteger>(0)]() mutable {
        handler(++count);
    });
    s_heartbeat_timer->start();
}

+ (nullable NSString*)pathForHelperProcess:(NSString*)name
{
    // A helper is a single file next to the executable. An empty name would find the directory itself, and a name with
    // a slash could reach outside it.
    if (name.length == 0 || [name containsString:@"/"])
        return nil;

    auto paths = WebView::get_paths_for_helper_process(to_byte_string(name));
    if (paths.is_error())
        return nil;

    for (auto const& path : paths.value()) {
        // NB: access() alone also accepts directories, which can't be run.
        auto status = Core::System::stat(path);
        if (status.is_error() || !S_ISREG(status.value().st_mode))
            continue;
        if (!Core::System::access(path, X_OK).is_error())
            return to_ns_string(path);
    }
    return nil;
}

+ (NSString*)resourceRoot
{
    return to_ns_string(WebView::s_ladybird_resource_root);
}

@end

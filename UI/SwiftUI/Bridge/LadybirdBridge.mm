/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <AK/ByteString.h>
#include <LibCore/System.h>
#include <LibWebCommon/WebView/Utilities.h>

#import "LadybirdBridge.h"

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
        WebView::platform_init();
    });
}

+ (nullable NSString*)pathForHelperProcess:(NSString*)name
{
    auto paths = WebView::get_paths_for_helper_process(to_byte_string(name));
    if (paths.is_error())
        return nil;

    for (auto const& path : paths.value()) {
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

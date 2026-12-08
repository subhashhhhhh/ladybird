/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <LibWebCommon/Loader/NavigatorCompatibilityMode.h>
#include <LibWebCommon/Loader/UserAgent.h>
#include <LibWebView/Settings.h>
#include <LibWebView/StringConversionsMacOS.h>
#include <LibWebView/UserAgent.h>
#include <UI/SwiftUI/Engine/HubConnection.h>

#import "LadybirdBridge.h"

// The Debug menu (LAD-45), as the Qt frontend's Application::create_debug_actions() makes it.

static Ladybird::SwiftUIHubConnection* hub()
{
    return Ladybird::SwiftUIHubConnection::the_if_connected();
}

@implementation LBDebugMenu

static void (^s_on_settings_change)(void);

+ (void (^)(void))onSettingsChange
{
    return s_on_settings_change;
}

+ (void)setOnSettingsChange:(void (^)(void))onSettingsChange
{
    s_on_settings_change = [onSettingsChange copy];
    if (auto* connection = hub()) {
        connection->on_settings_change = [] {
            if (s_on_settings_change)
                s_on_settings_change();
        };
    }
}

+ (BOOL)isShown
{
    auto* connection = hub();
    auto const* settings = connection ? connection->settings() : nullptr;
    return settings && settings->config_variable_as_bool(WebView::ConfigVariableID::ShowAdvancedDebugMenu);
}

+ (BOOL)showsTabPerformanceMonitor
{
    auto* connection = hub();
    auto const* settings = connection ? connection->settings() : nullptr;
    return settings && settings->config_variable_as_bool(WebView::ConfigVariableID::ShowTabPerformanceMonitor);
}

// NB: The Hub's monitor watches this setting, and sends each tab's numbers while it's on.
+ (void)setShowsTabPerformanceMonitor:(BOOL)shows
{
    if (auto* connection = hub(); connection && connection->mutable_settings())
        connection->mutable_settings()->set_config_variable(WebView::ConfigVariableID::ShowTabPerformanceMonitor, JsonValue { static_cast<bool>(shows) });
}

+ (void)setShowsLineBoxBorders:(BOOL)shows
{
    if (auto* connection = hub())
        connection->async_set_shows_line_box_borders(shows);
}

+ (void)setShowsCaretHitTestOverlay:(BOOL)shows
{
    if (auto* connection = hub())
        connection->async_set_shows_caret_hit_test_debug_overlay(shows);
}

+ (void)setShowsCompositorLayers:(BOOL)shows
{
    if (auto* connection = hub())
        connection->async_set_shows_compositor_layers(shows);
}

+ (void)dumpCookies
{
    if (auto* connection = hub())
        connection->async_dump_cookies();
}

+ (void)crashCompositorProcess
{
    if (auto* connection = hub())
        connection->async_crash_compositor_process();
}

+ (NSArray<NSString*>*)userAgentNames
{
    auto* names = [NSMutableArray array];
    for (auto const& user_agent : WebView::user_agents)
        [names addObject:WebView::string_to_ns_string(user_agent.key)];
    return names;
}

+ (void)setUserAgentNamed:(nullable NSString*)name
{
    auto* connection = hub();
    if (!connection)
        return;
    if (!name) {
        connection->async_set_user_agent_string(Web::default_user_agent);
        return;
    }
    auto key = WebView::ns_string_to_string(name);
    if (auto user_agent = WebView::user_agents.get(key); user_agent.has_value())
        connection->async_set_user_agent_string(*user_agent);
}

+ (void)setNavigatorCompatibilityMode:(NSInteger)mode
{
    auto* connection = hub();
    if (!connection)
        return;
    switch (mode) {
    case 1:
        connection->async_set_navigator_compatibility_mode(Web::NavigatorCompatibilityMode::Gecko);
        break;
    case 2:
        connection->async_set_navigator_compatibility_mode(Web::NavigatorCompatibilityMode::WebKit);
        break;
    default:
        connection->async_set_navigator_compatibility_mode(Web::NavigatorCompatibilityMode::Chrome);
        break;
    }
}

+ (void)setScriptingEnabled:(BOOL)enabled
{
    if (auto* connection = hub())
        connection->async_set_scripting_enabled(enabled);
}

+ (void)setBlocksPopUps:(BOOL)blocks
{
    if (auto* connection = hub())
        connection->async_set_blocks_pop_ups(blocks);
}

@end

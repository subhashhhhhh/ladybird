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

// The compositor's layers (LAD-45), worded as the Qt frontend's CompositorLayersWindow words them.

static NSString* ns(String const& string)
{
    return WebView::string_to_ns_string(string);
}

static NSString* name_of_node(Compositing::CompositorLayerNodeDescription const& node)
{
    return [NSString stringWithFormat:@"%c%u", node.kind == Compositing::VisualContextNodeKind::Spatial ? 's' : 'e', node.index];
}

@interface LBCompositorLayer ()
@property (readwrite) uint64_t layerID;
@property (readwrite) NSInteger position;
@property (readwrite, copy) NSString* number;
@property (readwrite, copy) NSString* name;
@property (readwrite, copy) NSString* rasterSpace;
@property (readwrite, copy) NSString* elements;
@property (readwrite, copy) NSString* nodes;
@property (readwrite, copy) NSString* holds;
@property (readwrite, copy) NSString* shownByWindowServer;
@property (readwrite) uint64_t tilesRasteredSinceReset;
@property (readwrite, copy) NSString* rasterCausesSinceReset;
@property (readwrite) uint32_t outlineRGB;
@property (readwrite) BOOL hidden;
@property (readwrite, copy) NSString* placement;
@property (readwrite, copy) NSArray<NSString*>* notes;
@end

@implementation LBCompositorLayer
@end

@interface LBCompositorTileHighlight ()
@property (readwrite, copy) NSString* rasterCause;
@property (readwrite) uint32_t rgb;
@end

@implementation LBCompositorTileHighlight
@end

@interface LBCompositorLayers ()
@property (readwrite, copy) NSArray<LBCompositorLayer*>* layers;
@property (readwrite, copy) NSArray<NSString*>* notes;
@property (readwrite, copy) NSString* summaryOfLastFrame;
@property (readwrite, copy) NSString* summarySinceReset;
@property (readwrite, copy) NSArray<LBCompositorTileHighlight*>* tileHighlights;
@end

@implementation LBCompositorLayers

- (instancetype)initWithDescription:(Compositing::CompositorLayersDescription const&)description
{
    if (!(self = [super init]))
        return nil;
    auto* notes = [NSMutableArray<NSString*> array];
    for (auto const& note : description.notes)
        [notes addObject:ns(note)];
    _notes = notes;

    auto* layers = [NSMutableArray<LBCompositorLayer*> array];
    NSInteger position = 0;
    for (auto const& layer : description.layers) {
        auto* item = [LBCompositorLayer new];
        item.layerID = layer.id;
        item.position = position++;
        item.number = [NSString stringWithFormat:@"L%u", layer.index];
        item.name = ns(layer.name);
        item.rasterSpace = ns(layer.raster_space);
        auto* elements = [NSMutableArray<NSString*> array];
        auto* node_lines = [NSMutableArray<NSString*> array];
        auto* layer_notes = [NSMutableArray<NSString*> array];
        for (auto const& node : layer.nodes) {
            auto* element = ns(node.element);
            if (element.length && ![elements containsObject:element])
                [elements addObject:element];
            [node_lines addObject:[NSString stringWithFormat:@"%@: %@", name_of_node(node), element.length ? element : @"no live element"]];
            // A note mentions a node by its name as a word.
            auto* pattern = [NSString stringWithFormat:@"\\b%@\\b", name_of_node(node)];
            for (NSString* note in notes) {
                if ([note rangeOfString:pattern options:NSRegularExpressionSearch].location != NSNotFound && ![layer_notes containsObject:note])
                    [layer_notes addObject:note];
            }
        }
        item.elements = [elements componentsJoinedByString:@", "];
        item.nodes = [node_lines componentsJoinedByString:@"\n"];
        item.notes = layer_notes;
        item.holds = ns(layer.details);
        item.shownByWindowServer = layer.why_window_server_does_not_show_it.has_value()
            ? [@"No: " stringByAppendingString:ns(*layer.why_window_server_does_not_show_it)]
            : @"Yes";
        item.tilesRasteredSinceReset = layer.tiles_rastered_since_reset;
        item.rasterCausesSinceReset = ns(layer.raster_causes_since_reset);
        item.outlineRGB = layer.rgb_of_outline;
        item.hidden = layer.hidden;
        auto rect = layer.visible_rect_in_viewport;
        item.placement = rect.is_empty()
            ? @"Not shown in the viewport"
            : [NSString stringWithFormat:@"Shown at %d,%d %dx%d in device pixels", rect.x(), rect.y(), rect.width(), rect.height()];
        [layers addObject:item];
    }
    _layers = layers;
    _summaryOfLastFrame = ns(description.summary_of_last_frame);
    _summarySinceReset = ns(description.summary_since_reset);
    auto* highlights = [NSMutableArray<LBCompositorTileHighlight*> array];
    for (auto const& highlight : description.tile_highlights) {
        auto* item = [LBCompositorTileHighlight new];
        item.rasterCause = ns(highlight.raster_cause);
        item.rgb = highlight.rgb;
        [highlights addObject:item];
    }
    _tileHighlights = highlights;
    return self;
}

@end

/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <LibWebCommon/HTML/AutoplayPolicy.h>
#include <LibWebCommon/Permissions/Permissions.h>
#include <LibWebView/Settings.h>
#include <LibWebView/StringConversionsMacOS.h>
#include <UI/SwiftUI/Engine/HubConnection.h>

#import "LadybirdBridge.h"

// The engine's settings for Spinne's Settings window (LAD-72): read from the Hub's copy, and changed through it, which
// saves them as about:settings' changes are.

static WebView::Settings const* settings()
{
    auto* hub = Ladybird::SwiftUIHubConnection::the_if_connected();
    return hub ? hub->settings() : nullptr;
}

static WebView::Settings* mutable_settings()
{
    auto* hub = Ladybird::SwiftUIHubConnection::the_if_connected();
    return hub ? hub->mutable_settings() : nullptr;
}

static NSString* ns_string(StringView view)
{
    return [[NSString alloc] initWithBytes:view.characters_without_null_termination() length:view.length() encoding:NSUTF8StringEncoding] ?: @"";
}

static Optional<Web::Permissions::PermissionName> permission_named(NSString* name)
{
    if ([name isEqualToString:@"camera"])
        return Web::Permissions::PermissionName::Camera;
    if ([name isEqualToString:@"geolocation"])
        return Web::Permissions::PermissionName::Geolocation;
    if ([name isEqualToString:@"microphone"])
        return Web::Permissions::PermissionName::Microphone;
    if ([name isEqualToString:@"notifications"])
        return Web::Permissions::PermissionName::Notifications;
    return {};
}

@implementation LBBlockerList

- (instancetype)initWithList:(WebView::ContentBlockerList const&)list
{
    if (!(self = [super init]))
        return nil;
    _identifier = ns_string(list.identifier);
    _name = ns_string(list.name);
    _detail = ns_string(list.description);
    _enabled = list.enabled;
    _builtIn = list.built_in;
    return self;
}

@end

@implementation LBSettings

+ (BOOL)restoresPreviousSession
{
    auto const* s = settings();
    return s && s->restore_previous_session();
}

+ (void)setRestoresPreviousSession:(BOOL)value
{
    if (auto* s = mutable_settings())
        s->set_restore_previous_session(value);
}

+ (double)defaultZoom
{
    auto const* s = settings();
    return s ? s->content_settings().default_zoom_level_factor : 1;
}

+ (void)setDefaultZoom:(double)value
{
    auto* s = mutable_settings();
    if (!s)
        return;
    auto content = s->content_settings();
    content.default_zoom_level_factor = value;
    s->set_content_settings(move(content));
}

+ (NSInteger)websiteColorScheme
{
    auto const* s = settings();
    return s ? static_cast<NSInteger>(s->appearance().website_color_scheme) : 0;
}

+ (void)setWebsiteColorScheme:(NSInteger)value
{
    auto* s = mutable_settings();
    if (!s || value < 0 || value > 2)
        return;
    auto appearance = s->appearance();
    appearance.website_color_scheme = static_cast<WebView::ThemePreference>(value);
    s->set_appearance(appearance);
}

+ (BOOL)globalPrivacyControl
{
    auto const* s = settings();
    return s && s->global_privacy_control() == WebView::GlobalPrivacyControl::Yes;
}

+ (void)setGlobalPrivacyControl:(BOOL)value
{
    if (auto* s = mutable_settings())
        s->set_global_privacy_control(value ? WebView::GlobalPrivacyControl::Yes : WebView::GlobalPrivacyControl::No);
}

+ (NSInteger)autoplayPolicy
{
    auto const* s = settings();
    return s ? static_cast<NSInteger>(s->autoplay_settings().policy) : 1;
}

+ (void)setAutoplayPolicy:(NSInteger)value
{
    auto* s = mutable_settings();
    if (!s || value < 0 || value > 2)
        return;
    s->set_autoplay_policy(static_cast<Web::HTML::AutoplayPolicy>(value));
}

+ (BOOL)sitesMayAskFor:(NSString*)permission
{
    auto const* s = settings();
    auto name = permission_named(permission);
    return !s || !name.has_value() || s->permission_policy(*name) == WebView::PermissionPolicy::Ask;
}

+ (void)setSitesMayAsk:(BOOL)mayAsk for:(NSString*)permission
{
    auto* s = mutable_settings();
    auto name = permission_named(permission);
    if (s && name.has_value())
        s->set_permission_policy(*name, mayAsk ? WebView::PermissionPolicy::Ask : WebView::PermissionPolicy::Block);
}

+ (BOOL)contentBlockerEnabled
{
    auto const* s = settings();
    return s && s->content_blocker_enabled();
}

+ (void)setContentBlockerEnabled:(BOOL)value
{
    if (auto* s = mutable_settings())
        s->set_content_blocker_enabled(value);
}

+ (NSArray<LBBlockerList*>*)blockerLists
{
    NSMutableArray* lists = [NSMutableArray array];
    if (auto const* s = settings()) {
        for (auto const& list : s->content_blocker_lists())
            [lists addObject:[[LBBlockerList alloc] initWithList:list]];
    }
    return lists;
}

+ (void)setBlockerList:(NSString*)identifier enabled:(BOOL)enabled
{
    if (auto* s = mutable_settings())
        s->set_content_blocker_list_enabled(WebView::ns_string_to_string(identifier), enabled);
}

+ (BOOL)filterListUpdatesEnabled
{
    auto const* s = settings();
    return s && s->filter_list_updates_enabled();
}

+ (void)setFilterListUpdatesEnabled:(BOOL)value
{
    if (auto* s = mutable_settings())
        s->set_filter_list_updates_enabled(value);
}

+ (BOOL)backgroundNetworkingEnabled
{
    auto const* s = settings();
    return s && s->background_networking_enabled();
}

+ (void)setBackgroundNetworkingEnabled:(BOOL)value
{
    if (auto* s = mutable_settings())
        s->set_background_networking_enabled(value);
}

+ (BOOL)asksToSendCrashReports
{
    auto const* s = settings();
    return !s || s->crash_report_sending() == WebView::CrashReportSending::AskMe;
}

+ (void)setAsksToSendCrashReports:(BOOL)value
{
    if (auto* s = mutable_settings())
        s->set_crash_report_sending(value ? WebView::CrashReportSending::AskMe : WebView::CrashReportSending::NeverSend);
}

+ (NSArray<NSString*>*)languages
{
    NSMutableArray* languages = [NSMutableArray array];
    if (auto const* s = settings()) {
        for (auto const& language : s->languages())
            [languages addObject:ns_string(language)];
    }
    return languages;
}

+ (BOOL)translationPrefersHigherQuality
{
    auto const* s = settings();
    return s && s->translation_prefers_higher_quality();
}

+ (void)setTranslationPrefersHigherQuality:(BOOL)value
{
    if (auto* s = mutable_settings())
        s->set_translation_prefers_higher_quality(value);
}

+ (NSInteger)discardHiddenTabsAfterMinutes
{
    auto const* s = settings();
    return s ? static_cast<NSInteger>(s->tab_settings().discard_hidden_tabs_after_minutes) : 120;
}

+ (void)setDiscardHiddenTabsAfterMinutes:(NSInteger)value
{
    auto* s = mutable_settings();
    if (!s || value < 0)
        return;
    auto tabs = s->tab_settings();
    tabs.discard_hidden_tabs_after_minutes = static_cast<u32>(value);
    s->set_tab_settings(move(tabs));
}

@end

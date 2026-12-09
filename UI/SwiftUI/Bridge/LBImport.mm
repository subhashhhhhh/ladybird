/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <AK/JsonArray.h>
#include <AK/JsonParser.h>
#include <AK/JsonValue.h>
#include <LibDatabase/Database.h>
#include <LibURL/Parser.h>
#include <LibWebView/HistoryVisitTransition.h>
#include <LibHTTP/Cookie/Cookie.h>
#include <UI/SwiftUI/Engine/BrowserData.h>
#include <UI/SwiftUI/Engine/HubConnection.h>

#import "LadybirdBridge.h"

using Ladybird::BrowserData;

static String string_from_ns_string(NSString* string)
{
    auto const* utf8 = string.UTF8String ?: "";
    return MUST(String::from_utf8(StringView { utf8, strlen(utf8) }));
}

@implementation LBImportedCookie
@end

@implementation LBImport

+ (NSInteger)importCookies:(NSArray<LBImportedCookie*>*)cookies container:(NSString*)containerID
{
    auto* hub = Ladybird::SwiftUIHubConnection::the_if_connected();
    if (!hub)
        return 0;
    auto to_time = [](NSDate* date) {
        return UnixDateTime::from_milliseconds_since_epoch(static_cast<i64>(date.timeIntervalSince1970 * 1000));
    };
    Vector<HTTP::Cookie::Cookie> converted;
    converted.ensure_capacity(cookies.count);
    for (LBImportedCookie* cookie in cookies) {
        HTTP::Cookie::Cookie imported;
        imported.name = string_from_ns_string(cookie.name ?: @"");
        imported.value = string_from_ns_string(cookie.value ?: @"");
        imported.domain = string_from_ns_string(cookie.domain.lowercaseString ?: @"");
        imported.path = string_from_ns_string(cookie.path ?: @"/");
        imported.persistent = cookie.expiry != nil;
        if (cookie.expiry)
            imported.expiry_time = to_time(cookie.expiry);
        if (cookie.creation)
            imported.creation_time = to_time(cookie.creation);
        imported.secure = cookie.secure;
        imported.http_only = cookie.httpOnly;
        imported.host_only = cookie.hostOnly;
        switch (cookie.sameSite) {
        case 1:
            imported.same_site = HTTP::Cookie::SameSite::None;
            break;
        case 2:
            imported.same_site = HTTP::Cookie::SameSite::Lax;
            break;
        case 3:
            imported.same_site = HTTP::Cookie::SameSite::Strict;
            break;
        default:
            imported.same_site = HTTP::Cookie::SameSite::Default;
            break;
        }
        converted.append(move(imported));
    }
    Optional<String> container;
    if (containerID.length > 0)
        container = string_from_ns_string(containerID);
    // NB: The values aren't kept here: the vector goes to the Hub, and is gone after the call.
    return hub->import_cookies(move(converted), move(container));
}

+ (BOOL)importBookmarksJSON:(NSString*)json folderTitle:(NSString*)folderTitle
{
    auto* data = BrowserData::the();
    if (!data)
        return NO;
    auto parsed = JsonValue::from_string(string_from_ns_string(json));
    if (parsed.is_error() || !parsed.value().is_array())
        return NO;
    auto& store = data->bookmark_store();
    auto count_before = store.root_items().size();
    // NB: The store puts what it imports in a folder of its own at the end, named "Imported Bookmarks", and saves once.
    store.import_items(parsed.value().as_array());
    if (store.root_items().size() == count_before)
        return NO;
    auto const& folder = store.root_items().last();
    store.edit_folder(folder.id, string_from_ns_string(folderTitle));
    return YES;
}

+ (NSInteger)importVisitsWithURLs:(NSArray<NSString*>*)urls titles:(NSArray<NSString*>*)titles dates:(NSArray<NSDate*>*)dates
{
    auto* data = BrowserData::the();
    if (!data || urls.count != titles.count || urls.count != dates.count)
        return 0;
    NSInteger imported = 0;
    auto record_all = [&] {
        for (NSUInteger i = 0; i < urls.count; ++i) {
            auto url = URL::Parser::basic_parse(string_from_ns_string(urls[i]));
            if (!url.has_value())
                continue;
            // NB: A page already in the history is left as it is, so that importing again adds what's missing, as
            //     the pages an earlier import's cap left out, without counting any visit twice (LAD-64).
            if (data->history_store().entry_for_url(*url).has_value())
                continue;
            Optional<String> title;
            if (titles[i].length > 0)
                title = string_from_ns_string(titles[i]);
            auto visited_at = UnixDateTime::from_milliseconds_since_epoch(static_cast<i64>(dates[i].timeIntervalSince1970 * 1000));
            data->history_store().record_visit(*url, move(title), visited_at, WebView::HistoryVisitTransition::Other);
            // NB: The history keeps only some addresses (not a browser's own pages, say), and leaves the rest out
            //     without a word; only what it kept is counted.
            if (data->history_store().entry_for_url(*url).has_value())
                ++imported;
            else if ([NSUserDefaults.standardUserDefaults boolForKey:@"LadybirdLogWindows"])
                warnln("Windows: an imported page the history doesn't keep, of scheme {}", url->scheme());
        }
    };
    // NB: In one transaction, the visits are written at once rather than each on its own, many times faster (LAD-64).
    if (auto* database = data->history_database()) {
        auto result = database->transaction([&]() -> ErrorOr<void> {
            record_all();
            return {};
        });
        if (result.is_error())
            dbgln("Importing visits: {}", result.error());
    } else {
        record_all();
    }
    return imported;
}

@end

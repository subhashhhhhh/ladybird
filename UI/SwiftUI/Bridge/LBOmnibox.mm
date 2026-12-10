/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <AK/HashTable.h>
#include <AK/QuickSort.h>
#include <LibURL/Parser.h>
#include <LibWebView/AutocompleteRanker.h>
#include <LibWebView/HistoryStore.h>
#include <LibWebView/Omnibox.h>
#include <LibWebView/SearchEngine.h>
#include <LibWebView/Settings.h>
#include <LibWebView/StringConversionsMacOS.h>
#include <LibWebView/URL.h>
#include <UI/SwiftUI/Engine/BrowserData.h>
#include <UI/SwiftUI/Engine/HubConnection.h>

#import "LadybirdBridge.h"

namespace Ladybird {

// The bookmarks, as the omnibox ranks them: each with the path of folders it's in, as the Qt frontend's Bookmarks.
static void append_autocomplete_bookmarks(Ladybird::BookmarkStore const& store, Vector<WebView::AutocompleteBookmark>& bookmarks, ReadonlySpan<Ladybird::BookmarkItem> items, Optional<String> const& parent_folder)
{
    for (auto const& item : items) {
        if (item.is_bookmark()) {
            auto const& bookmark = item.bookmark();
            bookmarks.append({
                .url = bookmark.url.serialize(URL::ExcludeFragment::Yes),
                .title = bookmark.title,
                .folder = parent_folder,
                .favicon_png = bookmark.favicon_hash.has_value() ? store.favicon_png(*bookmark.favicon_hash) : OptionalNone {},
            });
            continue;
        }
        auto folder = parent_folder;
        if (item.folder().title.has_value() && !item.folder().title->is_empty()) {
            folder = parent_folder.has_value()
                ? MUST(String::formatted("{} / {}", *parent_folder, *item.folder().title))
                : *item.folder().title;
        }
        append_autocomplete_bookmarks(store, bookmarks, item.folder().children, folder);
    }
}

// The address field's suggestions, from the bookmarks, the history and the search engine, as the Qt frontend's
// SuggestionProvider makes them.
class SwiftUISuggestionProvider final : public WebView::OmniboxSuggestionProvider {
public:
    AK_ALLOC_WITH_KMALLOC;

    SwiftUISuggestionProvider(WebView::AutocompleteHost& host, WebView::IsPrivate is_private)
        : m_autocomplete(host, is_private)
    {
        m_autocomplete.on_autocomplete_query_complete = [this](auto query_id, auto suggestions, auto kind) {
            if (on_suggestions)
                on_suggestions(query_id, move(suggestions), kind);
        };
    }

    virtual void query(WebView::AutocompleteQueryID query_id, String query, size_t max_suggestions) override
    {
        Vector<WebView::AutocompleteSuggestion> bookmarks;
        if (auto* data = Ladybird::BrowserData::the()) {
            Vector<WebView::AutocompleteBookmark> all_bookmarks;
            auto const& store = data->bookmark_store();
            append_autocomplete_bookmarks(store, all_bookmarks, store.root_items(), {});
            bookmarks = WebView::rank_bookmark_suggestions(query.bytes_as_string_view().trim_whitespace(), all_bookmarks, WebView::autocomplete_preliminary_limit(max_suggestions));
        }
        m_autocomplete.query_autocomplete_engine(query_id, move(query), max_suggestions, move(bookmarks));
    }

    virtual void cancel() override { m_autocomplete.cancel_pending_query(); }
    virtual void record_engagement(WebView::OmniboxEngagement engagement) override { m_autocomplete.record_engagement(move(engagement)); }

private:
    WebView::Autocomplete m_autocomplete;
};

}

static NSString* ns_string(String const& string)
{
    return string.is_empty() ? @"" : WebView::string_to_ns_string(string);
}

static String ak_string(NSString* string)
{
    return string.length == 0 ? String {} : WebView::ns_string_to_string(string);
}

@interface LBSuggestion ()
- (instancetype)initWithSuggestion:(WebView::AutocompleteSuggestion const&)suggestion;
@end

@implementation LBSuggestion

- (instancetype)initWithSuggestion:(WebView::AutocompleteSuggestion const&)suggestion
{
    if (!(self = [super init]))
        return nil;
    using Source = WebView::AutocompleteSuggestionSource;
    switch (suggestion.source) {
    case Source::History:
    case Source::Adaptive:
        _kind = LBSuggestionKindHistory;
        break;
    case Source::Bookmark:
        _kind = LBSuggestionKindBookmark;
        break;
    case Source::Search:
        _kind = LBSuggestionKindSearch;
        break;
    case Source::ChooseSearchEngine:
        _kind = LBSuggestionKindChooseSearchEngine;
        break;
    default:
        _kind = LBSuggestionKindAddress;
        break;
    }
    _text = ns_string(suggestion.text);
    _isVerbatim = suggestion.is_verbatim;
    if (suggestion.title.has_value() && !suggestion.title->is_empty())
        _title = ns_string(*suggestion.title);
    if (suggestion.subtitle.has_value() && !suggestion.subtitle->is_empty())
        _subtitle = ns_string(*suggestion.subtitle);
    if (suggestion.favicon_png.has_value() && !suggestion.favicon_png->is_empty())
        _faviconPNG = [NSData dataWithBytes:suggestion.favicon_png->data() length:suggestion.favicon_png->size()];
    return self;
}

@end

@implementation LBOmnibox {
    OwnPtr<WebView::Omnibox> _omnibox;
    BOOL _isPrivate;
}

- (instancetype)initWithPrivate:(BOOL)isPrivate
{
    if (!(self = [super init]))
        return nil;
    _isPrivate = isPrivate;
    auto* data = Ladybird::BrowserData::the();
    if (!data)
        return self;
    auto is_private = isPrivate ? WebView::IsPrivate::Yes : WebView::IsPrivate::No;
    _omnibox = make<WebView::Omnibox>(make<Ladybird::SwiftUISuggestionProvider>(*data, is_private));

    __weak LBOmnibox* weak_self = self;
    _omnibox->on_display_change = [weak_self](WebView::Omnibox::Display const& display) {
        LBOmnibox* strong_self = weak_self;
        if (!strong_self || !strong_self.onDisplayChange)
            return;
        // NB: The model counts in UTF-8 bytes, the field in UTF-16 code units.
        NSInteger selection_start = -1;
        if (display.selection_start.has_value())
            selection_start = static_cast<NSInteger>(ns_string(MUST(display.text.substring_from_byte_offset(0, *display.selection_start))).length);
        strong_self.onDisplayChange(ns_string(display.text), selection_start);
    };
    _omnibox->on_popup_change = [weak_self] {
        LBOmnibox* strong_self = weak_self;
        if (strong_self && strong_self.onPopupChange)
            strong_self.onPopupChange();
    };
    _omnibox->on_selection_change = [weak_self] {
        LBOmnibox* strong_self = weak_self;
        if (strong_self && strong_self.onPopupChange)
            strong_self.onPopupChange();
    };
    _omnibox->on_commit = [weak_self](String const& input) {
        LBOmnibox* strong_self = weak_self;
        if (!strong_self || !strong_self.onCommit)
            return;
        auto* hub = Ladybird::SwiftUIHubConnection::the_if_connected();
        Optional<WebView::SearchEngine> engine;
        if (hub && hub->settings())
            engine = hub->settings()->search_engine_settings().engine;
        auto url = WebView::url_for_omnibox_destination(input, strong_self->_omnibox->destination_kind_for_last_commit(), engine, WebView::AppendTLD::No);
        NSURL* ns_url = nil;
        // NB: A link for another app, as facetime: or tel:, is not a search for its text. The omnibox's row for the text
        //     as typed is a search whenever the text isn't an address for the web, so with a search engine chosen the
        //     link went to the engine, and what was typed left the Mac. It goes on as typed instead, and the tab asks
        //     about the app, or searches when there is none (LBTab loadUserInput:, LAD-42).
        auto is_for_another_app = WebView::classify_user_input(input).classification == WebView::UserInputClassification::ExternalURL;
        if (url.has_value() && !is_for_another_app)
            ns_url = [NSURL URLWithString:WebView::string_to_ns_string(url->serialize())];
        strong_self.onCommit(ns_string(input), ns_url);
    };
    return self;
}

- (BOOL)isAvailable
{
    return _omnibox != nullptr;
}

- (void)beginEditing:(NSString*)text
{
    if (_omnibox)
        _omnibox->begin_editing(ak_string(text));
}

- (void)endEditing
{
    if (_omnibox)
        _omnibox->end_editing();
}

- (void)textEdited:(NSString*)text cursorAtEnd:(BOOL)cursorAtEnd
{
    if (_omnibox)
        _omnibox->text_edited(ak_string(text), cursorAtEnd);
}

- (void)cursorMoved:(BOOL)cursorAtEnd
{
    if (_omnibox)
        _omnibox->cursor_moved(cursorAtEnd);
}

- (BOOL)acceptCompletion
{
    return _omnibox && _omnibox->accept_completion();
}

- (void)willDeleteText
{
    if (_omnibox)
        _omnibox->will_delete_text();
}

- (void)returnPressed
{
    if (_omnibox)
        _omnibox->return_pressed();
}

- (BOOL)escapeClosedPopup
{
    return _omnibox && _omnibox->escape_pressed() == WebView::Omnibox::EscapeAction::ClosedPopup;
}

- (BOOL)selectNextSuggestion
{
    return _omnibox && _omnibox->select_next_suggestion();
}

- (BOOL)selectPreviousSuggestion
{
    return _omnibox && _omnibox->select_previous_suggestion();
}

- (void)suggestionClicked:(NSInteger)row
{
    if (_omnibox && row >= 0 && static_cast<size_t>(row) < _omnibox->popup().suggestions.size())
        _omnibox->suggestion_clicked(static_cast<size_t>(row));
}

- (void)popupDismissed
{
    if (_omnibox)
        _omnibox->popup_dismissed();
}

- (BOOL)isPopupVisible
{
    return _omnibox && _omnibox->popup().is_visible;
}

- (NSArray<LBSuggestion*>*)popupSuggestions
{
    NSMutableArray<LBSuggestion*>* suggestions = [NSMutableArray array];
    if (!_omnibox)
        return suggestions;
    for (auto const& suggestion : _omnibox->popup().suggestions)
        [suggestions addObject:[[LBSuggestion alloc] initWithSuggestion:suggestion]];
    return suggestions;
}

- (NSInteger)popupSelectedRow
{
    if (!_omnibox)
        return -1;
    auto selected = _omnibox->popup().selected_suggestion;
    return selected.has_value() ? static_cast<NSInteger>(*selected) : -1;
}

@end

@implementation LBHistorySite

- (instancetype)initWithEntry:(WebView::HistoryEntry const&)entry
{
    if (!(self = [super init]))
        return nil;
    _url = ns_string(entry.url);
    if (entry.title.has_value() && !entry.title->is_empty())
        _title = ns_string(*entry.title);
    if (entry.favicon_png.has_value())
        _faviconPNG = [NSData dataWithBytes:entry.favicon_png->data() length:entry.favicon_png->size()];
    _lastVisited = [NSDate dateWithTimeIntervalSince1970:entry.last_visited_time.milliseconds_since_epoch() / 1000.0];
    _visitCount = static_cast<NSInteger>(entry.visit_count);
    return self;
}

@end

@implementation LBCommandBarData

+ (NSArray<LBHistorySite*>*)frequentSites:(NSInteger)limit
{
    auto* data = Ladybird::BrowserData::the();
    if (!data || limit <= 0)
        return @[];
    auto entries = data->history_store().list_entries({}, 0, 500);
    // NB: The decayed score may not have been worked out yet for a page visited once, so visits and recency decide next.
    quick_sort(entries, [](auto const& a, auto const& b) {
        if (a.decayed_visit_score != b.decayed_visit_score)
            return a.decayed_visit_score > b.decayed_visit_score;
        if (a.visit_count != b.visit_count)
            return a.visit_count > b.visit_count;
        return a.last_visited_time > b.last_visited_time;
    });
    NSMutableArray<LBHistorySite*>* sites = [NSMutableArray array];
    HashTable<String> hosts;
    for (auto const& entry : entries) {
        if (entry.visit_count <= 0)
            continue;
        auto url = URL::Parser::basic_parse(entry.url);
        if (!url.has_value() || (url->scheme() != "http"sv && url->scheme() != "https"sv) || !url->host().has_value())
            continue;
        if (hosts.set(MUST(String::from_utf8(url->serialized_host()))) != HashSetResult::InsertedNewEntry)
            continue;
        [sites addObject:[[LBHistorySite alloc] initWithEntry:entry]];
        if (static_cast<NSInteger>(sites.count) == limit)
            break;
    }
    return sites;
}

+ (NSArray<LBHistorySite*>*)historyMatching:(NSString*)query offset:(NSInteger)offset limit:(NSInteger)limit
{
    auto* data = Ladybird::BrowserData::the();
    if (!data || limit <= 0 || offset < 0)
        return @[];
    auto entries = data->history_store().list_entries(WebView::ns_string_to_string(query), static_cast<size_t>(offset), static_cast<size_t>(limit));
    NSMutableArray<LBHistorySite*>* sites = [NSMutableArray arrayWithCapacity:entries.size()];
    for (auto const& entry : entries)
        [sites addObject:[[LBHistorySite alloc] initWithEntry:entry]];
    return sites;
}

+ (void)removeHistoryEntryForURL:(NSString*)url
{
    auto* data = Ladybird::BrowserData::the();
    auto parsed = URL::Parser::basic_parse(WebView::ns_string_to_string(url));
    if (data && parsed.has_value())
        data->history_store().remove_entry_for_url(*parsed);
}

static Optional<WebView::SearchEngine> command_bar_search_engine()
{
    auto* hub = Ladybird::SwiftUIHubConnection::the_if_connected();
    if (!hub || !hub->settings())
        return {};
    return hub->settings()->search_engine_settings().engine;
}

+ (NSArray<NSString*>*)searchEngineNames
{
    NSMutableArray* names = [NSMutableArray array];
    for (auto const& engine : WebView::builtin_search_engines())
        [names addObject:ns_string(engine.name)];
    return names;
}

+ (BOOL)searchSuggestionsEnabled
{
    auto* hub = Ladybird::SwiftUIHubConnection::the_if_connected();
    return hub && hub->settings() && hub->settings()->search_engine_settings().suggestions;
}

+ (void)setSearchEngineNamed:(NSString*)name suggestions:(BOOL)suggestions
{
    auto* hub = Ladybird::SwiftUIHubConnection::the_if_connected();
    auto* settings = hub ? hub->mutable_settings() : nullptr;
    if (!settings)
        return;
    auto engine = settings->find_search_engine_by_name(WebView::ns_string_to_string(name));
    if (!engine.has_value())
        return;
    settings->set_search_engine_settings({ .engine = engine.release_value(), .suggestions = suggestions == YES });
}

+ (BOOL)contentBlockerEnabled
{
    auto* hub = Ladybird::SwiftUIHubConnection::the_if_connected();
    return hub && hub->settings() && hub->settings()->content_blocker_enabled();
}

+ (void)setContentBlockerEnabled:(BOOL)enabled
{
    auto* hub = Ladybird::SwiftUIHubConnection::the_if_connected();
    if (auto* settings = hub ? hub->mutable_settings() : nullptr)
        settings->set_content_blocker_enabled(enabled == YES);
}

+ (NSString*)searchEngineName
{
    auto engine = command_bar_search_engine();
    return engine.has_value() ? ns_string(engine->name) : nil;
}

+ (NSURL*)searchURLForQuery:(NSString*)query
{
    auto engine = command_bar_search_engine();
    if (!engine.has_value())
        return nil;
    auto url = engine->format_search_query_for_navigation(WebView::ns_string_to_string(query));
    return [NSURL URLWithString:ns_string(url)];
}

@end

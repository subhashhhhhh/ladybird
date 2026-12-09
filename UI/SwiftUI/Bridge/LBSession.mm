/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <AK/OwnPtr.h>
#include <AK/RefPtr.h>
#include <LibCore/Timer.h>
#include <LibDatabase/Database.h>
#include <LibURL/Parser.h>
#include <LibWebView/StringConversionsMacOS.h>
#include <UI/Qt/SessionStore.h>
#include <UI/SwiftUI/Engine/HubConnection.h>
#include <UI/SwiftUI/Engine/View.h>

#import "LBSession.h"
#import "LBTabInternal.h"

using Ladybird::SessionStore;

// NB: Never destroyed, as the Hub connection: the store and its timers belong to the engine's event loop, and a static
//     destructor would run at exit(), after that loop is gone, and crash. Their last writes go out in +markCleanExit.
static Database::Database* s_database;
static SessionStore* s_store;
static NSString* s_database_path;
static Core::Timer* s_flush_timer;

// NB: The store itself writes what changed every 30 seconds. A crash would lose up to that much, so changes go out a
//     moment after they happen instead.
static constexpr int FLUSH_DELAY_MILLISECONDS = 1000;

static void schedule_flush()
{
    if (!s_store || !s_store->is_persistent())
        return;
    if (!s_flush_timer) {
        s_flush_timer = &Core::Timer::create_single_shot(AK::Duration::from_milliseconds(FLUSH_DELAY_MILLISECONDS), [] {
            if (s_store)
                s_store->flush_dirty_state();
        }).leak_ref();
    }
    // NB: Not restarted by later changes, so a page that keeps changing still gets written.
    if (!s_flush_timer->is_active())
        s_flush_timer->start();
}

static NSURL* to_ns_url(URL::URL const& url)
{
    return [NSURL URLWithString:WebView::string_to_ns_string(url.serialize())] ?: [NSURL URLWithString:@"about:blank"];
}

static URL::URL to_url(NSURL* url)
{
    if (!url)
        return {};
    return URL::Parser::basic_parse(WebView::ns_string_to_string(url.absoluteString)).value_or({});
}

// A frame in points from the top-left of the main screen, as the store keeps it, from AppKit's frame from the
// bottom-left, and back.
static Ladybird::SessionWindowGeometry to_session_geometry(LBSessionGeometry* geometry)
{
    auto main_screen_top = NSMaxY(NSScreen.screens.firstObject.frame);
    auto frame = geometry.frame;
    return {
        .x = static_cast<i32>(frame.origin.x),
        .y = static_cast<i32>(main_screen_top - NSMaxY(frame)),
        .width = static_cast<i32>(frame.size.width),
        .height = static_cast<i32>(frame.size.height),
        .maximized = static_cast<bool>(geometry.maximized),
    };
}

static LBSessionGeometry* to_ns_geometry(Optional<Ladybird::SessionWindowGeometry> const& geometry)
{
    if (!geometry.has_value() || geometry->width <= 0 || geometry->height <= 0)
        return nil;
    auto main_screen_top = NSMaxY(NSScreen.screens.firstObject.frame);
    auto* result = [[LBSessionGeometry alloc] init];
    result.frame = NSMakeRect(geometry->x, main_screen_top - geometry->y - geometry->height, geometry->width, geometry->height);
    result.maximized = geometry->maximized;
    return result;
}

static void log_if_error(ErrorOr<void> const& result, StringView what)
{
    if (result.is_error())
        dbgln("SwiftUI: Session store: unable to record {}: {}", what, result.error());
}

// A tab's history changed. Called by LBTab for a tab with a row in the store.
void LBSessionTabHistoryChanged(int64_t session_tab_id, WebView::SessionHistorySnapshot history, URL::URL url)
{
    if (!s_store || session_tab_id == 0)
        return;
    s_store->update_tab_state({ .tab_id = session_tab_id, .history = move(history), .url = move(url) });
    schedule_flush();
}

@implementation LBSessionGeometry
@end

@implementation LBSessionTab {
@package
    int64_t _sessionTabID;
    NSURL* _url;
    BOOL _pinned;
}

- (int64_t)sessionTabID
{
    return _sessionTabID;
}

- (NSURL*)url
{
    return _url;
}

- (BOOL)pinned
{
    return _pinned;
}

@end

@implementation LBSessionWindow {
@package
    int64_t _sessionWindowID;
    NSArray<LBSessionTab*>* _tabs;
    NSInteger _activeTabIndex;
    LBSessionGeometry* _geometry;
}

- (int64_t)sessionWindowID
{
    return _sessionWindowID;
}

- (NSArray<LBSessionTab*>*)tabs
{
    return _tabs;
}

- (NSInteger)activeTabIndex
{
    return _activeTabIndex;
}

- (LBSessionGeometry*)geometry
{
    return _geometry;
}

@end

@implementation LBReopenedUnit {
@package
    Optional<Ladybird::ClosedSessionUnit> _unit;
}

- (NSInteger)tabCount
{
    return _unit.has_value() ? static_cast<NSInteger>(_unit->tabs.size()) : 0;
}

- (BOOL)wasWindow
{
    return _unit.has_value() && _unit->was_window;
}

- (NSInteger)activeTabIndex
{
    return _unit.has_value() ? static_cast<NSInteger>(_unit->active_tab_index) : 0;
}

- (int64_t)sourceWindowID
{
    return _unit.has_value() ? _unit->source_window_id.value_or(0) : 0;
}

- (NSInteger)sourceTabIndex
{
    return _unit.has_value() && _unit->source_tab_index.has_value() ? static_cast<NSInteger>(*_unit->source_tab_index) : -1;
}

- (LBSessionGeometry*)geometry
{
    return _unit.has_value() ? to_ns_geometry(_unit->geometry) : nil;
}

- (int64_t)unitID
{
    return _unit.has_value() ? _unit->id : 0;
}

- (int64_t)tabIDAtIndex:(NSInteger)index
{
    if (!_unit.has_value() || index < 0 || static_cast<size_t>(index) >= _unit->tabs.size())
        return 0;
    return _unit->tabs[index].tab_id.value_or(0);
}

@end

@implementation LBSession

+ (void)start
{
    if (s_store)
        return;
    auto const* initial_state = LBHubInitialState();
    if (!initial_state)
        return;
    auto const& state = *initial_state;

    auto store = [&]() -> ErrorOr<NonnullOwnPtr<SessionStore>> {
        if (!state.persists_sessions)
            return SessionStore::create();
        // NB: A database a newer version made is left as it is.
        auto database = TRY(Database::Database::create(state.data_directory, "Sessions"sv, { .foreign_keys = Database::Database::ForeignKeys::Yes }));
        if (TRY(SessionStore::migrate_schema(database)) != Database::MigrationOutcome::Success)
            return Error::from_string_literal("The Sessions database was made by a newer Spinne");
        s_database = &database.leak_ref();
        s_database_path = [WebView::string_to_ns_string(state.data_directory) stringByAppendingPathComponent:@"Sessions.db"];
        // The app brings back every window and tab, as Arc does, rather than only the pinned tabs.
        return SessionStore::create(*s_database, Ladybird::SessionLaunchPolicy::Everything);
    }();
    if (store.is_error()) {
        dbgln("SwiftUI: Sessions will not be kept this run: {}", store.error());
        s_store = SessionStore::create().leak_ptr();
        return;
    }
    s_store = store.release_value().leak_ptr();
}

+ (NSArray<LBSessionWindow*>*)takeLaunchPlan
{
    auto* windows = [NSMutableArray<LBSessionWindow*> array];
    if (!s_store)
        return windows;
    for (auto const& restored : s_store->take_launch_plan()) {
        auto* tabs = [NSMutableArray<LBSessionTab*> array];
        for (auto const& restored_tab : restored.tabs) {
            auto* tab = [[LBSessionTab alloc] init];
            tab->_sessionTabID = restored_tab.tab_id;
            tab->_url = to_ns_url(restored_tab.url);
            tab->_pinned = restored_tab.pinned;
            [tabs addObject:tab];
        }
        if (tabs.count == 0)
            continue;
        auto* window = [[LBSessionWindow alloc] init];
        window->_sessionWindowID = restored.window_id;
        window->_tabs = tabs;
        window->_activeTabIndex = static_cast<NSInteger>(restored.active_tab_index);
        window->_geometry = to_ns_geometry(restored.geometry);
        [windows addObject:window];
    }
    return windows;
}

+ (int64_t)windowOpened
{
    if (!s_store)
        return 0;
    auto window_id = s_store->window_opened();
    if (window_id.is_error()) {
        dbgln("SwiftUI: Session store: unable to record a window: {}", window_id.error());
        return 0;
    }
    return window_id.value();
}

+ (void)windowClosing:(int64_t)windowID activeTabIndex:(NSInteger)activeTabIndex
{
    schedule_flush();
    if (!s_store || windowID == 0)
        return;
    log_if_error(s_store->window_closing({ .window_id = windowID, .active_tab_index = max<i64>(activeTabIndex, 0), .closed_at = UnixDateTime::now() }), "a closing window"sv);
}

+ (void)windowActivated:(int64_t)windowID
{
    schedule_flush();
    if (s_store && windowID != 0)
        s_store->window_activated(windowID);
}

+ (void)windowGeometryChanged:(int64_t)windowID geometry:(LBSessionGeometry*)geometry
{
    schedule_flush();
    if (s_store && windowID != 0)
        s_store->window_geometry_changed(windowID, to_session_geometry(geometry));
}

+ (void)tabOpened:(LBTab*)tab inWindow:(int64_t)windowID atIndex:(NSInteger)index active:(BOOL)active
{
    schedule_flush();
    if (!s_store || windowID == 0 || tab.sessionTabID != 0)
        return;
    SessionStore::TabOpened opened {
        .window_id = windowID,
        // NB: The tab's page reports its history once it loads, so the store learns its URL from that.
        .initial_url = {},
        .insertion_index = index >= 0 ? Optional<i64> { index } : Optional<i64> {},
        .is_active = active ? SessionStore::IsActive::Yes : SessionStore::IsActive::No,
    };
    auto tab_id = s_store->tab_opened(move(opened));
    if (tab_id.is_error()) {
        dbgln("SwiftUI: Session store: unable to record a tab: {}", tab_id.error());
        return;
    }
    tab.sessionTabID = tab_id.value();
}

+ (void)restoreTab:(LBTab*)tab from:(LBSessionTab*)sessionTab
{
    tab.sessionTabID = sessionTab.sessionTabID;
    auto* view = tab.engineView;
    if (!view)
        return;
    auto history = s_store ? s_store->load_tab_history(sessionTab.sessionTabID) : Optional<WebView::SessionHistorySnapshot> {};
    if (!history.has_value() || !view->restore_session_history_from_snapshot(history.release_value()))
        view->load(to_url(sessionTab.url));
}

+ (void)tabClosed:(LBTab*)tab keepForReopening:(BOOL)keepForReopening
{
    schedule_flush();
    auto tab_id = tab.sessionTabID;
    if (!s_store || tab_id == 0)
        return;
    SessionStore::TabClosed closed {
        .tab_id = tab_id,
        .closed_at = UnixDateTime::now(),
        .keep_for_reopening = keepForReopening ? SessionStore::KeepForReopening::Yes : SessionStore::KeepForReopening::No,
    };
    log_if_error(s_store->tab_closed(move(closed)), "a closed tab"sv);
    // NB: The page can still report its history until it's gone, and a reopened tab takes over the row.
    tab.sessionTabID = 0;
}

+ (void)tabMoved:(LBTab*)tab toWindow:(int64_t)windowID atIndex:(NSInteger)index
{
    schedule_flush();
    auto tab_id = tab.sessionTabID;
    if (!s_store || tab_id == 0)
        return;
    if (windowID == 0) {
        // Into a window the store doesn't know (a private one can't hold it, so this is a window that failed to open in
        // the store): the tab is no longer kept.
        s_store->tab_detached(tab_id);
        tab.sessionTabID = 0;
        return;
    }
    s_store->tab_moved({ .tab_id = tab_id, .new_window_id = windowID, .ordinal = max<i64>(index, 0) });
}

+ (void)tabOrderChanged:(int64_t)windowID tabs:(NSArray<LBTab*>*)tabs
{
    schedule_flush();
    if (!s_store || windowID == 0)
        return;
    Vector<Ladybird::SessionTabId> ordered;
    for (LBTab* tab in tabs) {
        if (tab.sessionTabID != 0)
            ordered.append(tab.sessionTabID);
    }
    s_store->tab_order_changed({ .window_id = windowID, .ordered_tabs = move(ordered) });
}

+ (void)activeTabChanged:(LBTab*)tab
{
    schedule_flush();
    if (s_store && tab.sessionTabID != 0)
        s_store->active_tab_changed(tab.sessionTabID);
}

+ (void)tabPinnedChanged:(LBTab*)tab pinned:(BOOL)pinned
{
    if (!s_store || tab.sessionTabID == 0)
        return;
    log_if_error(s_store->tab_pinned_changed(tab.sessionTabID, pinned), "a pinned tab"sv);
}

+ (int64_t)sessionTabIDOf:(LBTab*)tab
{
    return tab.sessionTabID;
}

+ (nullable NSString*)dataDirectory
{
    return [s_database_path stringByDeletingLastPathComponent];
}

+ (BOOL)hasClosedUnits
{
    return s_store && s_store->has_closed_units();
}

+ (nullable LBReopenedUnit*)takeMostRecentlyClosed
{
    if (!s_store)
        return nil;
    auto unit = s_store->take_most_recently_closed();
    if (unit.is_error()) {
        dbgln("SwiftUI: Session store: unable to reopen what was closed: {}", unit.error());
        return nil;
    }
    if (!unit.value().has_value())
        return nil;
    auto* result = [[LBReopenedUnit alloc] init];
    result->_unit = unit.release_value();
    return result;
}

+ (nullable LBTab*)openTab:(NSInteger)index ofUnit:(LBReopenedUnit*)unit inWindow:(int64_t)windowID atIndex:(NSInteger)tabIndex container:(nullable NSString*)containerID
{
    if (!unit->_unit.has_value() || index < 0 || static_cast<size_t>(index) >= unit->_unit->tabs.size())
        return nil;
    auto& closed_tab = unit->_unit->tabs[index];

    auto* tab = [LBTab openPrivateTab:NO container:containerID];
    if (!tab)
        return nil;

    if (s_store && windowID != 0) {
        Optional<SessionStore::ReopenedTab> reopened;
        if (closed_tab.tab_id.has_value())
            reopened = SessionStore::ReopenedTab { .unit_id = unit->_unit->id, .tab_id = *closed_tab.tab_id, .active_url = closed_tab.active_url, .current_used_step_index = closed_tab.current_used_step_index };
        SessionStore::TabOpened opened {
            .window_id = windowID,
            .initial_url = closed_tab.active_url,
            .insertion_index = tabIndex >= 0 ? Optional<i64> { tabIndex } : Optional<i64> {},
            .is_active = SessionStore::IsActive::No,
        };
        auto tab_id = s_store->tab_opened(move(opened), move(reopened));
        if (tab_id.is_error())
            dbgln("SwiftUI: Session store: unable to record a reopened tab: {}", tab_id.error());
        else
            tab.sessionTabID = tab_id.value();
    }

    auto history = move(closed_tab.history);
    if (!history.has_value() && closed_tab.tab_id.has_value() && s_store)
        history = s_store->load_tab_history(*closed_tab.tab_id);
    if (!history.has_value() || !tab.engineView->restore_session_history_from_snapshot(history.release_value()))
        tab.engineView->load(closed_tab.active_url);
    return tab;
}

+ (NSArray<NSNumber*>*)unexpectedlyClosedUnitIDs
{
    auto* ids = [NSMutableArray<NSNumber*> array];
    // NB: As the Qt frontend's offer_to_restore_unexpectedly_closed_tabs(): only after a run that ended unexpectedly.
    if (!s_store || s_store->consecutive_unclean_exits() == 0)
        return ids;
    for (auto const& unit : s_store->recently_closed_units(NumericLimits<size_t>::max())) {
        if (unit.from_startup_recovery)
            [ids addObject:@(unit.id)];
    }
    return ids;
}

+ (nullable LBReopenedUnit*)takeClosedUnit:(int64_t)unitID
{
    if (!s_store)
        return nil;
    auto unit = s_store->take_closed_unit(unitID);
    if (unit.is_error()) {
        dbgln("SwiftUI: Session store: unable to restore what was closed: {}", unit.error());
        return nil;
    }
    if (!unit.value().has_value())
        return nil;
    auto* result = [[LBReopenedUnit alloc] init];
    result->_unit = unit.release_value();
    return result;
}

+ (nullable NSString*)databasePath
{
    return s_database_path;
}

+ (void)applicationQuitting
{
    Ladybird::SwiftUIHubConnection::set_application_quitting(true);
    if (s_store)
        s_store->application_quitting();
}

+ (void)applicationQuitAborted
{
    Ladybird::SwiftUIHubConnection::set_application_quitting(false);
    if (s_store)
        s_store->application_quit_aborted();
}

+ (void)markCleanExit
{
    if (!s_store)
        return;
    if (s_flush_timer)
        s_flush_timer->stop();
    s_store->flush_dirty_state();
    s_store->mark_clean_exit(SessionStore::AfterExit::KeepEverything);
}

@end

/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <AK/ByteString.h>
#include <AK/OwnPtr.h>
#include <LibCore/EventLoop.h>
#include <LibCore/Process.h>
#include <LibCore/System.h>
#include <LibCore/Timer.h>
#include <LibURL/Parser.h>
#include <LibWebCommon/WebView/Utilities.h>

#include "EventLoopImplementationMacOS.h"
#include <LibWebView/Settings.h>
#include <UI/SwiftUI/Engine/HubConnection.h>
#include <UI/SwiftUI/Engine/HubLauncher.h>
#include <UI/SwiftUI/Engine/WebUIPages.h>
#include <UI/Qt/DownloadPresentation.h>

#import "LBTabInternal.h"
#import "LBSession.h"
#import "LadybirdBridge.h"

// The main thread's Core::EventLoop. It never runs exec(): AppKit runs the main run loop, and the loop's timers,
// notifiers and deferred work are sources on that run loop.
static OwnPtr<Core::EventLoop> s_main_event_loop;
// NB: A raw pointer, so no static destructor stops it at exit(), once the event loop may be gone.
static Core::Timer* s_heartbeat_timer;

static NSString* to_ns_string(ByteString const& string)
{
    return [[NSString alloc] initWithBytes:string.characters() length:string.length() encoding:NSUTF8StringEncoding];
}

static ByteString to_byte_string(NSString* string)
{
    return ByteString { string.UTF8String };
}

@implementation LBEnvironment

+ (BOOL)isURL:(NSURL*)url sameSiteAs:(NSURL*)other
{
    auto site_of = [](NSURL* url) -> Optional<String> {
        auto parsed = URL::Parser::basic_parse(to_byte_string(url.absoluteString));
        if (!parsed.has_value() || !parsed->host().has_value())
            return {};
        auto const& host = *parsed->host();
        if (auto domain = host.registrable_domain(); domain.has_value())
            return domain.release_value();
        return host.serialize();
    };
    auto site = site_of(url);
    auto other_site = site_of(other);
    if (!site.has_value() || !other_site.has_value())
        return [url.absoluteString isEqualToString:other.absoluteString];
    return *site == *other_site;
}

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
    if (s_heartbeat_timer) {
        s_heartbeat_timer->stop();
        s_heartbeat_timer->unref();
    }
    s_heartbeat_timer = &Core::Timer::create_repeating(AK::Duration::from_milliseconds(milliseconds), [handler, count = static_cast<NSInteger>(0)]() mutable {
        handler(++count);
    }).leak_ref();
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

// NB: Never destroyed: the connection must not be torn down by static destructors after the event loop is gone. The Hub
//     ends with this process.
static Ladybird::HubLaunch* s_hub_launch;
static LBHubState s_hub_state = LBHubStateNotLaunched;
static NSString* s_hub_failure_reason;

Hub::InitialState const* LBHubInitialState()
{
    if (s_hub_state != LBHubStateConnected || !s_hub_launch->initial_state.has_value())
        return nullptr;
    return &*s_hub_launch->initial_state;
}

@implementation LBDownloadsSummary

- (instancetype)initWithState:(Ladybird::DownloadsButtonState const&)state
{
    if (!(self = [super init]))
        return nil;
    _hasDownloads = state.has_downloads;
    _activeCount = static_cast<NSInteger>(state.active_download_count);
    _progress = state.active_download_progress.value_or(-1);
    _tooltip = [[NSString alloc] initWithBytes:state.tooltip.bytes().data() length:state.tooltip.bytes().size() encoding:NSUTF8StringEncoding] ?: @"";
    return self;
}

@end

static NSString* lb_string(StringView view)
{
    return [[NSString alloc] initWithBytes:view.characters_without_null_termination() length:view.length() encoding:NSUTF8StringEncoding] ?: @"";
}

// The site a download came from, to show beside it; empty where there is none to name.
// NB: A file a page makes itself comes from an address with no host (blob: or data:), and asking such an address for
//     its host stops the app. A blob: address holds its page's address, whose host this is then.
static NSString* host_of_download(URL::URL const& url)
{
    if (url.host().has_value())
        return lb_string(url.serialized_host());
    if (url.scheme() == "blob"sv) {
        if (auto page_url = URL::Parser::basic_parse(url.serialize_path()); page_url.has_value() && page_url->host().has_value())
            return lb_string(page_url->serialized_host());
    }
    return @"";
}

@implementation LBDownloadItem

- (instancetype)initWithDownload:(Ladybird::SwiftUIDownloads::Download const&)download
{
    if (!(self = [super init]))
        return nil;
    using Status = WebView::FileDownloader::DownloadStatus;
    _identifier = download.id;
    _fileName = lb_string(download.destination.basename());
    _path = lb_string(download.destination.string().view());
    _host = host_of_download(download.url);
    switch (download.status) {
    case Status::InProgress: _status = LBDownloadStatusInProgress; break;
    case Status::Paused: _status = LBDownloadStatusPaused; break;
    case Status::Completed: _status = LBDownloadStatusCompleted; break;
    case Status::Canceled: _status = LBDownloadStatusCanceled; break;
    case Status::Failed: _status = LBDownloadStatusFailed; break;
    }
    _downloadedSize = static_cast<int64_t>(download.downloaded_size);
    _totalSize = download.total_size.has_value() ? static_cast<int64_t>(*download.total_size) : -1;
    auto remaining = download.estimated_time_remaining();
    _secondsRemaining = remaining.has_value() ? remaining->to_milliseconds() / 1000.0 : -1;
    _canResume = download.can_resume;
    _error = download.error.has_value() ? lb_string(download.error->bytes_as_string_view()) : nil;
    _createdTime = [NSDate dateWithTimeIntervalSince1970:download.created_time.seconds_since_epoch()];
    return self;
}

@end

@implementation LBHub

+ (NSString*)pickerRequestLog
{
    return [NSString stringWithUTF8String:Ladybird::SwiftUIHubConnection::picker_request_log().characters()];
}

+ (NSString*)spellCheckSummary
{
    return [NSString stringWithUTF8String:Ladybird::SwiftUIHubConnection::spell_check_summary().characters()];
}

static __weak id<LBTabOpener> s_tab_opener;

static NSURL* to_ns_url(URL::URL const& url)
{
    return [NSURL URLWithString:to_ns_string(url.serialize().to_byte_string())];
}

static void open_tab(LBTab* tab, Optional<u64> source_view_id, Web::HTML::ActivateTab activate_tab)
{
    [s_tab_opener openTab:tab activate:activate_tab == Web::HTML::ActivateTab::Yes sourceViewID:source_view_id.value_or(0)];
}

static BOOL is_yes(WebView::IsPrivate is_private)
{
    return is_private == WebView::IsPrivate::Yes;
}

// Starts the app again with the arguments it was launched with, once this process has ended, so the two never share
// the profile. In front only if this copy was.
static void relaunch_after_exit()
{
    auto* arguments = [NSMutableArray arrayWithObjects:@"-c",
        @"while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; shift; exec /usr/bin/open \"$@\"", @"sh",
        [NSString stringWithFormat:@"%d", NSProcessInfo.processInfo.processIdentifier], @"-n", nil];
    if (!NSApp.isActive)
        [arguments addObject:@"-g"];
    [arguments addObject:NSBundle.mainBundle.bundlePath];
    auto* own_arguments = NSProcessInfo.processInfo.arguments;
    if (own_arguments.count > 1) {
        [arguments addObject:@"--args"];
        [arguments addObjectsFromArray:[own_arguments subarrayWithRange:NSMakeRange(1, own_arguments.count - 1)]];
    }
    auto* task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:@"/bin/sh"];
    task.arguments = arguments;
    NSError* error = nil;
    if (![task launchAndReturnError:&error])
        NSLog(@"Spinne: Could not relaunch: %@", error);
}

// The Hub is gone, and with it every page: the app says so, and offers to start again, which brings the tabs back from
// the session store, rather than vanishing.
static void show_hub_lost_alert()
{
    static bool s_shown = false;
    if (s_shown)
        return;
    s_shown = true;
    auto* alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleCritical;
    alert.messageText = @"Spinne’s engine stopped";
    alert.informativeText = @"Pages can no longer load or respond. Relaunch Spinne to get your tabs back.";
    [alert addButtonWithTitle:@"Relaunch Spinne"];
    [alert addButtonWithTitle:@"Quit"];
    alert.window.identifier = @"hub-lost-alert";
    // NB: The alert's modal loop doesn't run the event loop that handles SIGTERM, so it's taken here: without the Hub,
    //     there is nothing left to end but this process.
    static dispatch_source_t s_terminate_source;
    signal(SIGTERM, SIG_IGN);
    s_terminate_source = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0));
    dispatch_source_set_event_handler(s_terminate_source, ^{
        Core::Process::terminate_immediately(0);
    });
    dispatch_resume(s_terminate_source);
    auto response = [alert runModal];
    [LBSession markCleanExit];
    if (response == NSAlertFirstButtonReturn)
        relaunch_after_exit();
    Core::Process::terminate_immediately(1);
}

// What the Hub asks of the app's tabs goes to the tab opener, which the app sets.
static void install_tab_requests(Ladybird::SwiftUIHubConnection& connection)
{
    connection.on_hub_lost = [] {
        // NB: Not inside the connection's own handling of its end.
        dispatch_async(dispatch_get_main_queue(), ^{
            show_hub_lost_alert();
        });
    };
    connection.on_open_url_in_new_tab = [](URL::URL url, Optional<u64> source_view_id, Web::HTML::ActivateTab activate_tab, WebView::IsPrivate is_private) {
        if (!s_tab_opener)
            return;
        if (auto* tab = [LBTab openPrivateTab:is_yes(is_private)]) {
            tab.engineView->load(url);
            open_tab(tab, source_view_id, activate_tab);
        }
    };
    connection.on_open_navigation_in_new_tab = [](Web::HTML::PreparedNavigationDescriptor navigation, Optional<u64> source_view_id, Web::HTML::ActivateTab activate_tab, WebView::IsPrivate is_private) {
        if (!s_tab_opener)
            return;
        if (auto* tab = [LBTab openPrivateTab:is_yes(is_private)]) {
            tab.engineView->load(move(navigation));
            open_tab(tab, source_view_id, activate_tab);
        }
    };
    connection.on_open_view_in_new_tab = [&connection](u64 view_id, Optional<u64> source_view_id, Web::HTML::ActivateTab activate_tab, WebView::IsPrivate is_private) {
        auto* tab = s_tab_opener ? [LBTab tabAdoptingViewID:view_id isPrivate:is_yes(is_private)] : nil;
        if (!tab) {
            connection.async_destroy_view(view_id);
            return;
        }
        open_tab(tab, source_view_id, activate_tab);
    };
    connection.on_open_new_tab = [](Vector<URL::URL> urls) {
        auto* ns_urls = [NSMutableArray array];
        for (auto const& url : urls) {
            if (auto* ns_url = to_ns_url(url))
                [ns_urls addObject:ns_url];
        }
        [s_tab_opener openNewTabWithURLs:ns_urls];
    };
    connection.on_activate_or_open_tab_with_url = [](URL::URL url) {
        if (auto* ns_url = to_ns_url(url))
            [s_tab_opener activateOrOpenTabWithURL:ns_url];
    };
    connection.on_focus_view_from_notification = [](u64 view_id) {
        [s_tab_opener showTabWithViewID:view_id];
    };
    connection.on_open_url_from_notification = [](URL::URL url, Optional<u64> view_id, WebView::IsPrivate is_private) {
        if (auto* ns_url = to_ns_url(url))
            [s_tab_opener openURLFromNotification:ns_url viewID:view_id.value_or(0) isPrivate:is_private == WebView::IsPrivate::Yes];
    };
    connection.on_open_new_window = [](Vector<URL::URL> urls, WebView::IsPrivate is_private) {
        if (!s_tab_opener)
            return;
        auto* tabs = [NSMutableArray<LBTab*> array];
        for (auto const& url : urls) {
            if (auto* tab = [LBTab openPrivateTab:is_yes(is_private)]) {
                tab.engineView->load(url);
                [tabs addObject:tab];
            }
        }
        [s_tab_opener openWindowWithTabs:tabs isPrivate:is_yes(is_private) placement:nil];
    };
    connection.on_open_navigation_in_new_window = [](Web::HTML::PreparedNavigationDescriptor navigation, WebView::IsPrivate is_private) {
        if (!s_tab_opener)
            return;
        if (auto* tab = [LBTab openPrivateTab:is_yes(is_private)]) {
            tab.engineView->load(move(navigation));
            [s_tab_opener openWindowWithTabs:@[ tab ] isPrivate:is_yes(is_private) placement:nil];
        }
    };
}

+ (nullable id<LBTabOpener>)tabOpener
{
    return s_tab_opener;
}

+ (void)setTabOpener:(nullable id<LBTabOpener>)tabOpener
{
    s_tab_opener = tabOpener;
}

+ (LBHubState)launch
{
    VERIFY([NSThread isMainThread]);
    VERIFY(s_main_event_loop);
    if (s_hub_state != LBHubStateNotLaunched)
        return s_hub_state;

    // AppKit reads its own options (-NSDocumentRevisionsDebugMode YES, -ApplePersistenceIgnoreState YES, ...) from argv
    // too, as are the app's own defaults (-LadybirdShowEngineStatus YES). The Hub would take them for URLs.
    Vector<ByteString> arguments;
    auto* process_arguments = [[NSProcessInfo processInfo] arguments];
    for (NSUInteger i = 1; i < process_arguments.count; ++i) {
        NSString* argument = process_arguments[i];
        if ([argument hasPrefix:@"-NS"] || [argument hasPrefix:@"-Apple"] || [argument hasPrefix:@"-Ladybird"] || [argument hasPrefix:@"-Spinne"]) {
            ++i;
            continue;
        }
        arguments.append(to_byte_string(argument));
    }

    auto launch = Ladybird::launch_hub(arguments);
    if (launch.is_error()) {
        s_hub_failure_reason = to_ns_string(ByteString::formatted("{}", launch.error()));
        s_hub_state = LBHubStateFailed;
        return s_hub_state;
    }

    s_hub_launch = new Ladybird::HubLaunch(launch.release_value());
    s_hub_state = s_hub_launch->connection ? LBHubStateConnected : LBHubStateEnded;
    if (s_hub_launch->connection)
        install_tab_requests(*s_hub_launch->connection);
    return s_hub_state;
}

+ (void)notifyUIDidStart
{
    if (s_hub_state != LBHubStateConnected)
        return;
    // NB: Messages to the Hub arrive in order, so this comes after whatever the windows have asked to show.
    s_hub_launch->connection->async_ui_did_start();
    Ladybird::SwiftUIHubConnection::refresh_default_browser_status();
}

+ (void)applicationDidBecomeActive
{
    if (s_hub_state == LBHubStateConnected) {
        s_hub_launch->connection->send_capture_authorizations();
        Ladybird::SwiftUIHubConnection::refresh_default_browser_status();
    }
}

+ (void)resetPrivateBrowsingSession
{
    if (s_hub_state != LBHubStateConnected)
        return;
    // NB: The engine drops a private session once no view holds it, but a closed page can live on for a moment to
    //     unload. The next private window must not pick up the session, so it is let go of here, as the Qt frontend
    //     does to start a fresh private session.
    s_hub_launch->connection->async_reset_private_browsing_session();
}

+ (LBHubState)state
{
    return s_hub_state;
}

+ (int)exitStatus
{
    if (s_hub_state != LBHubStateEnded)
        return 0;
    return s_hub_launch->exit_status.value_or(0);
}

+ (nullable NSString*)failureReason
{
    return s_hub_failure_reason;
}

+ (pid_t)processIdentifier
{
    if (s_hub_state != LBHubStateConnected)
        return 0;
    return s_hub_launch->process->pid();
}

+ (nullable NSString*)configDirectory
{
    if (s_hub_state != LBHubStateConnected)
        return nil;
    return to_ns_string(s_hub_launch->initial_state->config_directory);
}

+ (NSArray<NSURL*>*)initialURLs
{
    auto* urls = [NSMutableArray array];
    if (s_hub_state == LBHubStateConnected) {
        for (auto const& url : s_hub_launch->initial_state->urls) {
            if (auto* ns_url = [NSURL URLWithString:to_ns_string(url.serialize().to_byte_string())])
                [urls addObject:ns_url];
        }
    }
    return urls;
}

+ (BOOL)initialURLsWereGiven
{
    return s_hub_state == LBHubStateConnected && !s_hub_launch->initial_state->raw_urls.is_empty();
}

+ (BOOL)initialWindowIsPrivate
{
    return s_hub_state == LBHubStateConnected && s_hub_launch->initial_state->new_window == WebView::NewWindow::Private;
}

+ (NSURL*)newTabPageURL
{
    auto const* hub = Ladybird::SwiftUIHubConnection::the_if_connected();
    auto const& url = hub && hub->settings() ? hub->settings()->new_tab_page_url() : WebView::Settings::default_new_tab_page_url();
    return [NSURL URLWithString:to_ns_string(url.serialize().to_byte_string())] ?: [NSURL URLWithString:@"about:newtab"];
}

+ (void)appAppearanceDidChange
{
    Ladybird::app_appearance_did_change();
}

+ (NSArray<LBDownloadItem*>*)downloadsForPrivate:(BOOL)isPrivate
{
    auto downloads = Ladybird::SwiftUIDownloads::the().downloads_of_session(isPrivate ? WebView::IsPrivate::Yes : WebView::IsPrivate::No);
    NSMutableArray* items = [NSMutableArray arrayWithCapacity:downloads.size()];
    for (auto const& download : downloads)
        [items addObject:[[LBDownloadItem alloc] initWithDownload:download]];
    [items sortUsingComparator:^NSComparisonResult(LBDownloadItem* a, LBDownloadItem* b) {
        return [b.createdTime compare:a.createdTime];
    }];
    return items;
}

+ (void)pauseDownload:(uint64_t)identifier
{
    Ladybird::SwiftUIDownloads::the().pause_download(identifier);
}

+ (void)resumeDownload:(uint64_t)identifier
{
    Ladybird::SwiftUIDownloads::the().resume_download(identifier);
}

+ (void)cancelDownload:(uint64_t)identifier
{
    Ladybird::SwiftUIDownloads::the().cancel_download(identifier);
}

+ (void)openDownload:(uint64_t)identifier
{
    Ladybird::SwiftUIDownloads::the().open(identifier);
}

+ (void)showDownloadInFinder:(uint64_t)identifier
{
    Ladybird::SwiftUIDownloads::the().show_in_finder(identifier);
}

+ (void)clearInactiveDownloadsForPrivate:(BOOL)isPrivate
{
    Ladybird::SwiftUIDownloads::the().prune_inactive_downloads(isPrivate ? WebView::IsPrivate::Yes : WebView::IsPrivate::No);
}

+ (LBDownloadsSummary*)downloadsSummaryForPrivate:(BOOL)isPrivate
{
    auto downloads = Ladybird::SwiftUIDownloads::the().downloads_of_session(isPrivate ? WebView::IsPrivate::Yes : WebView::IsPrivate::No);
    auto state = Ladybird::downloads_button_state(downloads);
    return [[LBDownloadsSummary alloc] initWithState:state];
}

+ (BOOL)sandboxIsDisabled
{
    auto const* state = LBHubInitialState();
    return state && state->sandbox_is_disabled;
}

static BOOL s_cpu_painting_bar_dismissed;

+ (BOOL)showsCPUPaintingBar
{
    if (s_cpu_painting_bar_dismissed)
        return NO;
    if (auto* hub = Ladybird::SwiftUIHubConnection::the_if_connected(); hub && hub->gpu_painting_since_launch.has_value())
        return !*hub->gpu_painting_since_launch;
    auto const* state = LBHubInitialState();
    return state && !state->gpu_painting_enabled;
}

+ (void)dismissCPUPaintingBar
{
    s_cpu_painting_bar_dismissed = YES;
}

+ (nullable NSNumber*)devToolsPort
{
    Optional<u16> port;
    if (auto* hub = Ladybird::SwiftUIHubConnection::the_if_connected(); hub && hub->devtools_port_since_launch.has_value())
        port = *hub->devtools_port_since_launch;
    else if (auto const* state = LBHubInitialState(); state && state->devtools_enabled)
        port = state->devtools_port;
    return port.has_value() ? @(*port) : nil;
}

static void (^s_on_devtools_change)(void);

+ (void (^)(void))onDevToolsChange
{
    return s_on_devtools_change;
}

+ (void)setOnDevToolsChange:(void (^)(void))onDevToolsChange
{
    s_on_devtools_change = [onDevToolsChange copy];
    if (auto* hub = Ladybird::SwiftUIHubConnection::the_if_connected()) {
        hub->on_devtools_change = [] {
            if (s_on_devtools_change)
                s_on_devtools_change();
        };
    }
}

+ (void)disableDevTools
{
    if (auto* hub = Ladybird::SwiftUIHubConnection::the_if_connected(); hub && [self devToolsPort])
        hub->async_toggle_devtools_enabled();
}

+ (void)launchDevToolsClient
{
    if (auto* hub = Ladybird::SwiftUIHubConnection::the_if_connected())
        hub->async_launch_devtools_client();
}

static void (^s_on_downloads_change)(void);
static u64 s_downloads_observer_id;

+ (void (^)(void))onDownloadsChange
{
    return s_on_downloads_change;
}

+ (void)setOnDownloadsChange:(void (^)(void))onDownloadsChange
{
    s_on_downloads_change = [onDownloadsChange copy];
    if (s_downloads_observer_id == 0) {
        s_downloads_observer_id = Ladybird::SwiftUIDownloads::the().add_observer([](auto const*, auto, auto) {
            if (s_on_downloads_change)
                s_on_downloads_change();
        });
    }
}

+ (NSArray<NSString*>*)unhandledMessageNames
{
    auto* names = [NSMutableArray array];
    if (s_hub_state == LBHubStateConnected) {
        for (auto name : s_hub_launch->connection->ignored_message_names())
            [names addObject:to_ns_string(name)];
    }
    return names;
}

@end

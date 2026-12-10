/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <AK/AtomicRefCounted.h>
#include <AK/Hex.h>
#include <AK/LexicalPath.h>
#include <LibCore/File.h>
#include <LibCore/MachPort.h>
#include <LibCore/System.h>
#include <LibIPC/Encoder.h>
#include <LibIPC/MachBootstrapListener.h>
#include <LibIPC/Transport.h>
#include <LibIPC/TransportBootstrapMach.h>
#include <LibWebCommon/WebView/Utilities.h>
#include <UI/Qt/LaunchURLsMacOS.h>
#include <UI/Qt/ScrollbarPreferencesMac.h>
#include <UI/SwiftUI/Engine/BrowserData.h>
#include <UI/SwiftUI/Engine/HubConnection.h>
#include <UI/SwiftUI/Engine/View.h>
#include <UI/SwiftUI/Engine/HubLauncher.h>
#include <UI/SwiftUI/Engine/WebUIPages.h>

#import <AppKit/AppKit.h>

namespace Ladybird {

// What the Hub gets its end of the connection from. The thread that answers the Hub can outlive connecting.
struct HubBootstrap : public AtomicRefCounted<HubBootstrap> {
    IPC::TransportBootstrapMachServer server;
};

static ErrorOr<ByteString> hub_executable_path()
{
    for (auto const& path : TRY(WebView::get_paths_for_helper_process("ladybird-hub"sv))) {
        if (!Core::System::access(path, X_OK).is_error())
            return path;
    }
    return Error::from_string_literal("Unable to find the Hub");
}

// Spinne keeps its own profile, apart from the Qt browser's ("developer" or "default"), so the two can run side by side,
// each with its own Hub, and neither sees the other's bookmarks, history or settings: in a folder named for it, with
// its settings, data and cache inside, as LibWebView lays out a profile given by its path.
// A build's own app (org.spinne.Spinne.Development) has a profile of its own too, apart from the installed Spinne's. On
// one profile, a build launched without --profile-path would have taken the user's: its Hub would have handed its
// URLs to the user's running Spinne, or opened the user's tabs, bookmarks and cookies itself.
static bool is_development_build()
{
    return ![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"org.spinne.Spinne"];
}

static NSString* default_profile_path()
{
    auto* support = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    return [support URLByAppendingPathComponent:is_development_build() ? @"Spinne Development" : @"Spinne" isDirectory:YES].path;
}

// The profile that Spinne had before it had its name: LibWebView's "swiftui" profile, in the system's folders for
// settings and data. Its bookmarks, history, sessions and sidebar are copied into the new folder once, before the
// folder exists; the old profile stays where it was. The cache isn't copied.
static void copy_profile_from_before_the_name(NSString* profile_path)
{
    auto* manager = NSFileManager.defaultManager;
    if ([manager fileExistsAtPath:profile_path])
        return;
    auto* library = [manager URLsForDirectory:NSLibraryDirectory inDomains:NSUserDomainMask].firstObject;
    auto* old_config = [library URLByAppendingPathComponent:@"Preferences/Ladybird/Profiles/swiftui"].path;
    auto* old_data = [library URLByAppendingPathComponent:@"Application Support/Ladybird/Profiles/swiftui"].path;
    if (![manager fileExistsAtPath:old_config] && ![manager fileExistsAtPath:old_data])
        return;

    // NB: Copied beside the new folder first, then moved into place, so a copy cut short leaves no half profile.
    auto* staging = [profile_path stringByAppendingString:@".copying"];
    [manager removeItemAtPath:staging error:nil];
    if (![manager createDirectoryAtPath:staging withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions : @0700 } error:nil])
        return;
    auto copy = [&](NSString* from, NSString* to) {
        if (![manager fileExistsAtPath:from])
            return YES;
        return [manager copyItemAtPath:from toPath:[staging stringByAppendingPathComponent:to] error:nil];
    };
    if (!copy(old_config, @"config") || !copy(old_data, @"data")) {
        [manager removeItemAtPath:staging error:nil];
        return;
    }
    // A lock the old profile's Hub left says nothing about the new one.
    [manager removeItemAtPath:[staging stringByAppendingPathComponent:@"data/startup.lock"] error:nil];
    [manager moveItemAtPath:staging toPath:profile_path error:nil];
}

// Whether the arguments choose a profile already. LibWebView takes only one of these, so ours is added only when none is.
static bool chooses_profile(Vector<ByteString> const& arguments)
{
    for (auto const& argument : arguments) {
        // NB: What follows "--" are URLs.
        if (argument == "--"sv)
            break;
        if (argument.is_one_of("--profile"sv, "--profile-path"sv, "--temporary-profile"sv)
            || argument.starts_with("--profile="sv) || argument.starts_with("--profile-path="sv))
            return true;
    }
    return false;
}

static String string_from_ns_string(NSString* string)
{
    return MUST(String::from_utf8(StringView { [string UTF8String], strlen([string UTF8String]) }));
}

Hub::UIInfo current_ui_info()
{
    Hub::UIInfo info;

    // NB: On macOS, WebContent resolves system-ui with CoreText, so neither font family is sent, as in the Qt frontend.
    auto* appearance = NSApp.appearance ?: NSApp.effectiveAppearance;
    auto is_dark = [[appearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] isEqualToString:NSAppearanceNameDarkAqua];
    info.interface_color_scheme = is_dark ? Web::CSS::PreferredColorScheme::Dark : Web::CSS::PreferredColorScheme::Light;

    // FIXME: Say yes to each of these once the SwiftUI app has it.
    info.supports_picture_in_picture = true;
    info.has_location_source = Core::GeolocationProvider::is_available();
    // NB: The Hub reads this before it first asks for a position, long before a provider made later could tell it.
    if (info.has_location_source) {
        if (auto provider = Core::GeolocationProvider::create(); !provider.is_error())
            info.location_authorization = provider.value()->authorization();
    }
    info.microphone_authorization = SwiftUIHubConnection::capture_authorizer().authorization(WebView::CaptureDevice::Microphone);
    info.camera_authorization = SwiftUIHubConnection::capture_authorizer().authorization(WebView::CaptureDevice::Camera);
    info.has_translator = SwiftUIHubConnection::translator() != nullptr;
    // The system's spell checker (Engine/HubConnection.cpp), which marks misspelled words in the page's text fields.
    auto& spell_checker = SwiftUIHubConnection::spell_checker();
    info.has_spell_checker = true;
    info.spell_checker_learns_for_every_tag = spell_checker.learns_for_every_tag();
    info.spell_checker_can_suggest = spell_checker.can_suggest();
    info.supports_selection_clipboard = false;
    info.supports_system_menu_bar = true;
    info.supports_vertical_tabs = true;
    info.supports_private_browsing_windows = false;
    info.supports_client_side_window_decorations = false;

    // As the Qt frontend on macOS reports them.
    info.reports_scroll_momentum = true;
    info.scrolls_elastically = true;
    info.scrollbar_track_press_jumps = scrollbar_track_press_jumps();
    info.scrollbars_always_shown = scrollbars_always_shown();

    auto* workspace = [NSWorkspace sharedWorkspace];
    info.prefers_reduced_motion = [workspace accessibilityDisplayShouldReduceMotion];
    info.prefers_more_contrast = [workspace accessibilityDisplayShouldIncreaseContrast];

    // The system's languages, most preferred first, as BCP 47 tags.
    for (NSString* language in [NSLocale preferredLanguages])
        info.preferred_languages.append(string_from_ns_string(language));

    return info;
}

// The app's appearance, as the system's or as Spinne's own choice of Light or Dark sets it (LAD-69), goes to every page
// and the Hub: internal pages' prefers-color-scheme, and websites' when they follow the system. NB: The app's effective
// appearance changes a turn after it is set.
void app_appearance_did_change()
{
    dispatch_async(dispatch_get_main_queue(), ^{
        auto* appearance = NSApp.appearance ?: NSApp.effectiveAppearance;
        auto is_dark = [[appearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] isEqualToString:NSAppearanceNameDarkAqua];
        SwiftUIView::update_appearance_of_all_views(is_dark);
        if (auto* hub = SwiftUIHubConnection::the_if_connected())
            hub->async_ui_info_changed(current_ui_info());
    });
}

// The scrollbars follow System Settings while the browser runs, as in the Qt frontend.
static void observe_ui_info_changes()
{
    static bool observing = false;
    if (exchange(observing, true))
        return;
    static constexpr auto send = [] {
        if (auto* hub = SwiftUIHubConnection::the_if_connected())
            hub->async_ui_info_changed(current_ui_info());
    };
    on_scrollbar_track_press_behavior_change([] { send(); });
    on_scrollbar_visibility_change([] { send(); });

    // Light or dark, the highlight color, and the accessibility display options: the pages and the Hub follow them
    // (LAD-41). NB: The app's effective appearance changes a turn after the system says so.
    static constexpr auto appearance_changed = [] { app_appearance_did_change(); };
    [NSDistributedNotificationCenter.defaultCenter addObserverForName:@"AppleInterfaceThemeChangedNotification" object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification*) { appearance_changed(); }];
    [NSNotificationCenter.defaultCenter addObserverForName:NSSystemColorsDidChangeNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification*) { appearance_changed(); }];
    [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification*) { send(); }];
}

// Spinne searches with Google, and shows its suggestions (decided 2026-12-09): once in each profile, which a marker file
// in it records, so whatever the user chooses in about:settings afterwards, no engine included, stays.
// NB: Upstream writes "no engine" on every save, so a profile that has one never chose it, and is given Google too. One
//     whose user picked an engine keeps it.
static void choose_default_search_engine(SwiftUIHubConnection& connection, ByteString const& config_directory)
{
    auto marker = LexicalPath::join(config_directory, "SearchEngineDefaulted"sv).string();
    if (!Core::System::stat(marker).is_error())
        return;
    auto* settings = connection.mutable_settings();
    if (!settings)
        return;
    if (!settings->search_engine_settings().engine.has_value()) {
        auto google = settings->find_search_engine_by_name("Google"sv);
        if (!google.has_value())
            return;
        settings->set_search_engine_settings({ .engine = move(google), .suggestions = true });
    }
    if (auto file = Core::File::open(marker, Core::File::OpenMode::Write); file.is_error())
        warnln("Unable to record that the search engine was chosen: {}", file.error());
}

ErrorOr<HubLaunch> launch_hub(Vector<ByteString> const& browser_arguments)
{
    VERIFY(pthread_main_np());
    observe_ui_info_changes();
    auto hub_path = TRY(hub_executable_path());

    IPC::MessageBuffer ui_info_buffer;
    IPC::Encoder encoder { ui_info_buffer };
    TRY(encoder.encode(current_ui_info()));

    Vector<ByteString> hub_arguments;
    if (!chooses_profile(browser_arguments)) {
        auto* profile_path = default_profile_path();
        if (!is_development_build())
            copy_profile_from_before_the_name(profile_path);
        hub_arguments.append(ByteString::formatted("--profile-path={}", [profile_path UTF8String]));
    }
    hub_arguments.extend(browser_arguments);
    // NB: When macOS launches the browser to open a URL or a file, the URL is in a launch Apple event to this process,
    //     never in argv. The Hub opens it like a URL from the command line.
    hub_arguments.extend(take_urls_from_launch_apple_events());
    hub_arguments.append(ByteString::formatted("--ui-info={}", encode_hex(ui_info_buffer.data().span())));
    hub_arguments.append(ByteString::formatted("--ui-pid={}", Core::System::getpid()));

    // NB: This must answer while the main thread waits for the Hub to initialize, so it answers on its own thread.
    auto hub_bootstrap = adopt_ref(*new HubBootstrap);
    IPC::MachBootstrapListener bootstrap_listener { WebView::mach_server_name_for_process("Ladybird-UI"sv, Core::System::getpid()) };
    if (!bootstrap_listener.is_initialized())
        return Error::from_string_literal("Unable to start the Mach server for the Hub");
    bootstrap_listener.on_bootstrap_request = [hub_bootstrap](IPC::MachBootstrapListener::BootstrapRequest request) {
        if (auto result = hub_bootstrap->server.handle_bootstrap_request(request.pid, move(request.reply_port)); result.is_error())
            dbgln("Unable to bootstrap the Hub: {}", result.error());
    };
    hub_arguments.append(ByteString::formatted("--ui-mach-server={}", bootstrap_listener.server_port_name()));

    Core::ProcessSpawnOptions spawn_options {
        .name = "ladybird-hub"sv,
        .executable = hub_path,
        .arguments = hub_arguments,
    };

    auto port_a_recv = TRY(Core::MachPort::create_with_right(Core::MachPort::PortRight::Receive));
    auto port_a_send = TRY(port_a_recv.insert_right(Core::MachPort::MessageRight::MakeSend));
    auto port_b_recv = TRY(Core::MachPort::create_with_right(Core::MachPort::PortRight::Receive));
    auto port_b_send = TRY(port_b_recv.insert_right(Core::MachPort::MessageRight::MakeSend));

    // The Hub may receive startup messages before it has constructed its transport.
    IPC::Transport::raise_receive_queue_limit(port_b_recv);

    auto transport = TRY(IPC::Transport::create(move(port_a_recv), move(port_b_send)));

    Optional<Core::Process> spawned_process;
    {
        MutexLocker child_registration_locker(hub_bootstrap->server.child_registration_lock());
        spawned_process = TRY(Core::Process::spawn(spawn_options));
        hub_bootstrap->server.register_child_transport(spawned_process->pid(), IPC::TransportBootstrapMachPorts { move(port_b_recv), move(port_a_send) });
    }
    auto process = spawned_process.release_value();

    HubLaunch launch;
    auto connection = adopt_ref(*new SwiftUIHubConnection(move(transport)));

    // The Hub can find that there is nothing for us to do, as when another process has this profile and takes our URLs.
    // It ends right away then.
    // FIXME: The Qt frontend offers to end a browser with this profile that doesn't answer, and tries again. Do that.
    auto state_or_error = connection->try_initialize();
    if (state_or_error.is_error()) {
        launch.exit_status = TRY(process.wait_for_termination());
        return launch;
    }

    connection->did_initialize();
    connection->did_change_settings(state_or_error.value().settings_json);
    choose_default_search_engine(*connection, state_or_error.value().config_directory);
    BrowserData::create(state_or_error.value().data_directory, state_or_error.value().config_directory, state_or_error.value().uses_sql_database);
    SwiftUIDownloads::the().set_downloads(state_or_error.value().downloads);
    // NB: Before any window opens, so the first page can be one of them.
    WebUIPages::the().register_pages();
    launch.connection = move(connection);
    launch.process = move(process);
    launch.initial_state = state_or_error.release_value();
    return launch;
}

}

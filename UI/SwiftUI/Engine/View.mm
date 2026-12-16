/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <AppKit/AppKit.h>

#include <AK/HashMap.h>
#include <AK/Time.h>
#include <LibCore/Resource.h>
#include <LibGfx/Palette.h>
#include <LibGfx/SystemTheme.h>
#include <LibWebView/StringConversionsMacOS.h>
#include <UI/Qt/PlatformColors.h>
#include <UI/SwiftUI/Engine/HubConnection.h>
#include <UI/SwiftUI/Engine/View.h>

namespace Ladybird {

static HashMap<u64, SwiftUIView*> s_views;

// The screens, in device pixels, measured like the Qt frontend's: from the top-left of the main screen, downward.
static WebView::ViewImplementation::ScreenRects current_screen_rects()
{
    WebView::ViewImplementation::ScreenRects result;
    auto* screens = NSScreen.screens;
    if (screens.count == 0)
        return result;
    // NB: AppKit measures from the bottom-left of the first screen, the one with the menu bar, upward.
    auto main_screen_height = screens.firstObject.frame.size.height;
    for (NSScreen* screen in screens) {
        auto scale = screen.backingScaleFactor;
        auto to_device_pixels = [&](NSRect rect) {
            auto top = main_screen_height - NSMaxY(rect);
            return Web::DevicePixelRect(rect.origin.x * scale, top * scale, rect.size.width * scale, rect.size.height * scale);
        };
        result.rects.append(to_device_pixels(screen.frame));
        result.available_rects.append(to_device_pixels(screen.visibleFrame));
    }
    return result;
}

// The colors pages get for system colors (form controls, scrollbars, CSS system colors), from the engine's own theme
// files, with the system's text selection color, which follows the user's highlight color, as the Qt frontend on macOS
// does (LAD-41).
static ErrorOr<Core::AnonymousBuffer> system_theme(bool dark)
{
    auto theme_file = dark ? "Dark"sv : "Default"sv;
    auto theme_ini = TRY(Core::Resource::load_from_uri(TRY(String::formatted("resource://themes/{}.ini", theme_file))));
    auto theme = TRY(Gfx::load_system_theme(theme_ini->filesystem_path().to_byte_string()));
    auto palette = Gfx::Palette(Gfx::PaletteImpl::create_with_anonymous_buffer(theme));
    palette.set_color(Gfx::ColorRole::Selection, macos_web_selection_color(dark ? Web::CSS::PreferredColorScheme::Dark : Web::CSS::PreferredColorScheme::Light));
    palette.set_color(Gfx::ColorRole::LightSelection, macos_web_selection_color(Web::CSS::PreferredColorScheme::Light));
    palette.set_color(Gfx::ColorRole::DarkSelection, macos_web_selection_color(Web::CSS::PreferredColorScheme::Dark));
    palette.set_color(Gfx::ColorRole::InactiveSelection, macos_web_inactive_selection_color());
    return theme;
}

// The system's appearance changed (light or dark, or the highlight color): every page takes it, as in the Qt frontend's
// update_palette.
void SwiftUIView::update_appearance_of_all_views(bool websites_prefer_dark)
{
    auto* hub = SwiftUIHubConnection::the_if_connected();
    if (!hub)
        return;
    auto theme = system_theme(websites_prefer_dark);
    if (theme.is_error())
        return;
    for (auto& [view_id, view] : s_views) {
        hub->async_view_set_page_background_color_to_system_canvas(view_id, websites_prefer_dark);
        hub->async_view_set_system_theme(view_id, theme.value());
        hub->async_view_update_interface_color_scheme(view_id);
    }
}

ErrorOr<NonnullOwnPtr<SwiftUIView>> SwiftUIView::create(DisplayMetadata const& metadata)
{
    auto* hub = SwiftUIHubConnection::the_if_connected();
    if (!hub)
        return Error::from_string_literal("The Hub is not connected");

    auto response = hub->create_view({
        .is_private = metadata.is_private ? WebView::IsPrivate::Yes : WebView::IsPrivate::No,
        .device_pixel_ratio = metadata.device_pixel_ratio,
        .maximum_frames_per_second = metadata.maximum_frames_per_second,
        .display_id = metadata.display_id,
        .high_dynamic_range_headroom = {},
        .system_theme = TRY(system_theme(metadata.websites_prefer_dark)),
        .screen_rects = current_screen_rects(),
        .owner_view_id = {},
        .websites_prefer_dark = metadata.websites_prefer_dark,
        .is_tab = true,
        .container_id = metadata.container_id,
    });
    if (response.view_id() == 0)
        return Error::from_string_literal("The Hub could not open a view");

    return adopt_nonnull_own_or_enomem(new (nothrow) SwiftUIView(response.view_id(), response.take_state(), metadata.is_private));
}

ErrorOr<NonnullOwnPtr<SwiftUIView>> SwiftUIView::adopt(u64 view_id, bool websites_prefer_dark, bool is_private)
{
    auto* hub = SwiftUIHubConnection::the_if_connected();
    if (!hub)
        return Error::from_string_literal("The Hub is not connected");
    if (find(view_id))
        return Error::from_string_literal("The view already has a tab");

    auto state = hub->try_view_description(view_id);
    if (state.is_error())
        return Error::from_string_literal("The Hub did not describe the view");

    auto view = TRY(adopt_nonnull_own_or_enomem(new (nothrow) SwiftUIView(view_id, state.release_value(), is_private)));
    // NB: The Hub opened the view without knowing what the UI knows of the screens and the theme, as in the Qt frontend.
    hub->async_view_set_system_theme(view_id, TRY(system_theme(websites_prefer_dark)));
    view->update_screen_rects();
    return view;
}

// Whether an assistive technology, such as VoiceOver, has asked the browser about a page (LAD-44). Until one has, no
// page's accessibility tree is fetched: building it costs every page.
static bool s_assistive_technology_is_active = false;

SwiftUIView::SwiftUIView(u64 view_id, Hub::ViewState state, bool is_private)
    : m_view_id(view_id)
    , m_is_private(is_private)
    , m_state(move(state))
    , m_accessibility_manager(make<WebView::AccessibilityTreeManager>())
{
    s_views.set(m_view_id, this);
    // Live regions are announced whichever tab they're in, as in the Qt frontend.
    m_accessibility_manager->on_live_region_changed = [](String text, String live_value) {
        if (text.is_empty())
            return;
        auto* announcement = WebView::string_to_ns_string(text);
        auto priority = live_value == "assertive"sv ? NSAccessibilityPriorityHigh : NSAccessibilityPriorityMedium;
        NSAccessibilityPostNotificationWithUserInfo(NSApp.mainWindow ?: (id)NSApp, NSAccessibilityAnnouncementRequestedNotification,
            @{ NSAccessibilityAnnouncementKey : announcement, NSAccessibilityPriorityKey : @(priority) });
    };
    if (s_assistive_technology_is_active) {
        m_posted_initial_accessibility_focus = false;
        fetch_accessibility_tree();
    }
    // NB: Only normal tabs go in the session store. A private tab's history stays in its page.
    if (auto* hub = SwiftUIHubConnection::the_if_connected(); hub && !is_private)
        hub->async_view_set_reports_session_history(m_view_id, true);
}

SwiftUIView::~SwiftUIView()
{
    s_views.remove(m_view_id);
    // A page that is gone can't keep its window open.
    auto pending_close_preflights = move(m_pending_close_preflights);
    for (auto& [request_id, on_complete] : pending_close_preflights)
        on_complete(true);
    if (auto* hub = SwiftUIHubConnection::the_if_connected(); hub && !m_is_closed) {
        hub->async_destroy_view(m_view_id);
        if (m_has_page_host)
            hub->async_page_host_destroy(m_view_id);
    }
}

void SwiftUIView::close(OwnPtr<SwiftUIView> view)
{
    if (!view)
        return;
    view->m_is_closed = true;
    s_views.remove(view->m_view_id);
    if (auto* hub = SwiftUIHubConnection::the_if_connected()) {
        // The page is unloaded first, as when a tab closes in the Qt frontend, so its pagehide and unload handlers run
        // (and a sendBeacon() in them goes out). The user already agreed to leave it, so it doesn't prompt.
        hub->async_view_prepare_for_immediate_close(view->m_view_id);
        hub->async_destroy_view(view->m_view_id);
        if (view->m_has_page_host)
            hub->async_page_host_destroy(view->m_view_id);
    }

    // NB: Clearing a Function while it runs is deferred until it returns; destroying one is not allowed.
    view->on_change = nullptr;
    view->on_remote_layer_change = nullptr;
    view->on_frame_presented = nullptr;
    view->on_open_new_view = nullptr;
    view->on_activate_tab = nullptr;
    view->on_close_request = nullptr;
    view->on_request_before_unload = nullptr;
    view->on_request_alert = nullptr;
    view->on_request_confirm = nullptr;
    view->on_request_prompt = nullptr;
    view->on_request_set_prompt_text = nullptr;
    view->on_request_accept_dialog = nullptr;
    view->on_request_dismiss_dialog = nullptr;
    view->on_before_browser_initiated_navigation = nullptr;
    view->on_request_select_dropdown = nullptr;
    view->on_close_select_dropdown = nullptr;
    view->on_request_file_picker = nullptr;
    view->on_request_color_picker = nullptr;
    view->on_request_date_picker = nullptr;
    view->on_find_in_page_result = nullptr;
    view->on_submit_sign_in_form = nullptr;
    view->on_interact_with_sign_in_field = nullptr;
    view->on_check_for_sign_in_form = nullptr;
    view->on_request_context_menu = nullptr;
    view->on_request_permission = nullptr;
    view->on_request_external_url_confirmation = nullptr;
    view->on_finish_handling_mouse_event = nullptr;
    view->on_fullscreen_window = nullptr;
    view->on_exit_fullscreen_window = nullptr;
    view->on_pointer_lock_change = nullptr;
    view->on_request_screenshot = nullptr;
    view->on_performance_stats = nullptr;
    view->on_content_blocking_change = nullptr;
    view->on_accessibility_tree_update = nullptr;
    view->on_accessibility_focus_change = nullptr;
    view->m_pending_frame_snapshots.clear();
    view->on_picture_in_picture_control_activated = nullptr;
    view->on_cancel_permission_prompt = nullptr;
    view->on_request_passkey_choice = nullptr;
    view->on_request_security_key_prompt = nullptr;
    view->on_update_phone_prompt = nullptr;
    view->on_request_pin = nullptr;
    view->on_show_passkey_message = nullptr;
    view->on_dismiss_passkey_prompt = nullptr;
    view->on_request_dictionary_lookup = nullptr;
    view->on_unhandled_key_event = nullptr;
    view->on_cursor_change = nullptr;
    view->on_tooltip_change = nullptr;
    view->on_input_method_state_change = nullptr;
    view->on_session_history_changed = nullptr;

    auto* leaked = view.leak_ptr();
    dispatch_async(dispatch_get_main_queue(), ^{
        delete leaked;
    });
}

SwiftUIView* SwiftUIView::find(u64 view_id)
{
    return s_views.get(view_id).value_or(nullptr);
}

void SwiftUIView::load(URL::URL const& url)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_load(m_view_id, url, Web::Bindings::NavigationHistoryBehavior::Auto);
}

void SwiftUIView::load(Web::HTML::PreparedNavigationDescriptor navigation)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_load_navigation(m_view_id, move(navigation));
}

void SwiftUIView::go_back()
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_traverse_the_history_by_delta(m_view_id, -1);
}

void SwiftUIView::go_forward()
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_traverse_the_history_by_delta(m_view_id, 1);
}

void SwiftUIView::toggle_page_mute_state()
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_toggle_page_mute_state(m_view_id);
}

void SwiftUIView::did_change_tab_indicator(WebView::TabIndicator indicator, bool visible)
{
    if (visible == tab_indicator_visible(indicator))
        return;
    if (visible)
        m_visible_tab_indicators.append(indicator);
    else
        m_visible_tab_indicators.remove_all_matching([&](auto shown) { return shown == indicator; });
    if (on_change)
        on_change();
}

void SwiftUIView::reload()
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_reload(m_view_id, WebView::BypassCache::No);
}

void SwiftUIView::reload_bypassing_cache()
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_reload(m_view_id, WebView::BypassCache::Yes);
}

void SwiftUIView::set_next_history_visit_transition(WebView::HistoryVisitTransition transition)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_set_next_history_visit_transition(m_view_id, transition);
}

void SwiftUIView::find_in_page(Utf16String const& query, bool case_sensitive)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_find_in_page(m_view_id, query, case_sensitive ? CaseSensitivity::CaseSensitive : CaseSensitivity::CaseInsensitive);
}

void SwiftUIView::did_show_permission_prompt(WebView::PermissionPromptRequest const& request)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_did_show_permission_prompt(m_view_id, request);
}

void SwiftUIView::did_choose_permission_prompt_device(WebView::PermissionPromptRequest const& request, ByteString const& device_id)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_did_choose_permission_prompt_device(m_view_id, request, device_id);
}

void SwiftUIView::set_site_permission(URL::Origin const& origin, Web::Permissions::PermissionName name, Optional<WebView::PermissionDecision> decision)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_set_site_permission(m_view_id, origin, name, decision);
}

void SwiftUIView::translate_to(String const& language)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_translate_to(m_view_id, language);
}

void SwiftUIView::show_original()
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_show_original(m_view_id);
}

void SwiftUIView::download_translation_languages(String const& language)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_download_translation_languages(m_view_id, language);
}

void SwiftUIView::prefer_higher_quality_translation(bool prefers)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_prefer_higher_quality_translation(m_view_id, prefers);
}

void SwiftUIView::reset_site_permissions(URL::Origin const& origin)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_reset_site_permissions(m_view_id, origin);
}

bool SwiftUIView::look_up_selected_text_at(Gfx::IntPoint position)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        return hub->view_look_up_selected_text_at(m_view_id, position);
    return false;
}

void SwiftUIView::find_in_page_next_match()
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_find_in_page_next_match(m_view_id);
}

void SwiftUIView::find_in_page_previous_match()
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_find_in_page_previous_match(m_view_id);
}

void SwiftUIView::fill_sign_in_form(URL::URL const& url, String const& username, String const& password)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_fill_sign_in_form(m_view_id, url, username, password);
}

void SwiftUIView::check_for_sign_in_form()
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_check_for_sign_in_form(m_view_id);
}

void SwiftUIView::use_phone_for_passkey()
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_use_phone_for_passkey(m_view_id);
}

void SwiftUIView::find_in_page_end()
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_find_in_page_end(m_view_id);
}

void SwiftUIView::view_source()
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_get_source(m_view_id);
}

void SwiftUIView::undo()
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_undo(m_view_id);
}

void SwiftUIView::redo()
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_redo(m_view_id);
}

void SwiftUIView::cut_selection()
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_cut_selection(m_view_id);
}

void SwiftUIView::paste(bool plain_text_only)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_paste(m_view_id, plain_text_only ? Web::Clipboard::PasteMode::PlainTextOnly : Web::Clipboard::PasteMode::AllMimeTypes);
}

void SwiftUIView::select_all()
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_select_all(m_view_id);
}

void SwiftUIView::request_selected_text(Function<void(Optional<ByteString>)> on_text)
{
    auto* hub = SwiftUIHubConnection::the_if_connected();
    if (!hub) {
        on_text({});
        return;
    }
    auto request_id = m_next_selected_text_request_id++;
    m_pending_selected_text.set(request_id, move(on_text));
    hub->async_view_request_selected_text(m_view_id, request_id);
}

void SwiftUIView::did_get_selected_text(u64 request_id, Optional<ByteString> text)
{
    if (auto on_text = m_pending_selected_text.take(request_id); on_text.has_value())
        (*on_text)(move(text));
}

void SwiftUIView::stop_loading()
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_stop_loading(m_view_id);
}

void SwiftUIView::zoom_in()
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_zoom_in(m_view_id);
}

void SwiftUIView::zoom_out()
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_zoom_out(m_view_id);
}

void SwiftUIView::reset_zoom()
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_reset_zoom(m_view_id);
}

bool SwiftUIView::restore_session_history_from_snapshot(WebView::SessionHistorySnapshot snapshot)
{
    auto* hub = SwiftUIHubConnection::the_if_connected();
    if (!hub)
        return false;
    auto response = hub->try_view_restore_session_history_from_snapshot(m_view_id, move(snapshot));
    return !response.is_error() && response.value();
}

void SwiftUIView::did_change_session_history(WebView::SessionHistorySnapshot snapshot, URL::URL url)
{
    if (on_session_history_changed)
        on_session_history_changed(move(snapshot), move(url));
}

bool SwiftUIView::needs_beforeunload_check() const
{
    auto* hub = SwiftUIHubConnection::the_if_connected();
    if (!hub)
        return false;
    auto response = hub->try_view_needs_beforeunload_check(m_view_id);
    return !response.is_error() && response.value();
}

void SwiftUIView::request_close_preflight(Function<void(bool may_close)> on_complete)
{
    auto* hub = SwiftUIHubConnection::the_if_connected();
    if (!hub) {
        on_complete(true);
        return;
    }
    auto request_id = m_next_request_id++;
    m_pending_close_preflights.set(request_id, move(on_complete));
    hub->async_view_request_close_preflight(m_view_id, request_id);
}

void SwiftUIView::set_marked_text_from_input_method(Utf16String const& text)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected(); hub && !m_is_closed)
        hub->async_view_set_marked_text_from_input_method(m_view_id, text);
}

void SwiftUIView::commit_text_from_input_method(Utf16String const& text, i32 replacement_start, i32 replacement_length)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected(); hub && !m_is_closed)
        hub->async_view_commit_text_from_input_method(m_view_id, text, replacement_start, replacement_length);
}

void SwiftUIView::alert_closed()
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected(); hub && !m_is_closed)
        hub->async_view_alert_closed(m_view_id);
}

void SwiftUIView::confirm_closed(bool accepted)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected(); hub && !m_is_closed)
        hub->async_view_confirm_closed(m_view_id, accepted);
}

void SwiftUIView::prompt_closed(Optional<Utf16String> response)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected(); hub && !m_is_closed)
        hub->async_view_prompt_closed(m_view_id, move(response));
}

// The answer names the request whose menu the choice was made in: the engine drops the answer to any other.
void SwiftUIView::select_dropdown_closed(Optional<u32> selected_item_id)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected(); hub && !m_is_closed)
        hub->async_view_select_dropdown_closed(m_view_id, m_select_dropdown_request_id, selected_item_id);
}

void SwiftUIView::did_request_select_dropdown(u64 request_id, Gfx::IntRect select_rect, float, Vector<Web::HTML::SelectItem> items)
{
    m_select_dropdown_request_id = request_id;
    // NB: The menu opens under the select and is at least as wide, as before the Hub sent the select's whole rectangle.
    if (on_request_select_dropdown)
        on_request_select_dropdown(select_rect.bottom_left(), select_rect.width(), move(items));
}

void SwiftUIView::did_close_select_dropdown()
{
    if (on_close_select_dropdown)
        on_close_select_dropdown();
}

void SwiftUIView::file_picker_closed(Vector<Web::HTML::SelectedFile> selected_files)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected(); hub && !m_is_closed)
        hub->async_view_file_picker_closed(m_view_id, move(selected_files));
}

void SwiftUIView::color_picker_update(Optional<Color> picked_color, Web::HTML::ColorPickerUpdateState state)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected(); hub && !m_is_closed)
        hub->async_view_color_picker_update(m_view_id, picked_color, state);
}

void SwiftUIView::date_picker_closed(Optional<Utf16String> picked_value)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected(); hub && !m_is_closed)
        hub->async_view_date_picker_closed(m_view_id, move(picked_value));
}

void SwiftUIView::did_finish_close_preflight(u64 request_id, bool may_close)
{
    if (auto on_complete = m_pending_close_preflights.take(request_id); on_complete.has_value())
        (*on_complete)(may_close);
}

// NB: The Hub gives a remote layer to a page host, which shows one of its views. Every view here has a host of its own,
//     with the view's ID, as each page view of a window has its own layer.
void SwiftUIView::request_remote_layer()
{
    auto* hub = SwiftUIHubConnection::the_if_connected();
    if (!hub || m_has_page_host)
        return;
    m_has_page_host = true;
    hub->async_page_host_create(m_view_id);
    hub->async_view_set_page_host(m_view_id, m_view_id);
    hub->async_page_host_show_view(m_view_id, m_view_id);
}

void SwiftUIView::set_viewport(Gfx::IntSize device_pixel_size, double device_pixel_ratio)
{
    m_viewport_size = device_pixel_size;
    m_device_pixel_ratio = device_pixel_ratio;
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_set_viewport(m_view_id, device_pixel_size.to_type<Web::DevicePixels>(), device_pixel_ratio);
}

void SwiftUIView::set_window_size(Gfx::IntSize size)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_set_window_size(m_view_id, size);
}

void SwiftUIView::set_current_tab_of_window(bool current_tab_of_window)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_set_current_tab_of_window(m_view_id, current_tab_of_window);
}

void SwiftUIView::set_window_position(Gfx::IntPoint position)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_set_window_position(m_view_id, position);
}

void SwiftUIView::update_screen_rects()
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_set_screen_rects(m_view_id, current_screen_rects());
}

void SwiftUIView::set_visible(bool visible)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_set_system_visibility_state(m_view_id, visible ? Web::HTML::VisibilityState::Visible : Web::HTML::VisibilityState::Hidden);
}

void SwiftUIView::begin_synchronized_resize(u64 token)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_page_host_begin_synchronized_resize(m_view_id, token);
}

bool SwiftUIView::await_synchronized_resize_frame(u64 token, Gfx::IntSize device_pixel_size, AK::Duration timeout)
{
    auto* hub = SwiftUIHubConnection::the_if_connected();
    if (!hub)
        return false;
    hub->async_page_host_await_synchronized_resize_frame(m_view_id, token, device_pixel_size);

    auto deadline = MonotonicTime::now() + timeout;
    for (;;) {
        auto message = hub->wait_for_specific_endpoint_message_until<Messages::HubClient::PageHostDidHoldSynchronizedResizeFrame>(deadline);
        if (!message)
            return false;
        if (message->page_host_id() == m_view_id && message->token() == token)
            return true;
    }
}

void SwiftUIView::commit_synchronized_resize(u64 token, AK::Duration timeout)
{
    auto* hub = SwiftUIHubConnection::the_if_connected();
    if (!hub)
        return;
    hub->async_page_host_commit_synchronized_resize(m_view_id, token);

    auto deadline = MonotonicTime::now() + timeout;
    for (;;) {
        auto message = hub->wait_for_specific_endpoint_message_until<Messages::HubClient::PageHostDidCommitSynchronizedResize>(deadline);
        if (!message || (message->page_host_id() == m_view_id && message->token() == token))
            return;
    }
}

void SwiftUIView::did_set_remote_layer(u32 context_id)
{
    m_remote_layer_context_id = context_id;
    if (on_remote_layer_change)
        on_remote_layer_change();
}

void SwiftUIView::did_present_frame_in_remote_layer(Gfx::IntSize, double)
{
    if (on_frame_presented)
        on_frame_presented();
}

void SwiftUIView::enqueue_key_event(Web::KeyEvent event)
{
    auto* hub = SwiftUIHubConnection::the_if_connected();
    if (!hub)
        return;
    auto input_id = m_next_input_id++;
    m_input_in_hub.set(input_id, move(event.browser_data));
    hub->async_view_enqueue_key_event(m_view_id, input_id, event.clone_without_browser_data());
}

void SwiftUIView::enqueue_mouse_event(Web::MouseEvent event)
{
    auto* hub = SwiftUIHubConnection::the_if_connected();
    if (!hub)
        return;
    auto input_id = m_next_input_id++;
    if (event.browser_data)
        m_input_in_hub.set(input_id, move(event.browser_data));
    hub->async_view_enqueue_mouse_event(m_view_id, input_id, event.clone_without_browser_data());
}

void SwiftUIView::set_has_system_focus(bool has_system_focus)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_set_has_system_focus(m_view_id, has_system_focus);
}

void SwiftUIView::did_finish_handling_key_event(u64 input_id, Web::KeyEvent event)
{
    if (auto browser_data = m_input_in_hub.take(input_id); browser_data.has_value())
        event.browser_data = browser_data.release_value();
    if (on_unhandled_key_event)
        on_unhandled_key_event(event);
}

void SwiftUIView::did_finish_handling_mouse_event(u64 input_id, Web::MouseEvent event, Web::EventResult result)
{
    if (auto browser_data = m_input_in_hub.take(input_id); browser_data.has_value())
        event.browser_data = browser_data.release_value();
    if (on_finish_handling_mouse_event)
        on_finish_handling_mouse_event(event, result);
}

void SwiftUIView::set_is_fullscreen(bool is_fullscreen)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_set_is_fullscreen(m_view_id, is_fullscreen ? Web::ViewportIsFullscreen::Yes : Web::ViewportIsFullscreen::No);
}

void SwiftUIView::deny_fullscreen_window()
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_deny_fullscreen_window(m_view_id);
}

void SwiftUIView::exit_fullscreen()
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_exit_fullscreen(m_view_id);
}

void SwiftUIView::set_scales_frames_to_fit(bool scales_frames_to_fit)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_set_scales_frames_to_fit(m_view_id, scales_frames_to_fit);
}

void SwiftUIView::enable_picture_in_picture_controls()
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_enable_picture_in_picture_controls(m_view_id);
}

void SwiftUIView::did_capture_pointer()
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_did_capture_pointer(m_view_id);
}

void SwiftUIView::exit_pointer_lock()
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_exit_pointer_lock(m_view_id);
}

void SwiftUIView::assistive_technology_did_appear()
{
    s_assistive_technology_is_active = true;
    if (m_requested_accessibility_tree)
        return;
    // As the Qt frontend's accessibilityActiveChanged(): no load announcement, and a page that's already loaded reports
    // where its focus is with its first tree.
    m_posted_initial_accessibility_focus = true;
    m_report_accessibility_focus_with_next_tree = !m_state.is_loading;
    fetch_accessibility_tree();
}

void SwiftUIView::fetch_accessibility_tree()
{
    m_requested_accessibility_tree = true;
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_request_accessibility_tree(m_view_id);
}

void SwiftUIView::did_receive_accessibility_tree(u64 sequence, WebView::EncodedAccessibilityTree const& tree)
{
    auto nodes = tree.decode();
    if (nodes.is_error()) {
        dbgln("Unable to decode the accessibility tree: {}", nodes.error());
        return;
    }
    m_accessibility_whole_tree_pending = false;
    m_accessibility_manager->update_tree(nodes.release_value(), sequence);
    did_update_accessibility_tree({});
}

void SwiftUIView::did_change_accessibility_tree(u64 base_sequence, u64 sequence, WebView::EncodedAccessibilityTreeDelta const& encoded_delta)
{
    // Once the whole tree has been asked for, every change before it arrives is to a tree this view doesn't hold.
    if (m_accessibility_whole_tree_pending)
        return;
    auto delta = encoded_delta.decode();
    auto removed_ids = delta.is_error() ? Optional<Vector<i64>> {} : m_accessibility_manager->apply_delta(delta.value(), base_sequence, sequence);
    if (!removed_ids.has_value()) {
        // A change that doesn't fit the tree held: start over from the whole tree.
        m_accessibility_whole_tree_pending = true;
        if (auto* hub = SwiftUIHubConnection::the_if_connected())
            hub->async_view_request_accessibility_tree(m_view_id);
        return;
    }
    did_update_accessibility_tree(removed_ids.release_value());
}

void SwiftUIView::did_change_accessibility_focus(i64 node_id)
{
    if (m_accessibility_manager->is_empty())
        return;
    m_accessibility_manager->set_focused_node(node_id);
    if (on_accessibility_focus_change)
        on_accessibility_focus_change(node_id);
}

void SwiftUIView::did_finish_load_for_accessibility()
{
    // Each load announces its page once.
    m_posted_initial_accessibility_focus = false;
    m_report_accessibility_focus_with_next_tree = false;
    if (!s_assistive_technology_is_active)
        return;
    // Once asked for, WebContent sends every change to the tree, a new document's whole tree included.
    if (m_requested_accessibility_tree) {
        if (!m_accessibility_whole_tree_pending)
            did_update_accessibility_tree(Vector<i64> {});
        return;
    }
    fetch_accessibility_tree();
}

void SwiftUIView::did_update_accessibility_tree(Optional<Vector<i64>> removed_ids)
{
    auto has_tree = !m_accessibility_manager->is_empty();
    auto announce_load = !m_posted_initial_accessibility_focus && has_tree;
    if (announce_load)
        m_posted_initial_accessibility_focus = true;
    auto report_focus = m_report_accessibility_focus_with_next_tree && has_tree;
    if (report_focus)
        m_report_accessibility_focus_with_next_tree = false;
    if (on_accessibility_tree_update)
        on_accessibility_tree_update(announce_load, report_focus, removed_ids);
}

void SwiftUIView::set_accessibility_text_value(i64 node_id, String value)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_set_accessibility_text_value(m_view_id, node_id, move(value));
}

void SwiftUIView::perform_accessibility_action(i64 node_id, String action)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_perform_accessibility_action(m_view_id, node_id, move(action), {});
}

void SwiftUIView::debug_request(StringView request, StringView argument)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_debug_request(m_view_id, request, argument);
}

void SwiftUIView::did_change_compositor_layers(Compositing::CompositorLayersDescription layers)
{
    m_compositor_layers = move(layers);
}

void SwiftUIView::set_compositor_layer_hidden(u64 layer_id, bool hidden)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_set_compositor_layer_hidden(m_view_id, layer_id, hidden);
}

void SwiftUIView::set_selected_compositor_layers(Vector<u64> layer_ids)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_set_selected_compositor_layers(m_view_id, move(layer_ids));
}

void SwiftUIView::show_only_compositor_layers(Vector<u64> layer_ids)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_show_only_compositor_layers(m_view_id, move(layer_ids));
}

void SwiftUIView::show_all_compositor_layers()
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_show_all_compositor_layers(m_view_id);
}

void SwiftUIView::reset_compositor_layer_raster_counts()
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_reset_compositor_layer_raster_counts(m_view_id);
}

void SwiftUIView::dump_gc_graph()
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_dump_gc_graph(m_view_id);
}

void SwiftUIView::take_frame_snapshot(Function<void(RefPtr<Gfx::Bitmap const>)> callback)
{
    auto* hub = SwiftUIHubConnection::the_if_connected();
    if (!hub) {
        callback(nullptr);
        return;
    }
    auto request_id = m_next_frame_snapshot_id++;
    m_pending_frame_snapshots.set(request_id, move(callback));
    hub->async_view_take_frame_snapshot(m_view_id, request_id);
}

void SwiftUIView::did_take_frame_snapshot(u64 request_id, Optional<Gfx::ShareableBitmap> snapshot)
{
    auto callback = m_pending_frame_snapshots.take(request_id);
    if (!callback.has_value())
        return;
    RefPtr<Gfx::Bitmap const> bitmap;
    if (snapshot.has_value() && snapshot->is_valid())
        bitmap = snapshot->bitmap();
    (*callback)(move(bitmap));
}

void SwiftUIView::save_screenshot(Gfx::Bitmap const& bitmap)
{
    auto shareable = bitmap.to_shareable_bitmap();
    if (auto* hub = SwiftUIHubConnection::the_if_connected(); hub && shareable.is_valid())
        hub->async_view_save_screenshot(m_view_id, move(shareable));
}

void SwiftUIView::take_and_save_screenshot(WebView::ViewImplementation::ScreenshotType type)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_take_and_save_screenshot(m_view_id, type);
}

void SwiftUIView::enqueue_pinch_event(Web::PinchEvent event)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_enqueue_pinch_event(m_view_id, event);
}

void SwiftUIView::release_input(u64 input_id)
{
    m_input_in_hub.remove(input_id);
}

void SwiftUIView::did_change_cursor(Gfx::Cursor cursor)
{
    m_cursor = move(cursor);
    if (on_cursor_change)
        on_cursor_change();
}

void SwiftUIView::did_change_tooltip(Optional<ByteString> tooltip)
{
    m_tooltip = move(tooltip);
    if (on_tooltip_change)
        on_tooltip_change();
}

void SwiftUIView::did_change_state(Hub::ViewState state)
{
    m_state = move(state);
    notify_change();
}

void SwiftUIView::did_change_title(Utf16String title)
{
    m_state.title = move(title);
    notify_change();
}

void SwiftUIView::did_change_url(URL::URL url)
{
    m_state.url = move(url);
    notify_change();
}

void SwiftUIView::did_change_loading_state(bool is_loading)
{
    m_state.is_loading = is_loading;
    notify_change();
}

void SwiftUIView::did_change_favicon(RefPtr<Gfx::Bitmap const> favicon)
{
    m_favicon = move(favicon);
    notify_change();
}

void SwiftUIView::notify_change()
{
    if (on_change)
        on_change();
}

}

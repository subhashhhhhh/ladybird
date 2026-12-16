/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <AK/Format.h>
#include <AK/JsonValue.h>
#include <LibGfx/ImageFormats/PNGWriter.h>
#include <LibCore/Process.h>
#include <LibWebView/URL.h>
#include <LibWebView/MediaSessionPlatformBackendMacOS.h>
#include <UI/Qt/DefaultBrowserMacOS.h>
#include <UI/Qt/ExternalURLHandler.h>
#include <LibWebView/NotificationBackendMacOS.h>
#include <UI/Qt/CaptureAuthorizerMacOS.h>
#include <UI/Qt/SpellCheckerMac.h>
#include <UI/SwiftUI/Engine/BrowserData.h>
#include <UI/SwiftUI/Engine/WebUIPages.h>
#include <UI/SwiftUI/Engine/HubConnection.h>
#include <UI/SwiftUI/Engine/View.h>

namespace Ladybird {

static SwiftUIHubConnection* s_the;

// For the tester's checks: the last picker requests the UI got, and what spell checking found.
static Vector<ByteString> s_picker_requests;
static u64 s_spell_checks;
static u64 s_spell_checks_answered;
static u64 s_spelling_errors;

static void note_picker_request(StringView name, bool handled)
{
    if (s_picker_requests.size() == 4)
        s_picker_requests.remove(0);
    s_picker_requests.append(ByteString::formatted("{}{}", name, handled ? "" : " (no handler, cancelled)"));
}

ByteString SwiftUIHubConnection::picker_request_log()
{
    if (s_picker_requests.is_empty())
        return "none";
    return ByteString::join(", "sv, s_picker_requests);
}

ByteString SwiftUIHubConnection::spell_check_summary()
{
    return ByteString::formatted("{} checks, {} answered, {} misspelled", s_spell_checks, s_spell_checks_answered, s_spelling_errors);
}

SwiftUIHubConnection::SwiftUIHubConnection(NonnullOwnPtr<IPC::Transport> transport)
    : HubClientDefaults(move(transport))
{
    s_the = this;
}

SwiftUIHubConnection::~SwiftUIHubConnection()
{
    // NB: A connection can outlive the one that took its place, as when a launch connects to a second Hub.
    if (s_the == this)
        s_the = nullptr;
}

SwiftUIHubConnection* SwiftUIHubConnection::the_if_connected()
{
    return s_the;
}

void SwiftUIHubConnection::did_initialize()
{
    m_did_initialize = true;
    set_peer_owns_this_process(true);
}

void SwiftUIHubConnection::did_ignore_message(StringView name)
{
    if (m_ignored_messages.set(name) != AK::HashSetResult::InsertedNewEntry)
        return;
    m_ignored_message_names.append(name);
    dbgln("SwiftUI: No handler yet for the Hub's message {}", name);
}

void SwiftUIHubConnection::view_state_changed(u64 view_id, Hub::ViewState state)
{
    if (auto* view = SwiftUIView::find(view_id))
        view->did_change_state(move(state));
}

void SwiftUIHubConnection::view_title_change(u64 view_id, Utf16String title)
{
    if (auto* view = SwiftUIView::find(view_id))
        view->did_change_title(move(title));
}

void SwiftUIHubConnection::view_url_change(u64 view_id, URL::URL url)
{
    if (auto* view = SwiftUIView::find(view_id))
        view->did_change_url(move(url));
}

void SwiftUIHubConnection::view_loading_state_change(u64 view_id, bool is_loading)
{
    if (auto* view = SwiftUIView::find(view_id))
        view->did_change_loading_state(is_loading);
}

void SwiftUIHubConnection::view_favicon_change(u64 view_id, Optional<Gfx::ShareableBitmap> favicon, Optional<URL::URL> icon_url, Vector<URL::URL> redirect_sources)
{
    auto* view = SwiftUIView::find(view_id);
    if (!view)
        return;
    RefPtr<Gfx::Bitmap const> bitmap;
    if (favicon.has_value() && favicon->is_valid())
        bitmap = favicon->bitmap();
    // The history keeps the favicon of the page, but not a private tab's.
    m_favicons.remove(view_id);
    if (bitmap && !view->is_private()) {
        if (auto* data = BrowserData::the()) {
            if (auto png = Gfx::PNGWriter::encode(*bitmap); !png.is_error()) {
                if (auto hash = data->favicon_store().add_favicon(png.release_value()); hash.has_value()) {
                    // The site's own /favicon.ico also stands in for its pages that have no icon, as in the Qt frontend.
                    auto const& page_url = view->state().url;
                    auto is_root = icon_url.has_value() && WebView::is_root_favicon(page_url, *icon_url);
                    data->history_store().update_favicon(page_url, *hash, is_root);
                    // A bookmark of the page shows its newest favicon, as in the Qt frontend; so does one of an address
                    // that redirected here.
                    data->bookmark_store().update_favicon(page_url, *hash, icon_url, redirect_sources);
                    m_favicons.set(view_id, ViewFavicon { hash.release_value(), is_root, move(icon_url), move(redirect_sources) });
                }
            }
        }
    }
    view->did_change_favicon(move(bitmap));
}

void SwiftUIHubConnection::page_host_set_remote_layer(u64 page_host_id, Compositing::RemoteLayerHostHandle host_handle)
{
    // NB: A view's page host has the view's ID (SwiftUIView::request_remote_layer).
    auto* view = SwiftUIView::find(page_host_id);
    if (!view)
        return;
    // NB: On macOS the Hub hands out CoreAnimation contexts. Any other kind can't be hosted here.
    auto context_id = host_handle.kind == Compositing::RemoteLayerHostKind::CoreAnimationContext ? static_cast<u32>(host_handle.id) : 0;
    view->did_set_remote_layer(context_id);
}

void SwiftUIHubConnection::view_did_present_frame_in_remote_layer(u64 view_id, Gfx::IntSize size, double device_pixel_ratio)
{
    if (auto* view = SwiftUIView::find(view_id))
        view->did_present_frame_in_remote_layer(size, device_pixel_ratio);
}

void SwiftUIHubConnection::view_finish_handling_key_event(u64 view_id, u64 input_id, Web::KeyEvent event)
{
    if (auto* view = SwiftUIView::find(view_id))
        view->did_finish_handling_key_event(input_id, move(event));
}

void SwiftUIHubConnection::view_finish_handling_mouse_event(u64 view_id, u64 input_id, Web::MouseEvent event, Web::EventResult result)
{
    if (auto* view = SwiftUIView::find(view_id))
        view->did_finish_handling_mouse_event(input_id, move(event), result);
}

void SwiftUIHubConnection::view_release_input(u64 view_id, u64 input_id)
{
    if (auto* view = SwiftUIView::find(view_id))
        view->release_input(input_id);
}

void SwiftUIHubConnection::view_cursor_change(u64 view_id, Gfx::Cursor cursor)
{
    if (auto* view = SwiftUIView::find(view_id))
        view->did_change_cursor(move(cursor));
}

void SwiftUIHubConnection::view_enter_tooltip_area(u64 view_id, ByteString tooltip)
{
    if (auto* view = SwiftUIView::find(view_id))
        view->did_change_tooltip(move(tooltip));
}

void SwiftUIHubConnection::view_leave_tooltip_area(u64 view_id)
{
    if (auto* view = SwiftUIView::find(view_id))
        view->did_change_tooltip({});
}

void SwiftUIHubConnection::app_open_new_tab(Vector<URL::URL> urls)
{
    if (on_open_new_tab)
        on_open_new_tab(move(urls));
}

void SwiftUIHubConnection::app_open_new_window(Vector<URL::URL> urls, WebView::IsPrivate is_private)
{
    if (on_open_new_window)
        on_open_new_window(move(urls), is_private);
}

void SwiftUIHubConnection::app_open_url_in_new_tab(URL::URL url, Web::HTML::ActivateTab activate_tab, Optional<u64> source_view_id, WebView::IsPrivate is_private)
{
    if (on_open_url_in_new_tab)
        on_open_url_in_new_tab(move(url), source_view_id, activate_tab, is_private);
}

void SwiftUIHubConnection::app_open_url_in_new_window(URL::URL url, WebView::IsPrivate is_private)
{
    if (on_open_new_window)
        on_open_new_window({ move(url) }, is_private);
}

void SwiftUIHubConnection::app_open_navigation_in_new_tab(Web::HTML::PreparedNavigationDescriptor navigation, Web::HTML::ActivateTab activate_tab, Optional<u64> source_view_id, WebView::IsPrivate is_private)
{
    if (on_open_navigation_in_new_tab)
        on_open_navigation_in_new_tab(move(navigation), source_view_id, activate_tab, is_private);
}

void SwiftUIHubConnection::app_open_navigation_in_new_window(Web::HTML::PreparedNavigationDescriptor navigation, WebView::IsPrivate is_private)
{
    if (on_open_navigation_in_new_window)
        on_open_navigation_in_new_window(move(navigation), is_private);
}

void SwiftUIHubConnection::app_open_urls_in_new_tabs(Vector<URL::URL> urls)
{
    if (!on_open_url_in_new_tab)
        return;
    // The first opens in front, as the Qt frontend's new window shows its first URL, and the rest behind it.
    for (size_t i = 0; i < urls.size(); ++i)
        on_open_url_in_new_tab(urls[i], {}, i == 0 ? Web::HTML::ActivateTab::Yes : Web::HTML::ActivateTab::No, WebView::IsPrivate::No);
}

void SwiftUIHubConnection::app_open_view_in_new_tab(u64 view_id, Optional<u64> source_view_id, WebView::IsPrivate is_private, Web::HTML::ActivateTab activate_tab)
{
    if (on_open_view_in_new_tab)
        on_open_view_in_new_tab(view_id, source_view_id, activate_tab, is_private);
    else
        async_destroy_view(view_id);
}

void SwiftUIHubConnection::view_open_new_view(u64 view_id, u64 new_view_id, Hub::ViewState, Web::HTML::ActivateTab activate_tab, Web::HTML::WebViewHints hints)
{
    if (auto* view = SwiftUIView::find(view_id); view && view->on_open_new_view)
        view->on_open_new_view(new_view_id, activate_tab, hints);
    else
        async_destroy_view(new_view_id);
}

void SwiftUIHubConnection::view_request_before_unload(u64 view_id, u64 answer_id, String)
{
    // NB: Without a UI to ask, the page is left, as the Qt frontend does.
    auto* view = SwiftUIView::find(view_id);
    if (!view || !view->on_request_before_unload) {
        async_view_answer(view_id, answer_id, true);
        return;
    }
    view->on_request_before_unload([view_id, answer_id](bool leave) {
        if (auto* hub = the_if_connected())
            hub->async_view_answer(view_id, answer_id, leave);
    });
}

void SwiftUIHubConnection::view_input_method_state_change(u64 view_id)
{
    // NB: The Hub sends the view's state, with the new input method state, before this.
    if (auto* view = SwiftUIView::find(view_id); view && view->on_input_method_state_change)
        view->on_input_method_state_change();
}

void SwiftUIHubConnection::view_request_alert(u64 view_id, Utf16String message)
{
    if (auto* view = SwiftUIView::find(view_id); view && view->on_request_alert)
        view->on_request_alert(message);
    else
        async_view_alert_closed(view_id);
}

void SwiftUIHubConnection::view_request_confirm(u64 view_id, Utf16String message)
{
    if (auto* view = SwiftUIView::find(view_id); view && view->on_request_confirm)
        view->on_request_confirm(message);
    else
        async_view_confirm_closed(view_id, false);
}

void SwiftUIHubConnection::view_request_prompt(u64 view_id, Utf16String message, Utf16String default_value)
{
    if (auto* view = SwiftUIView::find(view_id); view && view->on_request_prompt)
        view->on_request_prompt(message, default_value);
    else
        async_view_prompt_closed(view_id, {});
}

void SwiftUIHubConnection::view_request_set_prompt_text(u64 view_id, Utf16String message)
{
    if (auto* view = SwiftUIView::find(view_id); view && view->on_request_set_prompt_text)
        view->on_request_set_prompt_text(message);
}

void SwiftUIHubConnection::view_before_browser_initiated_navigation(u64 view_id)
{
    if (auto* view = SwiftUIView::find(view_id); view && view->on_before_browser_initiated_navigation)
        view->on_before_browser_initiated_navigation();
}

void SwiftUIHubConnection::view_request_accept_dialog(u64 view_id)
{
    if (auto* view = SwiftUIView::find(view_id); view && view->on_request_accept_dialog)
        view->on_request_accept_dialog();
}

void SwiftUIHubConnection::view_request_dismiss_dialog(u64 view_id)
{
    if (auto* view = SwiftUIView::find(view_id); view && view->on_request_dismiss_dialog)
        view->on_request_dismiss_dialog();
}

// The page closed its dropdown itself, as when its <select> went away: the menu goes, and nothing is answered.
void SwiftUIHubConnection::view_close_select_dropdown(u64 view_id)
{
    if (auto* view = SwiftUIView::find(view_id))
        view->did_close_select_dropdown();
}

void SwiftUIHubConnection::view_request_select_dropdown(u64 view_id, u64 request_id, Gfx::IntRect select_rect, float item_font_size, Vector<Web::HTML::SelectItem> items)
{
    // NB: The suggestions of a <datalist> come the same way, for a list under a field that keeps the keyboard. There is
    //     none here yet, so the page hears that nothing was chosen, and its field goes on as one without suggestions.
    if (!items.is_empty() && items.first().has<Web::HTML::DataListSuggestion>()) {
        async_view_select_dropdown_closed(view_id, request_id, {});
        return;
    }
    auto* view = SwiftUIView::find(view_id);
    note_picker_request("select dropdown"sv, view && view->on_request_select_dropdown);
    if (view && view->on_request_select_dropdown)
        view->did_request_select_dropdown(request_id, select_rect, item_font_size, move(items));
    else
        async_view_select_dropdown_closed(view_id, request_id, {});
}

void SwiftUIHubConnection::view_request_file_picker(u64 view_id, Web::HTML::FileFilter accepted_file_types, Web::HTML::AllowMultipleFiles allow_multiple_files)
{
    auto* view = SwiftUIView::find(view_id);
    note_picker_request("file picker"sv, view && view->on_request_file_picker);
    if (view && view->on_request_file_picker)
        view->on_request_file_picker(accepted_file_types, allow_multiple_files);
    else
        async_view_file_picker_closed(view_id, {});
}

void SwiftUIHubConnection::view_request_color_picker(u64 view_id, Color current_color)
{
    auto* view = SwiftUIView::find(view_id);
    note_picker_request("color picker"sv, view && view->on_request_color_picker);
    if (view && view->on_request_color_picker)
        view->on_request_color_picker(current_color);
    else
        async_view_color_picker_update(view_id, {}, Web::HTML::ColorPickerUpdateState::Closed);
}

void SwiftUIHubConnection::view_request_date_picker(u64 view_id, Utf16String input_type, Utf16String value, Utf16String minimum, Utf16String maximum)
{
    auto* view = SwiftUIView::find(view_id);
    note_picker_request("date picker"sv, view && view->on_request_date_picker);
    if (view && view->on_request_date_picker)
        view->on_request_date_picker(input_type, value, minimum, maximum);
    else
        async_view_date_picker_closed(view_id, {});
}

void SwiftUIHubConnection::view_session_history_changed(u64 view_id, WebView::SessionHistorySnapshot history, URL::URL url)
{
    if (auto* view = SwiftUIView::find(view_id))
        view->did_change_session_history(move(history), move(url));
}

void SwiftUIHubConnection::view_close_preflight_finished(u64 view_id, u64 request_id, bool may_close)
{
    if (auto* view = SwiftUIView::find(view_id))
        view->did_finish_close_preflight(request_id, may_close);
}

void SwiftUIHubConnection::view_activate_tab(u64 view_id)
{
    if (auto* view = SwiftUIView::find(view_id); view && view->on_activate_tab)
        view->on_activate_tab();
}

void SwiftUIHubConnection::view_close(u64 view_id)
{
    if (auto* view = SwiftUIView::find(view_id); view && view->on_close_request)
        view->on_close_request();
}

WebView::SpellChecker& SwiftUIHubConnection::spell_checker()
{
    // NB: Leaked, as the app's other static engine objects are, so that it isn't destroyed after the event loop at exit.
    static WebView::SpellChecker* s_spell_checker = create_platform_spell_checker().leak_ptr();
    return *s_spell_checker;
}

// As in the Qt frontend's HubConnection: the Hub picks its own tag for each document, and the system gets a tag of its
// own the first time one is used.
WebView::SpellChecker::DocumentTag SwiftUIHubConnection::spell_document_tag(i64 document_tag)
{
    return m_spell_document_tags.ensure(document_tag, [] { return spell_checker().create_document_tag(); });
}

void SwiftUIHubConnection::spell_checker_close_document(i64 document_tag)
{
    if (auto native_tag = m_spell_document_tags.take(document_tag); native_tag.has_value())
        spell_checker().close_document_tag(*native_tag);
}

// NB: Each answer goes to the connection that is open when it comes, as the system can answer after a reconnect.
u64 SwiftUIHubConnection::fetch_search_suggestions(String engine_name, String query, WebView::IsPrivate is_private, Function<void(RequestResponse)> on_response)
{
    auto request_id = m_next_request_id++;
    m_requests.set(request_id, move(on_response));
    async_fetch_search_suggestions(request_id, move(engine_name), move(query), is_private);
    return request_id;
}

void SwiftUIHubConnection::stop_request(u64 request_id)
{
    m_requests.remove(request_id);
    async_stop_request(request_id);
}

void SwiftUIHubConnection::request_finished(u64 request_id, bool had_network_error, Optional<u32> response_code, Vector<HTTP::Header> response_headers, ByteString body)
{
    if (auto on_response = m_requests.take(request_id); on_response.has_value())
        (*on_response)({ .had_network_error = had_network_error, .response_code = response_code, .headers = move(response_headers), .body = move(body) });
}

// The history keeps the pages visited, but not a private tab's.
void SwiftUIHubConnection::view_visited_page(u64 view_id, URL::URL url, Optional<String> title, WebView::HistoryVisitTransition transition)
{
    auto* view = SwiftUIView::find(view_id);
    auto* data = BrowserData::the();
    if (!view || !data || view->is_private())
        return;
    // NB: A tab that comes back with the session, or after its process crashed, was not visited again. The store would
    //     count it all the same (only its ranking leaves such loads out), and the count breaks ties among the most
    //     visited sites.
    if (transition == WebView::HistoryVisitTransition::Restore)
        return;
    data->history_store().record_visit(url, title, UnixDateTime::now(), transition);
}

void SwiftUIHubConnection::view_selected_text(u64 view_id, u64 request_id, Optional<ByteString> text)
{
    if (auto* view = SwiftUIView::find(view_id))
        view->did_get_selected_text(request_id, move(text));
}

void SwiftUIHubConnection::view_find_in_page(u64 view_id, size_t current_match_index, Optional<size_t> total_match_count)
{
    if (auto* view = SwiftUIView::find(view_id); view && view->on_find_in_page_result)
        view->on_find_in_page_result(current_match_index, total_match_count);
}

void SwiftUIHubConnection::view_request_context_menu(u64 view_id, WebView::ContextMenuRequest request)
{
    if (auto* view = SwiftUIView::find(view_id); view && view->on_request_context_menu)
        view->on_request_context_menu(request);
}

void SwiftUIHubConnection::view_did_submit_sign_in_form(u64 view_id, URL::URL url, String username, String password)
{
    if (auto* view = SwiftUIView::find(view_id); view && view->on_submit_sign_in_form)
        view->on_submit_sign_in_form(url, username, password);
}

void SwiftUIHubConnection::view_did_interact_with_sign_in_field(u64 view_id, URL::URL url, Gfx::IntRect field_rect)
{
    if (auto* view = SwiftUIView::find(view_id); view && view->on_interact_with_sign_in_field)
        view->on_interact_with_sign_in_field(url, field_rect);
}

void SwiftUIHubConnection::view_did_check_for_sign_in_form(u64 view_id, bool shows_sign_in_form)
{
    if (auto* view = SwiftUIView::find(view_id); view && view->on_check_for_sign_in_form)
        view->on_check_for_sign_in_form(shows_sign_in_form);
}

void SwiftUIHubConnection::view_link_hover(u64 view_id, URL::URL url)
{
    if (auto* view = SwiftUIView::find(view_id); view && view->on_link_hover)
        view->on_link_hover(url);
}

void SwiftUIHubConnection::view_link_unhover(u64 view_id)
{
    if (auto* view = SwiftUIView::find(view_id); view && view->on_link_unhover)
        view->on_link_unhover();
}

// The page asks to read the clipboard, as navigator.clipboard.readText() does, which waits on the user's answer.
void SwiftUIHubConnection::view_request_paste_confirmation(u64 view_id, u64 answer_id)
{
    auto* view = SwiftUIView::find(view_id);
    if (!view || !view->on_request_paste_confirmation) {
        async_view_answer(view_id, answer_id, false);
        return;
    }
    view->on_request_paste_confirmation([view_id, answer_id](bool answer) {
        if (auto* hub = the_if_connected())
            hub->async_view_answer(view_id, answer_id, answer);
    });
}

void SwiftUIHubConnection::view_cancel_paste_confirmation(u64 view_id)
{
    if (auto* view = SwiftUIView::find(view_id); view && view->on_cancel_paste_confirmation)
        view->on_cancel_paste_confirmation();
}

void SwiftUIHubConnection::view_page_background_color_change(u64 view_id, Gfx::Color color)
{
    if (auto* view = SwiftUIView::find(view_id); view && view->on_page_background_color_change)
        view->on_page_background_color_change(color);
}

void SwiftUIHubConnection::view_tab_indicator_change(u64 view_id, WebView::TabIndicator indicator, bool visible)
{
    if (auto* view = SwiftUIView::find(view_id))
        view->did_change_tab_indicator(indicator, visible);
}

void SwiftUIHubConnection::view_screen_wake_lock_state_changed(u64 view_id, Web::ScreenWakeLockState state)
{
    if (auto* view = SwiftUIView::find(view_id); view && view->on_screen_wake_lock_state_changed)
        view->on_screen_wake_lock_state_changed(state);
}

void SwiftUIHubConnection::view_show_validation_message(u64 view_id, Gfx::IntPoint position, Utf16String message)
{
    if (auto* view = SwiftUIView::find(view_id); view && view->on_show_validation_message)
        view->on_show_validation_message(position, message);
}

void SwiftUIHubConnection::view_request_dictionary_lookup(u64 view_id, WebView::DictionaryLookup lookup, Gfx::IntPoint position)
{
    if (auto* view = SwiftUIView::find(view_id); view && view->on_request_dictionary_lookup)
        view->on_request_dictionary_lookup(lookup, position);
}

// MARK: Camera, microphone, location and notifications, as the Qt frontend's HubConnection

WebView::CaptureAuthorizer& SwiftUIHubConnection::capture_authorizer()
{
    // NB: Never destroyed, as the spell checker.
    static auto* s_capture_authorizer = new Ladybird::CaptureAuthorizerMacOS;
    return *s_capture_authorizer;
}

void SwiftUIHubConnection::send_capture_authorizations()
{
    for (auto device : { WebView::CaptureDevice::Microphone, WebView::CaptureDevice::Camera })
        async_capture_authorization_changed(device, capture_authorizer().authorization(device));
}

void SwiftUIHubConnection::capture_request_authorization(WebView::CaptureDevice device)
{
    capture_authorizer().request_authorization(device, [device](WebView::CaptureAuthorization authorization) {
        if (auto* hub = SwiftUIHubConnection::the_if_connected())
            hub->async_capture_authorization_changed(device, authorization);
    });
}

void SwiftUIHubConnection::view_picture_in_picture_control_activated(u64 view_id, Compositing::PictureInPictureControl control)
{
    if (auto* view = SwiftUIView::find(view_id); view && view->on_picture_in_picture_control_activated)
        view->on_picture_in_picture_control_activated(control);
}

// The Picture-in-Picture windows are the bridge's (Bridge/PictureInPicture.mm).
void SwiftUIHubConnection::pip_open(u64 view_id, u64 owner_view_id, Gfx::IntSize video_size)
{
    if (!open_picture_in_picture_window(view_id, owner_view_id, video_size))
        async_pip_did_close(view_id, false);
}

void SwiftUIHubConnection::pip_hide(u64 view_id)
{
    hide_picture_in_picture_window(view_id);
}

void SwiftUIHubConnection::pip_set_video_size(u64 view_id, Gfx::IntSize video_size)
{
    set_picture_in_picture_video_size(view_id, video_size);
}

void SwiftUIHubConnection::pip_close(u64 view_id)
{
    // NB: A window holds the view, which lets the Hub's view go as it goes. With no window, nothing here ever held it.
    if (!close_picture_in_picture_window(view_id))
        async_destroy_view(view_id);
}

// What the pages play shows in Now Playing (Control Center and the menu bar), and the media keys control it, as in the
// Qt frontend (LAD-39).
void SwiftUIHubConnection::media_session_update(Optional<Web::MediaSession::MediaSessionState> state)
{
    static WebView::MediaSessionPlatformBackendMacOS* backend = [] {
        auto* backend = new WebView::MediaSessionPlatformBackendMacOS;
        backend->on_action = [](Web::Bindings::MediaSessionAction action, Optional<double> seek_offset, Optional<double> seek_time, Optional<bool> fast_seek) {
            if (auto* hub = SwiftUIHubConnection::the_if_connected())
                hub->async_media_session_action(action, seek_offset, seek_time, fast_seek);
        };
        return backend;
    }();
    backend->update(state);
}

// The crash screen shows from the view's state (crash_overlay_active), which the Hub sends with these (LAD-40).
void SwiftUIHubConnection::view_web_content_crashed(u64 view_id, WebView::ViewImplementation::WebContentCrashReason)
{
    if (auto* view = SwiftUIView::find(view_id); view && view->on_change)
        view->on_change();
}

void SwiftUIHubConnection::view_crash_overlay_state_change(u64 view_id, bool)
{
    if (auto* view = SwiftUIView::find(view_id); view && view->on_change)
        view->on_change();
}

OwnPtr<WebView::Translator> (*SwiftUIHubConnection::create_translator)() = nullptr;

WebView::Translator* SwiftUIHubConnection::translator()
{
    static auto* translator = [] {
        auto translator = create_translator ? create_translator() : nullptr;
        // The Hub decides what to offer for each page, so it hears whenever a language's download starts or finishes.
        if (translator) {
            translator->on_languages_changed = [] {
                if (auto* hub = SwiftUIHubConnection::the_if_connected())
                    hub->async_translator_languages_changed();
            };
        }
        return translator.leak_ptr();
    }();
    return translator;
}

void SwiftUIHubConnection::translator_detect_language(u64 request_id, Web::TranslationLanguageSample sample)
{
    auto* translator = SwiftUIHubConnection::translator();
    if (!translator) {
        async_translator_language_detected(request_id, {});
        return;
    }
    translator->detect_language(sample, [request_id](Optional<String> language) {
        if (auto* hub = SwiftUIHubConnection::the_if_connected())
            hub->async_translator_language_detected(request_id, language);
    });
}

void SwiftUIHubConnection::translator_target_languages(u64 request_id, String source_language, Vector<String> candidates)
{
    auto* translator = SwiftUIHubConnection::translator();
    if (!translator) {
        async_translator_target_languages_ready(request_id, {});
        return;
    }
    translator->target_languages(source_language, candidates, [request_id](Vector<WebView::Translator::TargetLanguage> target_languages) {
        if (auto* hub = SwiftUIHubConnection::the_if_connected())
            hub->async_translator_target_languages_ready(request_id, target_languages);
    });
}

void SwiftUIHubConnection::translator_create_session(u64 session_id, String source_language, String target_language, bool prefer_higher_quality)
{
    if (auto* translator = SwiftUIHubConnection::translator())
        m_translator_sessions.set(session_id, translator->create_session(source_language, target_language, prefer_higher_quality));
}

void SwiftUIHubConnection::translator_choose_session_model_again(u64 session_id, bool prefer_higher_quality)
{
    if (auto session = m_translator_sessions.get(session_id); session.has_value())
        translator()->choose_session_model_again(*session, prefer_higher_quality);
}

void SwiftUIHubConnection::translator_close_session(u64 session_id)
{
    if (auto session = m_translator_sessions.take(session_id); session.has_value())
        translator()->close_session(*session);
}

void SwiftUIHubConnection::translator_translate(u64 request_id, u64 session_id, Web::TranslationUnit unit)
{
    auto session = m_translator_sessions.get(session_id);
    if (!session.has_value()) {
        async_translator_translation_finished(request_id, {});
        return;
    }
    translator()->translate(*session, move(unit), [request_id](Optional<Vector<Web::TranslationRun>> runs) {
        if (auto* hub = SwiftUIHubConnection::the_if_connected())
            hub->async_translator_translation_finished(request_id, runs);
    });
}

void SwiftUIHubConnection::translator_open_language_download_settings()
{
    if (auto* translator = SwiftUIHubConnection::translator())
        translator->open_language_download_settings();
}

WebView::DefaultBrowser& SwiftUIHubConnection::default_browser()
{
    static auto* default_browser = [] {
        auto* browser = new DefaultBrowserMacOS;
        browser->on_status_change = [browser] {
            if (auto* hub = SwiftUIHubConnection::the_if_connected())
                hub->async_default_browser_status_changed(browser->status());
        };
        return browser;
    }();
    return *default_browser;
}

void SwiftUIHubConnection::refresh_default_browser_status()
{
    default_browser().refresh();
}

// Links such as mailto: and facetime: go to the app the system has for them, as in the Qt frontend (LAD-42).
void SwiftUIHubConnection::external_url_resolve_handler(u64 request_id, URL::URL url)
{
    Ladybird::resolve_external_url_handler(url, [request_id](RefPtr<WebView::ExternalURLHandler> handler) {
        auto* hub = SwiftUIHubConnection::the_if_connected();
        if (!hub)
            return;
        if (!handler) {
            hub->async_external_url_handler_resolved(request_id, Optional<u64> {}, String {}, false);
            return;
        }
        auto handler_id = hub->m_next_external_url_handler_id++;
        auto application_name = handler->application_name();
        auto is_ladybird = handler->is_ladybird();
        hub->m_external_url_handlers.set(handler_id, handler.release_nonnull());
        hub->async_external_url_handler_resolved(request_id, handler_id, move(application_name), is_ladybird);
    });
}

void SwiftUIHubConnection::external_url_launch(u64 handler_id, u64 request_id, URL::URL url)
{
    auto handler = m_external_url_handlers.get(handler_id);
    if (!handler.has_value()) {
        async_external_url_launched(request_id, false);
        return;
    }
    (*handler)->launch(url, [request_id](bool launched) {
        if (auto* hub = SwiftUIHubConnection::the_if_connected())
            hub->async_external_url_launched(request_id, launched);
    });
}

void SwiftUIHubConnection::external_url_release_handler(u64 handler_id)
{
    m_external_url_handlers.remove(handler_id);
}

void SwiftUIHubConnection::view_request_external_url_confirmation(u64 view_id, u64 answer_id, URL::URL url, URL::Origin initiator_origin, String application_name)
{
    auto* view = SwiftUIView::find(view_id);
    if (!view || !view->on_request_external_url_confirmation) {
        async_view_answer(view_id, answer_id, false);
        return;
    }
    view->on_request_external_url_confirmation(url, initiator_origin, application_name, [view_id, answer_id](bool answer) {
        if (auto* hub = SwiftUIHubConnection::the_if_connected())
            hub->async_view_answer(view_id, answer_id, answer);
    });
}

void SwiftUIHubConnection::default_browser_make_default()
{
    default_browser().make_default([](WebView::MakeDefaultBrowserResult const& result) {
        if (auto* hub = SwiftUIHubConnection::the_if_connected())
            hub->async_default_browser_make_default_finished(result.failed, result.system_message);
    });
}

void SwiftUIHubConnection::app_did_enable_devtools(u16 port)
{
    devtools_port_since_launch = Optional<u16> { port };
    if (on_devtools_change)
        on_devtools_change();
}

void SwiftUIHubConnection::app_gpu_painting_changed(bool gpu_painting_enabled)
{
    gpu_painting_since_launch = gpu_painting_enabled;
    if (on_devtools_change)
        on_devtools_change();
}

void SwiftUIHubConnection::app_did_disable_devtools()
{
    devtools_port_since_launch = Optional<u16> {};
    if (on_devtools_change)
        on_devtools_change();
}

void SwiftUIHubConnection::view_fullscreen_window(u64 view_id)
{
    auto* view = SwiftUIView::find(view_id);
    if (view && view->on_fullscreen_window)
        view->on_fullscreen_window();
    else
        async_view_deny_fullscreen_window(view_id);
}

void SwiftUIHubConnection::view_exit_fullscreen_window(u64 view_id)
{
    if (auto* view = SwiftUIView::find(view_id); view && view->on_exit_fullscreen_window)
        view->on_exit_fullscreen_window();
}

void SwiftUIHubConnection::view_pointer_lock_change(u64 view_id, bool locked, String host)
{
    auto* view = SwiftUIView::find(view_id);
    if (view && view->on_pointer_lock_change)
        view->on_pointer_lock_change(locked, host);
    else if (locked)
        async_view_exit_pointer_lock(view_id);
}

void SwiftUIHubConnection::view_performance_stats(u64 view_id, WebView::TabPerformanceStats stats)
{
    if (auto* view = SwiftUIView::find(view_id); view && view->on_performance_stats)
        view->on_performance_stats(stats);
}

void SwiftUIHubConnection::view_content_blocking_change(u64 view_id, WebView::ContentBlockingSnapshot snapshot)
{
    if (auto* view = SwiftUIView::find(view_id); view && view->on_content_blocking_change)
        view->on_content_blocking_change(snapshot);
}

void SwiftUIHubConnection::view_compositor_layers_change(u64 view_id, Compositing::CompositorLayersDescription layers)
{
    if (auto* view = SwiftUIView::find(view_id))
        view->did_change_compositor_layers(move(layers));
}

void SwiftUIHubConnection::view_request_screenshot(u64 view_id)
{
    if (auto* view = SwiftUIView::find(view_id); view && view->on_request_screenshot)
        view->on_request_screenshot();
}

void SwiftUIHubConnection::view_did_take_frame_snapshot(u64 view_id, u64 request_id, Optional<Gfx::ShareableBitmap> snapshot)
{
    if (auto* view = SwiftUIView::find(view_id))
        view->did_take_frame_snapshot(request_id, move(snapshot));
}

void SwiftUIHubConnection::view_request_permission(u64 view_id, u64 answer_id, WebView::PermissionPromptRequest request)
{
    auto* view = SwiftUIView::find(view_id);
    if (!view || !view->on_request_permission) {
        async_view_answer_permission_request(view_id, answer_id, Web::Permissions::PromptOutcome::Dismissed);
        return;
    }
    view->on_request_permission(request, [view_id, answer_id](Web::Permissions::PromptOutcome outcome) {
        if (auto* hub = SwiftUIHubConnection::the_if_connected())
            hub->async_view_answer_permission_request(view_id, answer_id, outcome);
    });
}

void SwiftUIHubConnection::view_cancel_permission_prompt(u64 view_id, WebView::PermissionPromptRequest request)
{
    if (auto* view = SwiftUIView::find(view_id); view && view->on_cancel_permission_prompt)
        view->on_cancel_permission_prompt(request);
}

// Passkeys (LAD-36), as the Qt frontend's HubConnection passes them on. A view that can't show a step leaves it.
void SwiftUIHubConnection::view_request_passkey_choice(u64 view_id, u64 answer_id, WebView::PasskeyChoiceKind kind, String rp_id, Vector<Utf16String> options)
{
    auto* view = SwiftUIView::find(view_id);
    if (!view || !view->on_request_passkey_choice) {
        async_view_answer_passkey_choice(view_id, answer_id, {});
        return;
    }
    view->on_request_passkey_choice(kind, rp_id, options, [view_id, answer_id](Optional<u32> index) {
        if (auto* hub = SwiftUIHubConnection::the_if_connected())
            hub->async_view_answer_passkey_choice(view_id, answer_id, index);
    });
}

void SwiftUIHubConnection::view_request_security_key_prompt(u64 view_id, u64 answer_id, WebView::SecurityKeyPromptKind kind, String rp_id, ByteBuffer qr_code)
{
    auto* view = SwiftUIView::find(view_id);
    if (!view || !view->on_request_security_key_prompt) {
        async_view_answer(view_id, answer_id, false);
        return;
    }
    view->on_request_security_key_prompt(kind, rp_id, qr_code, [view_id, answer_id] {
        if (auto* hub = SwiftUIHubConnection::the_if_connected())
            hub->async_view_answer(view_id, answer_id, false);
    });
}

void SwiftUIHubConnection::view_update_phone_prompt(u64 view_id, WebView::PhonePromptState state)
{
    if (auto* view = SwiftUIView::find(view_id); view && view->on_update_phone_prompt)
        view->on_update_phone_prompt(state);
}

void SwiftUIHubConnection::view_dismiss_passkey_prompt(u64 view_id)
{
    if (auto* view = SwiftUIView::find(view_id); view && view->on_dismiss_passkey_prompt)
        view->on_dismiss_passkey_prompt();
}

void SwiftUIHubConnection::view_request_pin(u64 view_id, u64 answer_id, WebView::PinPromptReason reason, String rp_id)
{
    auto* view = SwiftUIView::find(view_id);
    if (!view || !view->on_request_pin) {
        async_view_answer_pin(view_id, answer_id, {});
        return;
    }
    view->on_request_pin(reason, rp_id, [view_id, answer_id](Optional<String> pin) {
        if (auto* hub = SwiftUIHubConnection::the_if_connected())
            hub->async_view_answer_pin(view_id, answer_id, move(pin));
    });
}

void SwiftUIHubConnection::view_show_passkey_message(u64 view_id, WebView::PasskeyMessage message, String rp_id)
{
    if (auto* view = SwiftUIView::find(view_id); view && view->on_show_passkey_message)
        view->on_show_passkey_message(message, rp_id);
}

void SwiftUIHubConnection::app_focus_view_from_notification(u64 view_id)
{
    if (on_focus_view_from_notification)
        on_focus_view_from_notification(view_id);
}

void SwiftUIHubConnection::app_open_url_in_new_tab_from_notification(URL::URL url, Optional<u64> view_id, WebView::IsPrivate is_private)
{
    if (on_open_url_from_notification)
        on_open_url_from_notification(move(url), view_id, is_private);
}

Core::GeolocationProvider* SwiftUIHubConnection::ensure_geolocation_provider()
{
    if (m_geolocation_provider)
        return m_geolocation_provider.ptr();
    auto provider = Core::GeolocationProvider::create();
    if (provider.is_error()) {
        dbgln("Unable to create the geolocation provider: {}", provider.error());
        return nullptr;
    }
    m_geolocation_provider = provider.release_value();
    m_geolocation_provider->on_authorization_change = [this] {
        async_geolocation_authorization_changed(m_geolocation_provider->authorization());
    };
    async_geolocation_authorization_changed(m_geolocation_provider->authorization());
    return m_geolocation_provider.ptr();
}

static Core::GeolocationError geolocation_provider_unavailable_error()
{
    return { Core::GeolocationError::Type::PositionUnavailable, "The location provider is not available"_string };
}

void SwiftUIHubConnection::geolocation_start()
{
    (void)ensure_geolocation_provider();
}

void SwiftUIHubConnection::geolocation_request_position(u64 id)
{
    auto* provider = ensure_geolocation_provider();
    if (!provider) {
        async_geolocation_error(id, geolocation_provider_unavailable_error());
        return;
    }
    auto request = provider->request_current_position(
        [this, id](Core::GeolocationCoordinates coordinates) {
            m_geolocation_requests.remove(id);
            async_geolocation_position(id, coordinates);
        },
        [this, id](Core::GeolocationError error) {
            m_geolocation_requests.remove(id);
            async_geolocation_error(id, error);
        });
    if (request.is_error()) {
        async_geolocation_error(id, request.release_error());
        return;
    }
    m_geolocation_requests.set(id, request.value());
}

void SwiftUIHubConnection::geolocation_cancel_position_request(u64 id)
{
    if (auto request = m_geolocation_requests.take(id); request.has_value() && m_geolocation_provider)
        m_geolocation_provider->cancel_current_position_request(*request);
}

void SwiftUIHubConnection::geolocation_start_watching(u64 id)
{
    auto* provider = ensure_geolocation_provider();
    if (!provider) {
        async_geolocation_error(id, geolocation_provider_unavailable_error());
        return;
    }
    auto watch = provider->start_watching_position(
        [this, id](Core::GeolocationCoordinates coordinates) { async_geolocation_position(id, coordinates); },
        [this, id](Core::GeolocationError error) { async_geolocation_error(id, error); });
    if (watch.is_error()) {
        async_geolocation_error(id, watch.release_error());
        return;
    }
    m_geolocation_watches.set(id, watch.value());
}

void SwiftUIHubConnection::geolocation_stop_watching(u64 id)
{
    if (auto watch = m_geolocation_watches.take(id); watch.has_value() && m_geolocation_provider)
        m_geolocation_provider->stop_watching_position(*watch);
}

WebView::NotificationBackend& SwiftUIHubConnection::notification_backend()
{
    if (m_notification_backend)
        return *m_notification_backend;
    m_notification_backend = make<WebView::NotificationBackendMacOS>();
    m_notification_backend->on_shown = [](u64 id) {
        if (auto* hub = SwiftUIHubConnection::the_if_connected())
            hub->async_notification_shown(id);
    };
    m_notification_backend->on_failed = [](u64 id) {
        if (auto* hub = SwiftUIHubConnection::the_if_connected())
            hub->async_notification_failed(id);
    };
    m_notification_backend->on_clicked = [](u64 id) {
        if (auto* hub = SwiftUIHubConnection::the_if_connected())
            hub->async_notification_clicked(id);
    };
    m_notification_backend->on_closed = [](u64 id, WebView::NotificationBackend::ByUser by_user) {
        if (auto* hub = SwiftUIHubConnection::the_if_connected())
            hub->async_notification_closed(id, by_user == WebView::NotificationBackend::ByUser::Yes);
    };
    return *m_notification_backend;
}

void SwiftUIHubConnection::notification_show(u64 id, u64 page_id, Optional<u64> replaces, Web::NotificationsAPI::NotificationData data, String attribution, Optional<Gfx::ShareableBitmap> icon)
{
    RefPtr<Gfx::Bitmap const> icon_bitmap;
    if (icon.has_value() && icon->is_valid())
        icon_bitmap = icon->bitmap();
    notification_backend().show({
        .id = id,
        .page_id = Web::PageId { page_id },
        .replaces = replaces,
        .data = move(data),
        .attribution = move(attribution),
        .icon = move(icon_bitmap),
    });
}

void SwiftUIHubConnection::notification_close(u64 id)
{
    notification_backend().close(id);
}

void SwiftUIHubConnection::download_added(Hub::DownloadState download)
{
    SwiftUIDownloads::the().did_add(download);
}

void SwiftUIHubConnection::download_updated(Hub::DownloadState download)
{
    SwiftUIDownloads::the().did_update(download);
}

void SwiftUIHubConnection::download_removed(u64 id, WebView::IsPrivate is_private)
{
    SwiftUIDownloads::the().did_remove(id, is_private);
}

void SwiftUIHubConnection::app_ask_user_for_download_path(u64 request_id, ByteString file)
{
    ask_user_for_download_path(file, [request_id](Optional<ByteString> path) {
        if (auto* hub = SwiftUIHubConnection::the_if_connected())
            hub->async_answer_download_path(request_id, move(path));
    });
}

void SwiftUIHubConnection::app_display_download_confirmation_dialog(String download_name, ByteString path)
{
    display_download_confirmation(download_name, path);
}

void SwiftUIHubConnection::web_ui_opened(u64 web_ui_id, String host, WebView::IsPrivate is_private)
{
    WebUIPages::the().page_opened(web_ui_id, host, is_private);
}

void SwiftUIHubConnection::web_ui_message(u64 web_ui_id, String name, JsonValue data)
{
    WebUIPages::the().page_received_message(web_ui_id, name, data);
}

void SwiftUIHubConnection::web_ui_closed(u64 web_ui_id)
{
    WebUIPages::the().page_closed(web_ui_id);
}

// A page's favicon can come before its load ends, so the history gets it again then, for the page it ended at.
void SwiftUIHubConnection::view_accessibility_tree_received(u64 view_id, u64 sequence, WebView::EncodedAccessibilityTree tree)
{
    if (auto* view = SwiftUIView::find(view_id))
        view->did_receive_accessibility_tree(sequence, tree);
}

void SwiftUIHubConnection::view_accessibility_tree_changed(u64 view_id, u64 base_sequence, u64 sequence, WebView::EncodedAccessibilityTreeDelta delta)
{
    if (auto* view = SwiftUIView::find(view_id))
        view->did_change_accessibility_tree(base_sequence, sequence, delta);
}

void SwiftUIHubConnection::view_accessibility_focus_changed(u64 view_id, i64 node_id)
{
    if (auto* view = SwiftUIView::find(view_id))
        view->did_change_accessibility_focus(node_id);
}

void SwiftUIHubConnection::view_load_finish(u64 view_id, URL::URL url)
{
    auto* view = SwiftUIView::find(view_id);
    if (view)
        view->did_finish_load_for_accessibility();
    auto* data = BrowserData::the();
    if (!view || !data || view->is_private())
        return;
    if (auto favicon = m_favicons.get(view_id); favicon.has_value()) {
        data->history_store().update_favicon(url, favicon->hash, favicon->is_root);
        data->bookmark_store().update_favicon(url, favicon->hash, favicon->icon_url, favicon->redirect_sources);
    }
}

void SwiftUIHubConnection::view_visited_page_title_change(u64 view_id, URL::URL url, String title)
{
    auto* view = SwiftUIView::find(view_id);
    auto* data = BrowserData::the();
    if (!view || !data || view->is_private())
        return;
    data->history_store().update_title(url, title);
}

void SwiftUIHubConnection::spell_checker_check(u64 request_id, i64 document_tag, Utf16String text)
{
    ++s_spell_checks;
    spell_checker().check(spell_document_tag(document_tag), text, [request_id](Vector<Web::SpellingError> errors) {
        ++s_spell_checks_answered;
        s_spelling_errors += errors.size();
        if (auto* hub = the_if_connected())
            hub->async_spell_checker_checked(request_id, errors);
    });
}

void SwiftUIHubConnection::spell_checker_guesses(u64 request_id, i64 document_tag, Utf16String word)
{
    spell_checker().guesses(spell_document_tag(document_tag), word, [request_id](Vector<Utf16String> guesses) {
        if (auto* hub = the_if_connected())
            hub->async_spell_checker_guessed(request_id, guesses);
    });
}

void SwiftUIHubConnection::spell_checker_ignore(i64 document_tag, Utf16String word)
{
    spell_checker().ignore(spell_document_tag(document_tag), word);
}

void SwiftUIHubConnection::spell_checker_learn(i64 document_tag, Utf16String word)
{
    spell_checker().learn(spell_document_tag(document_tag), word);
}

void SwiftUIHubConnection::spell_checker_suggest(u64 request_id, i64 document_tag, Utf16String text, u32 caret_offset)
{
    spell_checker().suggest(spell_document_tag(document_tag), text, caret_offset, [request_id](Optional<Web::WritingSuggestion> suggestion) {
        if (auto* hub = the_if_connected())
            hub->async_spell_checker_suggested(request_id, suggestion);
    });
}

void SwiftUIHubConnection::spell_checker_find_text_replacement(u64 request_id, i64 document_tag, Utf16String text)
{
    spell_checker().find_text_replacement(spell_document_tag(document_tag), text, [request_id](Optional<Web::TextReplacement> replacement) {
        if (auto* hub = the_if_connected())
            hub->async_spell_checker_found_text_replacement(request_id, replacement);
    });
}

// Spinne keeps its own choice of light or dark and shows it as the app's appearance, which is what the engine's "system"
// interface theme follows. A theme an older build left in the profile's settings would overrule that choice for every
// website set to follow Spinne, so it goes back to "system", in the Hub's copy and the file too.
static void let_interface_theme_follow_the_app(WebView::Settings& settings)
{
    auto appearance = settings.appearance();
    if (appearance.interface_theme == WebView::ThemePreference::System)
        return;
    appearance.interface_theme = WebView::ThemePreference::System;
    settings.set_appearance(appearance);
}

void SwiftUIHubConnection::did_change_settings(StringView settings_json)
{
    auto settings = JsonValue::from_string(settings_json);
    if (settings.is_error() || !settings.value().is_object()) {
        warnln("The Hub sent settings that are not a JSON object");
        return;
    }
    m_last_known_settings = settings.value().as_object();
    if (m_settings) {
        m_settings->replace_with_json(settings.value(), WebView::Settings::PersistChange::No);
        let_interface_theme_follow_the_app(*m_settings);
        return;
    }
    m_settings = make<WebView::Settings>(WebView::Settings::create_from_json(settings.value()));
    // A change made here, from the menus say, goes to the Hub, which keeps the settings (LAD-45).
    m_settings->on_persist = [](JsonValue const& settings) {
        if (auto* hub = SwiftUIHubConnection::the_if_connected())
            hub->send_settings_changes(settings);
    };
    let_interface_theme_follow_the_app(*m_settings);
}

void SwiftUIHubConnection::send_settings_changes(JsonValue const& settings)
{
    auto changes = WebView::Settings::changes_between(m_last_known_settings, settings.as_object());
    if (changes.is_empty())
        return;
    m_last_known_settings = settings.as_object();
    auto change_id = m_next_settings_change_id++;
    async_update_settings(change_id, JsonValue { changes }.serialized().to_byte_string());
    m_unconfirmed_settings_changes.append({ change_id, move(changes) });
}

void SwiftUIHubConnection::settings_changed(ByteString settings_json, u64 last_applied_change_id)
{
    auto settings = JsonValue::from_string(settings_json);
    if (settings.is_error() || !settings.value().is_object())
        return;
    // NB: What the Hub sent can be older than a change made here, which must not go away until the Hub has it.
    m_unconfirmed_settings_changes.remove_all_matching([&](auto const& change) { return change.id <= last_applied_change_id; });
    auto& new_settings = settings.value().as_object();
    for (auto const& change : m_unconfirmed_settings_changes)
        WebView::Settings::apply_changes(new_settings, change.changes);
    m_last_known_settings = new_settings;
    if (!m_settings)
        return;
    if (WebView::Settings::changes_between(m_settings->serialize_json().as_object(), new_settings).is_empty())
        return;
    m_settings->replace_with_json(JsonValue { new_settings }, WebView::Settings::PersistChange::No);
    let_interface_theme_follow_the_app(*m_settings);
    if (on_settings_change)
        on_settings_change();
}

static bool s_application_quitting = false;

void SwiftUIHubConnection::set_application_quitting(bool quitting)
{
    s_application_quitting = quitting;
}

void SwiftUIHubConnection::die()
{
    // NB: A Hub that ends before answering initialize() has just found that there is nothing for us to do.
    if (!m_did_initialize)
        return;

    if (!s_application_quitting && on_hub_lost) {
        on_hub_lost();
        return;
    }

    // The UI has nothing left to show without the Hub. This matches the Qt frontend.
    Core::Process::terminate_immediately(1);
}

}

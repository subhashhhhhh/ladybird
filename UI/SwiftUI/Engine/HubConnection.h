/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#pragma once

#include <AK/HashMap.h>
#include <AK/HashTable.h>
#include <AK/OwnPtr.h>
#include <AK/Vector.h>
#include <LibCore/GeolocationProvider.h>
#include <LibHTTP/Header.h>
#include <LibURL/URL.h>
#include <LibWebView/CaptureAuthorizer.h>
#include <LibWebView/NotificationBackend.h>
#include <LibWebView/Settings.h>
#include <LibWebView/SpellChecker.h>
#include <LibWebView/Translator.h>
#include <UI/SwiftUI/HubClientDefaults.h>

namespace Ladybird {

// The SwiftUI app's end of its connection to the Hub.
//
// Unlike the Qt frontend's HubConnection (UI/Qt/HubConnection.cpp), which hands each message to Qt's windows and tabs,
// this one starts from HubClientDefaults: every message is logged once and ignored until a feature here handles it.
// The Picture-in-Picture windows (Bridge/PictureInPicture.mm). Each says whether it had (or opened) the window.
bool open_picture_in_picture_window(u64 view_id, u64 owner_view_id, Gfx::IntSize video_size);
void hide_picture_in_picture_window(u64 view_id);
void set_picture_in_picture_video_size(u64 view_id, Gfx::IntSize video_size);
bool close_picture_in_picture_window(u64 view_id);

class SwiftUIHubConnection final : public HubClientDefaults {
    C_OBJECT_ABSTRACT(SwiftUIHubConnection)

public:
    // DevTools was turned on (on a port) or off since launch (LAD-40). Before either, the initial state says.
    Optional<Optional<u16>> devtools_port_since_launch;
    // Whether pages are painted on the GPU, if the Hub said so since launch.
    Optional<bool> gpu_painting_since_launch;
    // Either changed: the bars over the page follow.
    Function<void()> on_devtools_change;
    // The Hub went away while the app wasn't quitting, as when it drops the app after a message it couldn't parse. The
    // app tells the user and offers to relaunch, rather than vanishing. Unset, the app ends, as the Qt frontend does.
    Function<void()> on_hub_lost;
    // The app is quitting, so the Hub going away is expected. Cleared if the quit is cancelled.
    static void set_application_quitting(bool);

    static ByteString picker_request_log();
    static ByteString spell_check_summary();

    explicit SwiftUIHubConnection(NonnullOwnPtr<IPC::Transport>);
    virtual ~SwiftUIHubConnection() override;

    static SwiftUIHubConnection* the_if_connected();

    // The Hub has answered initialize(), so from now on the UI cannot go on without it.
    void did_initialize();

    // The browser's settings, which the Hub keeps, as it last sent them. Null until it has.
    WebView::Settings const* settings() const { return m_settings.ptr(); }
    // NB: For what observes the settings as they change, as the address field's suggestions do.
    WebView::Settings* mutable_settings() { return m_settings.ptr(); }
    // Sends what changed in the settings here to the Hub, which keeps them, as the Qt frontend's HubConnection does.
    void send_settings_changes(JsonValue const& settings);
    // Called when the Hub sends changed settings, such as from about:settings.
    Function<void()> on_settings_change;

    // Requests the Hub makes for the UI, as for the search engine's suggestions. Each returns an ID for stop_request().
    struct RequestResponse {
        bool had_network_error { false };
        Optional<u32> response_code;
        Vector<HTTP::Header> headers;
        ByteString body;
    };
    u64 fetch_search_suggestions(String engine_name, String query, WebView::IsPrivate, Function<void(RequestResponse)>);
    void stop_request(u64 request_id);
    void did_change_settings(StringView settings_json);

    // The Hub asks the app to open tabs: for a link opened in a new tab or window, a page's window.open(), URLs opened
    // from elsewhere, or a new tab with URLs (an empty list for a blank one). A source view is the tab the request came
    // from, whose window the new tab goes in.
    // Each says whether what it opens is private.
    Function<void(u64 view_id, Optional<u64> source_view_id, Web::HTML::ActivateTab, WebView::IsPrivate)> on_open_view_in_new_tab;
    Function<void(URL::URL, Optional<u64> source_view_id, Web::HTML::ActivateTab, WebView::IsPrivate)> on_open_url_in_new_tab;
    Function<void(Web::HTML::PreparedNavigationDescriptor, Optional<u64> source_view_id, Web::HTML::ActivateTab, WebView::IsPrivate)> on_open_navigation_in_new_tab;
    Function<void(Vector<URL::URL>)> on_open_new_tab;
    Function<void(URL::URL)> on_activate_or_open_tab_with_url;
    Function<void(u64 view_id)> on_focus_view_from_notification;
    Function<void(URL::URL, Optional<u64> view_id, WebView::IsPrivate)> on_open_url_from_notification;
    // A new window with a tab for each URL (with none, the new tab page), or with a page's navigation.
    Function<void(Vector<URL::URL>, WebView::IsPrivate)> on_open_new_window;
    Function<void(Web::HTML::PreparedNavigationDescriptor, WebView::IsPrivate)> on_open_navigation_in_new_window;

    // The system's spell checker, which the Hub asks to check the text of the page's editable fields.
    static WebView::SpellChecker& spell_checker();
    // The system's camera and microphone authorization, as the Qt frontend's CaptureAuthorizerMacOS asks for it.
    static WebView::CaptureAuthorizer& capture_authorizer();
    static WebView::DefaultBrowser& default_browser();
    // Apple's on-device translation (LAD-43), or null before macOS 26.4.
    static WebView::Translator* translator();
    // Makes the platform's translator. The app sets it (App/PlatformTranslator.mm): the translator needs the app's
    // Swift classes, which this library leaves out so that it links without them.
    static OwnPtr<WebView::Translator> (*create_translator)();
    // Whether this is the default browser, as the system says, which the Hub hears of (LAD-42). The app reads it again as
    // it becomes active, since the user can change it in System Settings at any time.
    static void refresh_default_browser_status();
    // Tells the Hub the camera's and microphone's authorization again, as when the app becomes active: the user can
    // change them in System Settings at any time.
    void send_capture_authorizations();

    // The names of the messages that arrived with no handler, in the order they first arrived.
    Vector<StringView> const& ignored_message_names() const { return m_ignored_message_names; }

private:
    // ^HubClientDefaults
    virtual void did_ignore_message(StringView name) override;

    // ^HubClientEndpoint: what views show. Each goes to the SwiftUIView of that ID (Engine/View.h).
    virtual void view_state_changed(u64 view_id, Hub::ViewState state) override;
    virtual void view_title_change(u64 view_id, Utf16String title) override;
    virtual void view_url_change(u64 view_id, URL::URL url) override;
    virtual void view_loading_state_change(u64 view_id, bool is_loading) override;
    virtual void view_favicon_change(u64 view_id, Optional<Gfx::ShareableBitmap> favicon, Optional<URL::URL> icon_url, Vector<URL::URL> redirect_sources) override;
    virtual void view_set_remote_layer(u64 view_id, Compositing::RemoteLayerHostHandle host_handle) override;
    virtual void view_did_present_frame_in_remote_layer(u64 view_id, Gfx::IntSize size, double device_pixel_ratio) override;
    virtual void view_finish_handling_key_event(u64 view_id, u64 input_id, Web::KeyEvent event) override;
    virtual void view_finish_handling_mouse_event(u64 view_id, u64 input_id, Web::MouseEvent event, Web::EventResult result) override;
    virtual void view_release_input(u64 view_id, u64 input_id) override;
    virtual void view_cursor_change(u64 view_id, Gfx::Cursor cursor) override;
    virtual void view_enter_tooltip_area(u64 view_id, ByteString tooltip) override;
    virtual void view_leave_tooltip_area(u64 view_id) override;
    virtual void view_input_method_state_change(u64 view_id) override;

    // ^HubClientEndpoint: the system clipboard, which pages copy to and paste from (Engine/Clipboard.mm).
    virtual void app_set_clipboard_text(String text, WebView::Application::ClipboardType type) override;
    virtual void app_insert_clipboard_item(Web::Clipboard::SystemClipboardItem item) override;
    virtual void app_read_clipboard_text(u64 request_id, WebView::Application::ClipboardType type) override;
    virtual void app_read_clipboard_item(u64 request_id) override;
    // NB: The synchronized resize awaits these itself (SwiftUIView::await_synchronized_resize_frame). One that arrives
    //     after its wait gave up has nothing left to do.
    virtual void view_did_hold_synchronized_resize_frame(u64, u64) override { }
    virtual void view_did_commit_synchronized_resize(u64, u64) override { }

    // ^HubClientEndpoint: tabs.
    virtual void app_open_new_tab(Vector<URL::URL> urls) override;
    virtual void app_open_new_window(Vector<URL::URL> urls, WebView::IsPrivate is_private) override;
    virtual void app_open_url_in_new_tab(URL::URL url, Web::HTML::ActivateTab activate_tab, Optional<u64> source_view_id, WebView::IsPrivate is_private) override;
    virtual void app_open_url_in_new_window(URL::URL url, WebView::IsPrivate is_private) override;
    virtual void app_open_navigation_in_new_tab(Web::HTML::PreparedNavigationDescriptor navigation, Web::HTML::ActivateTab activate_tab, Optional<u64> source_view_id, WebView::IsPrivate is_private) override;
    virtual void app_open_navigation_in_new_window(Web::HTML::PreparedNavigationDescriptor navigation, WebView::IsPrivate is_private) override;
    virtual void app_open_urls_in_new_tabs(Vector<URL::URL> urls) override;
    virtual void app_activate_or_open_tab_with_url(URL::URL url) override;
    virtual void app_open_view_in_new_tab(u64 view_id, Optional<u64> source_view_id, WebView::IsPrivate is_private, Web::HTML::ActivateTab activate_tab) override;
    virtual void view_request_before_unload(u64 view_id, u64 answer_id, String source) override;
    virtual void view_close_preflight_finished(u64 view_id, u64 request_id, bool may_close) override;

    // ^HubClientEndpoint: the page's dialogs and the pickers of its form controls. Each goes to its SwiftUIView, or is
    // answered as cancelled when that has no handler, so the page doesn't wait forever.
    virtual void view_request_alert(u64 view_id, Utf16String message) override;
    virtual void view_request_confirm(u64 view_id, Utf16String message) override;
    virtual void view_request_prompt(u64 view_id, Utf16String message, Utf16String default_value) override;
    virtual void view_request_set_prompt_text(u64 view_id, Utf16String message) override;
    virtual void view_before_browser_initiated_navigation(u64 view_id) override;
    virtual void view_request_accept_dialog(u64 view_id) override;
    virtual void view_request_dismiss_dialog(u64 view_id) override;
    virtual void view_close_select_dropdown(u64 view_id) override;
    virtual void view_request_select_dropdown(u64 view_id, u64 request_id, Gfx::IntPoint content_position, i32 minimum_width, Vector<Web::HTML::SelectItem> items) override;
    virtual void view_request_file_picker(u64 view_id, Web::HTML::FileFilter accepted_file_types, Web::HTML::AllowMultipleFiles allow_multiple_files) override;
    virtual void view_request_color_picker(u64 view_id, Color current_color) override;
    virtual void view_request_date_picker(u64 view_id, Utf16String input_type, Utf16String value, Utf16String minimum, Utf16String maximum) override;
    virtual void view_session_history_changed(u64 view_id, WebView::SessionHistorySnapshot history, URL::URL url) override;
    virtual void view_open_new_view(u64 view_id, u64 new_view_id, Hub::ViewState new_view_state, Web::HTML::ActivateTab activate_tab, Web::HTML::WebViewHints hints) override;
    virtual void view_activate_tab(u64 view_id) override;
    virtual void view_close(u64 view_id) override;

    // ^HubClientEndpoint: spell checking, which the Hub asks for each document by a tag of its own.
    virtual void spell_checker_close_document(i64 document_tag) override;
    virtual void spell_checker_check(u64 request_id, i64 document_tag, Utf16String text) override;
    virtual void request_finished(u64 request_id, bool had_network_error, Optional<u32> response_code, Vector<HTTP::Header> response_headers, ByteString body) override;
    virtual void view_visited_page(u64 view_id, URL::URL url, Optional<String> title, WebView::HistoryVisitTransition transition) override;
    virtual void view_load_finish(u64 view_id, URL::URL url) override;
    virtual void view_accessibility_tree_received(u64 view_id, u64 sequence, WebView::EncodedAccessibilityTree tree) override;
    virtual void view_accessibility_tree_changed(u64 view_id, u64 base_sequence, u64 sequence, WebView::EncodedAccessibilityTreeDelta delta) override;
    virtual void view_accessibility_focus_changed(u64 view_id, i64 node_id) override;
    virtual void view_selected_text(u64 view_id, u64 request_id, Optional<ByteString> text) override;
    virtual void view_find_in_page(u64 view_id, size_t current_match_index, Optional<size_t> total_match_count) override;
    virtual void view_request_context_menu(u64 view_id, WebView::ContextMenuRequest request) override;
    virtual void view_did_submit_sign_in_form(u64 view_id, URL::URL url, String username, String password) override;
    virtual void view_did_interact_with_sign_in_field(u64 view_id, URL::URL url, Gfx::IntRect field_rect) override;
    virtual void view_did_check_for_sign_in_form(u64 view_id, bool shows_sign_in_form) override;
    virtual void view_link_hover(u64 view_id, URL::URL url) override;
    virtual void view_link_unhover(u64 view_id) override;
    virtual void view_request_paste_confirmation(u64 view_id, u64 answer_id) override;
    virtual void view_cancel_paste_confirmation(u64 view_id) override;
    virtual void view_show_validation_message(u64 view_id, Gfx::IntPoint position, Utf16String message) override;
    virtual void view_screen_wake_lock_state_changed(u64 view_id, Web::ScreenWakeLockState state) override;
    virtual void view_tab_indicator_change(u64 view_id, WebView::TabIndicator indicator, bool visible) override;
    virtual void view_page_background_color_change(u64 view_id, Gfx::Color color) override;
    virtual void capture_request_authorization(WebView::CaptureDevice) override;
    virtual void view_fullscreen_window(u64 view_id) override;
    virtual void app_did_enable_devtools(u16 port) override;
    virtual void default_browser_make_default() override;
    virtual void translator_detect_language(u64 request_id, Web::TranslationLanguageSample sample) override;
    virtual void translator_target_languages(u64 request_id, String source_language, Vector<String> candidates) override;
    virtual void translator_create_session(u64 session_id, String source_language, String target_language, bool prefer_higher_quality) override;
    virtual void translator_choose_session_model_again(u64 session_id, bool prefer_higher_quality) override;
    virtual void translator_close_session(u64 session_id) override;
    virtual void translator_translate(u64 request_id, u64 session_id, Web::TranslationUnit unit) override;
    virtual void translator_open_language_download_settings() override;
    HashMap<u64, WebView::Translator::SessionId> m_translator_sessions;
    struct SettingsChange {
        u64 id { 0 };
        JsonObject changes;
    };
    JsonObject m_last_known_settings;
    Vector<SettingsChange> m_unconfirmed_settings_changes;
    u64 m_next_settings_change_id { 1 };
    virtual void external_url_resolve_handler(u64 request_id, URL::URL url) override;
    virtual void external_url_launch(u64 handler_id, u64 request_id, URL::URL url) override;
    virtual void external_url_release_handler(u64 handler_id) override;
    virtual void view_request_external_url_confirmation(u64 view_id, u64 answer_id, URL::URL url, URL::Origin initiator_origin, String application_name) override;
    // The apps that open links such as mailto:, by the id the Hub knows them by (LAD-42).
    HashMap<u64, NonnullRefPtr<WebView::ExternalURLHandler>> m_external_url_handlers;
    u64 m_next_external_url_handler_id { 1 };
    virtual void app_did_disable_devtools() override;
    virtual void app_gpu_painting_changed(bool gpu_painting_enabled) override;
    virtual void view_web_content_crashed(u64 view_id, WebView::ViewImplementation::WebContentCrashReason) override;
    virtual void view_crash_overlay_state_change(u64 view_id, bool active) override;
    virtual void media_session_update(Optional<Web::MediaSession::MediaSessionState>) override;
    virtual void view_picture_in_picture_control_activated(u64 view_id, Compositing::PictureInPictureControl) override;
    virtual void pip_open(u64 view_id, u64 owner_view_id, Gfx::IntSize video_size) override;
    virtual void pip_hide(u64 view_id) override;
    virtual void pip_set_video_size(u64 view_id, Gfx::IntSize video_size) override;
    virtual void pip_close(u64 view_id) override;
    virtual void view_exit_fullscreen_window(u64 view_id) override;
    virtual void view_pointer_lock_change(u64 view_id, bool locked, String host) override;
    virtual void view_request_screenshot(u64 view_id) override;
    virtual void view_performance_stats(u64 view_id, WebView::TabPerformanceStats stats) override;
    virtual void view_content_blocking_change(u64 view_id, WebView::ContentBlockingSnapshot snapshot) override;
    virtual void view_compositor_layers_change(u64 view_id, Compositing::CompositorLayersDescription layers) override;
    virtual void view_did_take_frame_snapshot(u64 view_id, u64 request_id, Optional<Gfx::ShareableBitmap> snapshot) override;
    virtual void view_request_permission(u64 view_id, u64 answer_id, WebView::PermissionPromptRequest request) override;
    virtual void view_cancel_permission_prompt(u64 view_id, WebView::PermissionPromptRequest request) override;
    virtual void view_request_passkey_choice(u64 view_id, u64 answer_id, WebView::PasskeyChoiceKind kind, String rp_id, Vector<Utf16String> options) override;
    virtual void view_request_security_key_prompt(u64 view_id, u64 answer_id, WebView::SecurityKeyPromptKind kind, String rp_id, ByteBuffer qr_code) override;
    virtual void view_update_phone_prompt(u64 view_id, WebView::PhonePromptState state) override;
    virtual void view_dismiss_passkey_prompt(u64 view_id) override;
    virtual void view_request_pin(u64 view_id, u64 answer_id, WebView::PinPromptReason reason, String rp_id) override;
    virtual void view_show_passkey_message(u64 view_id, WebView::PasskeyMessage message, String rp_id) override;
    virtual void app_focus_view_from_notification(u64 view_id) override;
    virtual void app_open_url_in_new_tab_from_notification(URL::URL url, Optional<u64> view_id, WebView::IsPrivate is_private) override;
    virtual void geolocation_start() override;
    virtual void geolocation_request_position(u64 id) override;
    virtual void geolocation_cancel_position_request(u64 id) override;
    virtual void geolocation_start_watching(u64 id) override;
    virtual void geolocation_stop_watching(u64 id) override;
    virtual void notification_show(u64 id, u64 page_id, Optional<u64> replaces, Web::NotificationsAPI::NotificationData data, String attribution, Optional<Gfx::ShareableBitmap> icon) override;
    virtual void notification_close(u64 id) override;
    virtual void download_added(Hub::DownloadState download) override;
    virtual void download_updated(Hub::DownloadState download) override;
    virtual void download_removed(u64 id, WebView::IsPrivate is_private) override;
    virtual void app_ask_user_for_download_path(u64 request_id, ByteString file) override;
    virtual void app_display_download_confirmation_dialog(String download_name, ByteString path) override;
    virtual void web_ui_opened(u64 web_ui_id, String host, WebView::IsPrivate is_private) override;
    virtual void web_ui_message(u64 web_ui_id, String name, JsonValue data) override;
    virtual void web_ui_closed(u64 web_ui_id) override;
    virtual void view_request_dictionary_lookup(u64 view_id, WebView::DictionaryLookup lookup, Gfx::IntPoint position) override;
    virtual void view_visited_page_title_change(u64 view_id, URL::URL url, String title) override;

    virtual void spell_checker_guesses(u64 request_id, i64 document_tag, Utf16String word) override;
    virtual void spell_checker_ignore(i64 document_tag, Utf16String word) override;
    virtual void spell_checker_learn(i64 document_tag, Utf16String word) override;
    virtual void spell_checker_suggest(u64 request_id, i64 document_tag, Utf16String text, u32 caret_offset) override;
    virtual void spell_checker_find_text_replacement(u64 request_id, i64 document_tag, Utf16String text) override;
    WebView::SpellChecker::DocumentTag spell_document_tag(i64 document_tag);

    // ^HubClientEndpoint: the settings, as they change.
    // FIXME: The UI changes no settings yet. Once it does, keep its changes that the Hub has not applied yet, as the Qt
    //        frontend's HubConnection::settings_changed does.
    virtual void settings_changed(ByteString settings_json, u64 last_applied_change_id) override;

    // ^IPC::ConnectionBase
    virtual void die() override;

    bool m_did_initialize { false };
    OwnPtr<WebView::Settings> m_settings;
    HashTable<StringView> m_ignored_messages;
    Vector<StringView> m_ignored_message_names;
    HashMap<i64, WebView::SpellChecker::DocumentTag> m_spell_document_tags;
    HashMap<u64, Function<void(RequestResponse)>> m_requests;
    u64 m_next_request_id { 1 };
    // The favicon a view last showed, as the stores want to hear of it again when the page finishes loading: whether it
    // is the site's own /favicon.ico, which stands in for the site's other pages, and where it came from.
    struct ViewFavicon {
        String hash;
        bool is_root { false };
        Optional<URL::URL> icon_url;
        Vector<URL::URL> redirect_sources;
    };
    HashMap<u64, ViewFavicon> m_favicons;

    Core::GeolocationProvider* ensure_geolocation_provider();
    WebView::NotificationBackend& notification_backend();
    OwnPtr<Core::GeolocationProvider> m_geolocation_provider;
    HashMap<u64, Core::GeolocationProvider::RequestId> m_geolocation_requests;
    HashMap<u64, Core::GeolocationProvider::WatchId> m_geolocation_watches;
    OwnPtr<WebView::NotificationBackend> m_notification_backend;

public:
    Optional<String> favicon_hash(u64 view_id) const
    {
        if (auto favicon = m_favicons.get(view_id); favicon.has_value())
            return favicon->hash;
        return {};
    }
    bool favicon_is_root(u64 view_id) const
    {
        auto favicon = m_favicons.get(view_id);
        return favicon.has_value() && favicon->is_root;
    }
};

}

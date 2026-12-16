/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#pragma once

#include <AK/Function.h>
#include <AK/HashMap.h>
#include <AK/Optional.h>
#include <AK/OwnPtr.h>
#include <AK/Time.h>
#include <AK/RefPtr.h>
#include <AK/Utf16String.h>
#include <AK/kmalloc.h>
#include <Hub/HubClientEndpoint.h>
#include <LibGfx/Bitmap.h>
#include <LibWebView/AccessibilityTreeManager.h>
#include <LibWebView/ContentBlocking.h>
#include <LibWebView/PasskeyPrompts.h>
#include <LibWebView/TabPerformanceStats.h>
#include <LibGfx/Color.h>
#include <LibGfx/Cursor.h>
#include <LibWebCommon/HTML/ActivateTab.h>
#include <LibWebCommon/HTML/ColorPickerUpdateState.h>
#include <LibWebCommon/HTML/FileFilter.h>
#include <LibWebCommon/HTML/PreparedNavigationDescriptor.h>
#include <LibWebCommon/HTML/SelectItem.h>
#include <LibWebCommon/HTML/SelectedFile.h>
#include <LibWebCommon/HTML/WebViewHints.h>
#include <LibWebCommon/Page/InputEvent.h>
#include <LibWebCommon/Page/ViewportIsFullscreen.h>
#include <LibCompositing/PictureInPictureControls.h>
#include <LibURL/URL.h>
#include <LibWebView/SessionHistory.h>

namespace Ladybird {

// One page view of the Hub, as a tab of the SwiftUI app sees it: what it shows, and what can be asked of it.
//
// The Qt frontend's RemoteView (UI/Qt/RemoteView.cpp) does this for Qt and much more. This keeps to what the Swift side
// needs today, and grows a feature at a time. The Hub tells a view's changes through SwiftUIHubConnection, which hands
// them to the view here.
class SwiftUIView {
    AK_MAKE_NONCOPYABLE(SwiftUIView);
    AK_MAKE_NONMOVABLE(SwiftUIView);

public:
    AK_ALLOC_WITH_KMALLOC;

    struct DisplayMetadata {
        double device_pixel_ratio { 1 };
        double maximum_frames_per_second { 60 };
        Optional<u64> display_id;
        bool websites_prefer_dark { false };
        // A private view keeps its cookies, storage and history apart, and they go when the private session ends.
        bool is_private { false };
        // A view in a container keeps its cookies, storage and caches with the container's, apart from every other's.
        Optional<String> container_id;
    };

    // Asks the Hub for a new tab view. Fails if the Hub is not connected or refuses.
    static ErrorOr<NonnullOwnPtr<SwiftUIView>> create(DisplayMetadata const&);
    // Takes on a view the Hub opened itself, as for a page's window.open().
    static ErrorOr<NonnullOwnPtr<SwiftUIView>> adopt(u64 view_id, bool websites_prefer_dark, bool is_private);
    ~SwiftUIView();

    static SwiftUIView* find(u64 view_id);
    static void update_appearance_of_all_views(bool websites_prefer_dark);

    // Closes the view: the Hub destroys its page at once, so the page stops running, and the view is freed on the next
    // turn of the event loop. A view can be closed from inside one of its own callbacks (a page's window.close(), or a
    // key it didn't use that closes its window), which must not be destroyed while they run.
    static void close(OwnPtr<SwiftUIView>);

    u64 view_id() const { return m_view_id; }
    bool is_private() const { return m_is_private; }
    Hub::ViewState const& state() const { return m_state; }
    RefPtr<Gfx::Bitmap const> favicon() const { return m_favicon; }

    void load(URL::URL const&);
    // A navigation a page started, such as a link it opened in a new tab, with what goes with it (a form's POST).
    void load(Web::HTML::PreparedNavigationDescriptor);
    void go_back();
    void go_forward();
    void reload();
    // Mutes the page's sound, or lets it play again (Hub::ViewState's page_mute_state says which it is).
    void toggle_page_mute_state();
    // What the tab shows it is doing (TabIndicators: playing sound, using the camera, the microphone, the location),
    // each until the Hub says it stopped. Changes call on_change.
    bool tab_indicator_visible(WebView::TabIndicator indicator) const { return m_visible_tab_indicators.contains_slow(indicator); }
    void did_change_tab_indicator(WebView::TabIndicator, bool visible);
    void reload_bypassing_cache();
    // How the next page the view visits came to be, for the history: as from the address field, which makes it a typed
    // visit, as the address field's inline completion wants.
    void set_next_history_visit_transition(WebView::HistoryVisitTransition);
    void stop_loading();
    // The page's source, which the Hub opens in a new tab.
    void view_source();
    // Editing in the page, as the Edit menu's items do. The page's text selection, which comes back through the
    // callback (empty for none), is what Copy puts on the clipboard.
    void undo();
    void redo();
    void cut_selection();
    void paste(bool plain_text_only);
    void select_all();
    void request_selected_text(Function<void(Optional<ByteString>)>);

    // Finding text in the page. Each search, and each move to the next or previous match, answers with the index of
    // the match shown and the number of matches (none while the page doesn't know yet).
    void find_in_page(Utf16String const& query, bool case_sensitive);
    void find_in_page_next_match();
    void find_in_page_previous_match();
    void find_in_page_end();
    Function<void(size_t current_match_index, Optional<size_t> total_match_count)> on_find_in_page_result;

    // The password manager (LAD-56): the page's sign-ins, the sign-in fields the user reaches (in device pixels), and
    // the answer to whether the page shows a sign-in form.
    void fill_sign_in_form(URL::URL const&, String const& username, String const& password);
    void check_for_sign_in_form();
    void use_phone_for_passkey();
    Function<void(URL::URL const&, String const& username, String const& password)> on_submit_sign_in_form;
    Function<void(URL::URL const&, Gfx::IntRect)> on_interact_with_sign_in_field;
    Function<void(bool)> on_check_for_sign_in_form;
    // The pointer went over a link, and off it.
    Function<void(URL::URL const&)> on_link_hover;
    Function<void()> on_link_unhover;
    // The page asks to read the clipboard; the answer is given once. Cancelled if the page stops waiting.
    Function<void(Function<void(bool)>)> on_request_paste_confirmation;
    Function<void()> on_cancel_paste_confirmation;
    // Why a form wasn't sent ("Please fill out this field."), at a point of the page in device pixels.
    Function<void(Gfx::IntPoint, Utf16String const&)> on_show_validation_message;
    // The page holds a screen wake lock (navigator.wakeLock.request("screen")), or let it go.
    Function<void(Web::ScreenWakeLockState)> on_screen_wake_lock_state_changed;
    // The color of the page's canvas, which shows where the page hasn't drawn yet.
    Function<void(Gfx::Color)> on_page_background_color_change;
    // A right click in the page, or the menu key: the menu to show, at request.widget_position in device pixels.
    Function<void(WebView::ContextMenuRequest const&)> on_request_context_menu;

    // A site asks for the camera, microphone, location or notifications (LAD-35). The outcome answers it once.
    Function<void(WebView::PermissionPromptRequest const&, Function<void(Web::Permissions::PromptOutcome)>)> on_request_permission;
    // The page no longer asks, as when it navigated away: the prompt for this request goes, unanswered.
    Function<void(WebView::PermissionPromptRequest const&)> on_cancel_permission_prompt;
    // A passkey ceremony (LAD-36), as the Qt frontend's PasskeyPopover shows its steps. Each answer is given once: an
    // empty one leaves the step. The touch of a security key answers only when the user cancels.
    Function<void(WebView::PasskeyChoiceKind, String const& rp_id, Vector<Utf16String> const& options, Function<void(Optional<u32>)>)> on_request_passkey_choice;
    Function<void(WebView::SecurityKeyPromptKind, String const& rp_id, ByteBuffer const& qr_code, Function<void()> on_cancel)> on_request_security_key_prompt;
    Function<void(WebView::PhonePromptState)> on_update_phone_prompt;
    Function<void(WebView::PinPromptReason, String const& rp_id, Function<void(Optional<String>)>)> on_request_pin;
    Function<void(WebView::PasskeyMessage, String const& rp_id)> on_show_passkey_message;
    // The ceremony no longer waits on the step shown: it ended, or its next step is on the way.
    Function<void()> on_dismiss_passkey_prompt;
    // A page asks to open a link in another app (as mailto:). The answer says whether the user agreed (LAD-42).
    Function<void(URL::URL const&, URL::Origin const&, String const& application_name, Function<void(bool)>)> on_request_external_url_confirmation;
    void did_show_permission_prompt(WebView::PermissionPromptRequest const&);
    void did_choose_permission_prompt_device(WebView::PermissionPromptRequest const&, ByteString const& device_id);
    // The site settings: a choice for the page's origin, or none to ask again; or all of them reset.
    void set_site_permission(URL::Origin const&, Web::Permissions::PermissionName, Optional<WebView::PermissionDecision>);
    void reset_site_permissions(URL::Origin const&);
    void translate_to(String const& language);
    void show_original();
    void download_translation_languages(String const& language);
    void prefer_higher_quality_translation(bool);
    // A definition to show for a word in the page, at its baseline's start in device pixels.
    Function<void(WebView::DictionaryLookup const&, Gfx::IntPoint)> on_request_dictionary_lookup;
    // The trackpad's Look Up (force click, three-finger tap) and ⌃⌘D: the page looks up the word at this point, in
    // device pixels, and answers through on_request_dictionary_lookup. False if there is no word there.
    bool look_up_selected_text_at(Gfx::IntPoint);
    void did_get_selected_text(u64 request_id, Optional<ByteString>);
    void zoom_in();
    void zoom_out();
    void reset_zoom();

    // Called after any change to what state() or favicon() return.
    Function<void()> on_change;

    // Showing the page. The GPU process draws it into a CoreAnimation context, which the UI shows with a CALayerHost.

    // Asks the Hub to draw this view's frames into a CoreAnimation context that the UI hosts (see on_remote_layer_change).
    void request_remote_layer();
    // The ID of that context, or 0 while there is none.
    u32 remote_layer_context_id() const { return m_remote_layer_context_id; }
    Function<void()> on_remote_layer_change;
    // Called when a frame is shown in a new remote layer. The Hub reports only that first frame, not every one.
    Function<void()> on_frame_presented;

    // The page's viewport, in device pixels, and how many device pixels make a CSS pixel at 100% zoom.
    void set_viewport(Gfx::IntSize device_pixel_size, double device_pixel_ratio);
    // The window's size, in points, which pages see as window.outerWidth and outerHeight.
    void set_window_size(Gfx::IntSize);
    // The window's top-left corner, in points from the top-left of the main screen, which pages see as screenX and
    // screenY.
    void set_window_position(Gfx::IntPoint);
    // Sends the current screens, which pages see as window.screen.
    void update_screen_rects();
    void set_visible(bool);
    // Whether this is the tab its window shows. The page hears of it as focus, and a background tab can be throttled.
    void set_current_tab_of_window(bool);
    // The viewport this view was last given, or empty.
    Gfx::IntSize viewport_size() const { return m_viewport_size; }
    double device_pixel_ratio() const { return m_device_pixel_ratio; }

    // What the page asks of its tab. A page can open a view of its own (window.open), which the UI shows in a new tab
    // or closes; ask to be shown, as with a notification's click; or ask to close, as with window.close().
    // A popup (window.open with a size or position) comes with hints of where to put its window. The new view is as
    // private as this one.
    Function<void(u64 new_view_id, Web::HTML::ActivateTab, Web::HTML::WebViewHints const&)> on_open_new_view;
    Function<void()> on_activate_tab;
    Function<void()> on_close_request;

    // The page's back and forward history, which the Hub reports as it changes, for the session store. A tab opened
    // again (at launch, or reopened after it was closed) takes its history back. False if the Hub refused it.
    Function<void(WebView::SessionHistorySnapshot, URL::URL)> on_session_history_changed;
    bool restore_session_history_from_snapshot(WebView::SessionHistorySnapshot);

    // Closing. Before a window closes, each of its pages that listens for beforeunload is asked whether it may (and may
    // ask the user, through on_request_before_unload). The answer comes once, false if the user chose to stay.
    bool needs_beforeunload_check() const;
    void request_close_preflight(Function<void(bool may_close)>);
    // The page asks whether to leave it, as it has unsaved changes. The UI asks the user and answers once.
    Function<void(Function<void(bool leave)>)> on_request_before_unload;

    // The page's dialogs: alert(), confirm() and prompt(). The page waits until the dialog is answered, once, with the
    // matching *_closed(). A view with no handler answers as a dismissed dialog would. WebDriver can type into a prompt,
    // accept or dismiss the dialog, through the on_request_* below them.
    Function<void(Utf16String const& message)> on_request_alert;
    Function<void(Utf16String const& message)> on_request_confirm;
    Function<void(Utf16String const& message, Utf16String const& default_value)> on_request_prompt;
    Function<void(Utf16String const& text)> on_request_set_prompt_text;
    Function<void()> on_request_accept_dialog;
    Function<void()> on_request_dismiss_dialog;
    void alert_closed();
    void confirm_closed(bool accepted);
    void prompt_closed(Optional<Utf16String> response);
    // The user is about to navigate the view themselves (the address field, reload, back or forward). A dialog the page
    // shows is dismissed, as the page it belongs to is going.
    Function<void()> on_before_browser_initiated_navigation;

    // The page's form controls that pick with the browser's UI: a <select>'s dropdown, a file, a color and a date. Each is
    // answered once; a view with no handler answers as if the user cancelled. The dropdown opens at a point of the view,
    // in device pixels, at least as wide as given, also in device pixels.
    // NB: A request for a dropdown that is open brings new items for it. The page can also close its dropdown itself,
    //     which is not answered.
    Function<void(Gfx::IntPoint content_position, i32 minimum_width, Vector<Web::HTML::SelectItem>)> on_request_select_dropdown;
    Function<void()> on_close_select_dropdown;
    Function<void(Web::HTML::FileFilter const&, Web::HTML::AllowMultipleFiles)> on_request_file_picker;
    Function<void(Color current_color)> on_request_color_picker;
    Function<void(Utf16String const& input_type, Utf16String const& value, Utf16String const& minimum, Utf16String const& maximum)> on_request_date_picker;
    void select_dropdown_closed(Optional<u32> selected_item_id);
    void file_picker_closed(Vector<Web::HTML::SelectedFile>);
    // A color picker can tell the page of each color the user tries, before the one they pick when it closes.
    void color_picker_update(Optional<Color>, Web::HTML::ColorPickerUpdateState);
    void date_picker_closed(Optional<Utf16String> picked_value);

    // Input. Each event goes to the Hub with a number, and the UI keeps the event's browser_data (such as the NSEvent it
    // came from) under that number until the Hub is done with it. A key event that the page did not use comes back
    // through on_unhandled_key_event with its browser_data, so the app can handle it, as with a menu's shortcut.
    void enqueue_key_event(Web::KeyEvent);
    void enqueue_mouse_event(Web::MouseEvent);
    Function<void(Web::KeyEvent&)> on_unhandled_key_event;
    // Whether the view has the keyboard focus of the system: its window is the key window, and the view its first
    // responder. A page shows a caret and focus rings only while it does.
    void set_has_system_focus(bool);

    // Typing through an input method (Chinese, Japanese and Korean, dead keys, the emoji picker, dictation). Marked text
    // is the composition the input method shows in the page until it commits; committed text replaces it, and may
    // replace text around the caret too, from replacement_start code units after where the composition starts (or the
    // caret, without one). The page's editable field, its caret and the text around it are in state().input_method_state,
    // which on_input_method_state_change tells of.
    void set_marked_text_from_input_method(Utf16String const&);
    void commit_text_from_input_method(Utf16String const&, i32 replacement_start, i32 replacement_length);
    Function<void()> on_input_method_state_change;

    // What the pointer should look like over the page, and the tooltip of what is under it.
    Gfx::Cursor const& cursor() const { return m_cursor; }
    Function<void()> on_cursor_change;
    Optional<ByteString> const& tooltip() const { return m_tooltip; }
    Function<void()> on_tooltip_change;

    // A synchronized resize: the window's commit waits for a frame laid out at the new size, so that the two show
    // together. See the Qt frontend's WebContentView::synchronize_resize_with_remote_layer for the handshake.
    void begin_synchronized_resize(u64 token);
    // Asks for a frame of the given size, and waits until the Hub holds one, or the timeout. False on timeout.
    bool await_synchronized_resize_frame(u64 token, Gfx::IntSize device_pixel_size, AK::Duration timeout);
    // Lets the held frame go with the window's commit, and waits until it went, or the timeout.
    void commit_synchronized_resize(u64 token, AK::Duration timeout);

    // From the Hub, through SwiftUIHubConnection.
    void did_change_state(Hub::ViewState);
    void did_change_title(Utf16String);
    void did_change_url(URL::URL);
    void did_change_loading_state(bool is_loading);
    void did_change_favicon(RefPtr<Gfx::Bitmap const>);
    void did_request_select_dropdown(u64 request_id, Gfx::IntRect select_rect, float item_font_size, Vector<Web::HTML::SelectItem>);
    void did_close_select_dropdown();
    void did_set_remote_layer(u32 context_id);
    void did_present_frame_in_remote_layer(Gfx::IntSize, double device_pixel_ratio);
    void did_finish_handling_key_event(u64 input_id, Web::KeyEvent);
    void did_finish_handling_mouse_event(u64 input_id, Web::MouseEvent, Web::EventResult);
    // The page is done with a mouse event, with what the browser kept of it: a scroll with nothing to scroll can swipe.
    Function<void(Web::MouseEvent const&, Web::EventResult)> on_finish_handling_mouse_event;
    void enqueue_pinch_event(Web::PinchEvent);

    // The page asks to go full screen, or to leave it (as on Escape) (LAD-39). The window answers with
    // set_is_fullscreen once it is, or with deny_fullscreen_window.
    Function<void()> on_fullscreen_window;
    Function<void()> on_exit_fullscreen_window;
    void set_is_fullscreen(bool);
    void deny_fullscreen_window();
    // The user left full screen, rather than the page.
    void exit_fullscreen();
    // The page locked the pointer, or let it go. The browser gives it up with exit_pointer_lock.
    Function<void(bool locked, String const& host)> on_pointer_lock_change;
    void exit_pointer_lock();
    // The UI holds the pointer now: the page that asked for the lock gets it only then (ViewImplementation's
    // did_capture_pointer), as the Qt frontend tells it.
    void did_capture_pointer();

    // Screenshots (LAD-43). The Hub asks for one with on_request_screenshot; the UI lets the user select part of the
    // frame, which take_frame_snapshot gives it, and the Hub saves what was chosen to the downloads.
    Function<void()> on_request_screenshot;
    // The tab's CPU, memory, network and frame rate, which the Hub sends every second while the Debug menu's Show Tab
    // Performance Monitor is on (LAD-45).
    Function<void(WebView::TabPerformanceStats const&)> on_performance_stats;
    // What the content blocker kept the page from loading, as it changes (LAD-24).
    Function<void(WebView::ContentBlockingSnapshot const&)> on_content_blocking_change;
    void debug_request(StringView request, StringView argument = {});

    // The compositor's layers for this page, while the Debug menu shows them (LAD-45), as the Qt frontend's
    // CompositorLayersWindow lists them. None until the page presents a frame with them shown.
    Optional<Compositing::CompositorLayersDescription> const& compositor_layers() const { return m_compositor_layers; }
    void did_change_compositor_layers(Compositing::CompositorLayersDescription);
    void set_compositor_layer_hidden(u64 layer_id, bool hidden);
    void set_selected_compositor_layers(Vector<u64> layer_ids);
    void show_only_compositor_layers(Vector<u64> layer_ids);
    void show_all_compositor_layers();
    void reset_compositor_layer_raster_counts();
    void dump_gc_graph();

    // The page's accessibility tree (LAD-44), as the Qt frontend's WebContentView keeps it: fetched only once an
    // assistive technology asked the browser about a page, then kept up to date with every change WebContent sends.
    WebView::AccessibilityTreeManager& accessibility_manager() { return *m_accessibility_manager; }
    // An assistive technology asked about this page: from now on, every page's tree is fetched.
    void assistive_technology_did_appear();
    void did_receive_accessibility_tree(u64 sequence, WebView::EncodedAccessibilityTree const&);
    void did_change_accessibility_tree(u64 base_sequence, u64 sequence, WebView::EncodedAccessibilityTreeDelta const&);
    void did_change_accessibility_focus(i64 node_id);
    void did_finish_load_for_accessibility();
    void perform_accessibility_action(i64 node_id, String action);
    void set_accessibility_text_value(i64 node_id, String value);
    // announce_load: a page's first tree, which announces the load. report_focus: the first tree an assistive technology
    // that arrived mid-page gets. removed_ids: the nodes a change removed, or none after a whole tree.
    Function<void(bool announce_load, bool report_focus, Optional<Vector<i64>> const& removed_ids)> on_accessibility_tree_update;
    Function<void(i64 node_id)> on_accessibility_focus_change;
    void take_frame_snapshot(Function<void(RefPtr<Gfx::Bitmap const>)>);
    void did_take_frame_snapshot(u64 request_id, Optional<Gfx::ShareableBitmap>);
    void save_screenshot(Gfx::Bitmap const&);
    void take_and_save_screenshot(WebView::ViewImplementation::ScreenshotType);

    // A Picture-in-Picture window's view (LAD-39): it scales its frames to fit, and the compositor draws its controls.
    void set_scales_frames_to_fit(bool);
    void enable_picture_in_picture_controls();
    Function<void(Compositing::PictureInPictureControl)> on_picture_in_picture_control_activated;
    void release_input(u64 input_id);
    void did_change_cursor(Gfx::Cursor);
    void did_change_tooltip(Optional<ByteString>);
    void did_finish_close_preflight(u64 request_id, bool may_close);
    void did_change_session_history(WebView::SessionHistorySnapshot, URL::URL);

private:
    SwiftUIView(u64 view_id, Hub::ViewState, bool is_private);

    void notify_change();

    u64 m_view_id { 0 };
    // The request whose dropdown is open, or was last.
    u64 m_select_dropdown_request_id { 0 };
    bool m_is_private { false };
    HashMap<u64, Function<void(Optional<ByteString>)>> m_pending_selected_text;
    u64 m_next_selected_text_request_id { 1 };
    bool m_is_closed { false };
    Hub::ViewState m_state;
    Vector<WebView::TabIndicator> m_visible_tab_indicators;
    RefPtr<Gfx::Bitmap const> m_favicon;
    HashMap<u64, Function<void(RefPtr<Gfx::Bitmap const>)>> m_pending_frame_snapshots;
    Optional<Compositing::CompositorLayersDescription> m_compositor_layers;
    void fetch_accessibility_tree();
    void did_update_accessibility_tree(Optional<Vector<i64>> removed_ids);
    OwnPtr<WebView::AccessibilityTreeManager> m_accessibility_manager;
    bool m_requested_accessibility_tree { false };
    bool m_accessibility_whole_tree_pending { false };
    bool m_posted_initial_accessibility_focus { false };
    bool m_report_accessibility_focus_with_next_tree { false };
    u64 m_next_frame_snapshot_id { 1 };
    u32 m_remote_layer_context_id { 0 };
    bool m_has_page_host { false };
    Gfx::IntSize m_viewport_size;
    double m_device_pixel_ratio { 1 };
    u64 m_next_input_id { 1 };
    HashMap<u64, OwnPtr<Web::BrowserInputData>> m_input_in_hub;
    Gfx::Cursor m_cursor { Gfx::StandardCursor::Arrow };
    Optional<ByteString> m_tooltip;
    u64 m_next_request_id { 1 };
    HashMap<u64, Function<void(bool)>> m_pending_close_preflights;
};

}

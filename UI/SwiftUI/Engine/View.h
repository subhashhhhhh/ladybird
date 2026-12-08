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
#include <LibGfx/Cursor.h>
#include <LibWebCommon/Page/InputEvent.h>
#include <LibURL/URL.h>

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
    };

    // Asks the Hub for a new tab view. Fails if the Hub is not connected or refuses.
    static ErrorOr<NonnullOwnPtr<SwiftUIView>> create(DisplayMetadata const&);
    ~SwiftUIView();

    static SwiftUIView* find(u64 view_id);

    u64 view_id() const { return m_view_id; }
    Hub::ViewState const& state() const { return m_state; }
    RefPtr<Gfx::Bitmap const> favicon() const { return m_favicon; }

    void load(URL::URL const&);
    void go_back();
    void go_forward();
    void reload();
    void stop_loading();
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

    // Input. Each event goes to the Hub with a number, and the UI keeps the event's browser_data (such as the NSEvent it
    // came from) under that number until the Hub is done with it. A key event that the page did not use comes back
    // through on_unhandled_key_event with its browser_data, so the app can handle it, as with a menu's shortcut.
    void enqueue_key_event(Web::KeyEvent);
    void enqueue_mouse_event(Web::MouseEvent);
    Function<void(Web::KeyEvent&)> on_unhandled_key_event;
    // Whether the view has the keyboard focus of the system: its window is the key window, and the view its first
    // responder. A page shows a caret and focus rings only while it does.
    void set_has_system_focus(bool);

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
    void did_set_remote_layer(u32 context_id);
    void did_present_frame_in_remote_layer(Gfx::IntSize, double device_pixel_ratio);
    void did_finish_handling_key_event(u64 input_id, Web::KeyEvent);
    void did_finish_handling_mouse_event(u64 input_id);
    void release_input(u64 input_id);
    void did_change_cursor(Gfx::Cursor);
    void did_change_tooltip(Optional<ByteString>);

private:
    SwiftUIView(u64 view_id, Hub::ViewState);

    void notify_change();

    u64 m_view_id { 0 };
    Hub::ViewState m_state;
    RefPtr<Gfx::Bitmap const> m_favicon;
    u32 m_remote_layer_context_id { 0 };
    u64 m_next_input_id { 1 };
    HashMap<u64, OwnPtr<Web::BrowserInputData>> m_input_in_hub;
    Gfx::Cursor m_cursor { Gfx::StandardCursor::Arrow };
    Optional<ByteString> m_tooltip;
};

}

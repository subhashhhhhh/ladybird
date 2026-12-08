/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#pragma once

#include <AK/HashTable.h>
#include <AK/OwnPtr.h>
#include <AK/Vector.h>
#include <LibWebView/Settings.h>
#include <UI/SwiftUI/HubClientDefaults.h>

namespace Ladybird {

// The SwiftUI app's end of its connection to the Hub.
//
// Unlike the Qt frontend's HubConnection (UI/Qt/HubConnection.cpp), which hands each message to Qt's windows and tabs,
// this one starts from HubClientDefaults: every message is logged once and ignored until a feature here handles it.
class SwiftUIHubConnection final : public HubClientDefaults {
    C_OBJECT_ABSTRACT(SwiftUIHubConnection)

public:
    explicit SwiftUIHubConnection(NonnullOwnPtr<IPC::Transport>);
    virtual ~SwiftUIHubConnection() override;

    static SwiftUIHubConnection* the_if_connected();

    // The Hub has answered initialize(), so from now on the UI cannot go on without it.
    void did_initialize();

    // The browser's settings, which the Hub keeps, as it last sent them. Null until it has.
    WebView::Settings const* settings() const { return m_settings.ptr(); }
    void did_change_settings(StringView settings_json);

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
    virtual void view_favicon_change(u64 view_id, Optional<Gfx::ShareableBitmap> favicon) override;
    virtual void view_set_remote_layer(u64 view_id, Compositing::RemoteLayerHostHandle host_handle) override;
    virtual void view_did_present_frame_in_remote_layer(u64 view_id, Gfx::IntSize size, double device_pixel_ratio) override;
    virtual void view_finish_handling_key_event(u64 view_id, u64 input_id, Web::KeyEvent event) override;
    virtual void view_finish_handling_mouse_event(u64 view_id, u64 input_id, Web::MouseEvent event, Web::EventResult result) override;
    virtual void view_release_input(u64 view_id, u64 input_id) override;
    virtual void view_cursor_change(u64 view_id, Gfx::Cursor cursor) override;
    virtual void view_enter_tooltip_area(u64 view_id, ByteString tooltip) override;
    virtual void view_leave_tooltip_area(u64 view_id) override;

    // ^HubClientEndpoint: the system clipboard, which pages copy to and paste from (Engine/Clipboard.mm).
    virtual void app_set_clipboard_text(String text, WebView::Application::ClipboardType type) override;
    virtual void app_insert_clipboard_item(Web::Clipboard::SystemClipboardItem item) override;
    virtual void app_read_clipboard_text(u64 request_id, WebView::Application::ClipboardType type) override;
    virtual void app_read_clipboard_item(u64 request_id) override;
    // NB: The synchronized resize awaits these itself (SwiftUIView::await_synchronized_resize_frame). One that arrives
    //     after its wait gave up has nothing left to do.
    virtual void view_did_hold_synchronized_resize_frame(u64, u64) override { }
    virtual void view_did_commit_synchronized_resize(u64, u64) override { }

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
};

}

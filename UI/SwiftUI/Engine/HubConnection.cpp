/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <AK/Format.h>
#include <AK/JsonValue.h>
#include <LibCore/Process.h>
#include <UI/SwiftUI/Engine/HubConnection.h>
#include <UI/SwiftUI/Engine/View.h>

namespace Ladybird {

static SwiftUIHubConnection* s_the;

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

void SwiftUIHubConnection::view_favicon_change(u64 view_id, Optional<Gfx::ShareableBitmap> favicon)
{
    auto* view = SwiftUIView::find(view_id);
    if (!view)
        return;
    RefPtr<Gfx::Bitmap const> bitmap;
    if (favicon.has_value() && favicon->is_valid())
        bitmap = favicon->bitmap();
    view->did_change_favicon(move(bitmap));
}

void SwiftUIHubConnection::view_set_remote_layer(u64 view_id, Compositing::RemoteLayerHostHandle host_handle)
{
    auto* view = SwiftUIView::find(view_id);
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

void SwiftUIHubConnection::view_finish_handling_mouse_event(u64 view_id, u64 input_id, Web::MouseEvent, Web::EventResult)
{
    if (auto* view = SwiftUIView::find(view_id))
        view->did_finish_handling_mouse_event(input_id);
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

void SwiftUIHubConnection::did_change_settings(StringView settings_json)
{
    auto settings = JsonValue::from_string(settings_json);
    if (settings.is_error() || !settings.value().is_object()) {
        warnln("The Hub sent settings that are not a JSON object");
        return;
    }
    if (m_settings)
        m_settings->replace_with_json(settings.value(), WebView::Settings::PersistChange::No);
    else
        m_settings = make<WebView::Settings>(WebView::Settings::create_from_json(settings.value()));
}

void SwiftUIHubConnection::settings_changed(ByteString settings_json, u64)
{
    did_change_settings(settings_json);
}

void SwiftUIHubConnection::die()
{
    // NB: A Hub that ends before answering initialize() has just found that there is nothing for us to do.
    if (!m_did_initialize)
        return;

    // The UI has nothing left to show without the Hub. This matches the Qt frontend.
    Core::Process::terminate_immediately(1);
}

}

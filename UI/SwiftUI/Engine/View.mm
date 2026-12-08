/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <AK/HashMap.h>
#include <LibCore/Resource.h>
#include <LibGfx/Palette.h>
#include <LibGfx/SystemTheme.h>
#include <UI/SwiftUI/Engine/HubConnection.h>
#include <UI/SwiftUI/Engine/View.h>

namespace Ladybird {

static HashMap<u64, SwiftUIView*> s_views;

// The colors pages get for system colors (form controls, scrollbars, CSS system colors), from the engine's own theme
// files, as the Qt frontend starts out before applying its palette.
// FIXME: Take the accent and selection colors from NSColor, as the Qt frontend does from its palette.
static ErrorOr<Core::AnonymousBuffer> system_theme(bool dark)
{
    auto theme_file = dark ? "Dark"sv : "Default"sv;
    auto theme_ini = TRY(Core::Resource::load_from_uri(TRY(String::formatted("resource://themes/{}.ini", theme_file))));
    return Gfx::load_system_theme(theme_ini->filesystem_path().to_byte_string());
}

ErrorOr<NonnullOwnPtr<SwiftUIView>> SwiftUIView::create(DisplayMetadata const& metadata)
{
    auto* hub = SwiftUIHubConnection::the_if_connected();
    if (!hub)
        return Error::from_string_literal("The Hub is not connected");

    auto response = hub->create_view({
        .is_private = WebView::IsPrivate::No,
        .device_pixel_ratio = metadata.device_pixel_ratio,
        .maximum_frames_per_second = metadata.maximum_frames_per_second,
        .display_id = metadata.display_id,
        .high_dynamic_range_headroom = {},
        .system_theme = TRY(system_theme(metadata.websites_prefer_dark)),
        // FIXME: Send the screen's rects once the view is in a window (LAD-11).
        .screen_rects = {},
        .owner_view_id = {},
        .websites_prefer_dark = metadata.websites_prefer_dark,
        .is_tab = true,
    });
    if (response.view_id() == 0)
        return Error::from_string_literal("The Hub could not open a view");

    return adopt_nonnull_own_or_enomem(new (nothrow) SwiftUIView(response.view_id(), response.take_state()));
}

SwiftUIView::SwiftUIView(u64 view_id, Hub::ViewState state)
    : m_view_id(view_id)
    , m_state(move(state))
{
    s_views.set(m_view_id, this);
}

SwiftUIView::~SwiftUIView()
{
    s_views.remove(m_view_id);
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_destroy_view(m_view_id);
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

void SwiftUIView::reload()
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_view_reload(m_view_id, WebView::BypassCache::No);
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

/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#pragma once

#include <AK/Function.h>
#include <AK/Optional.h>
#include <AK/RefPtr.h>
#include <AK/Utf16String.h>
#include <AK/kmalloc.h>
#include <Hub/HubClientEndpoint.h>
#include <LibGfx/Bitmap.h>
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

    // From the Hub, through SwiftUIHubConnection.
    void did_change_state(Hub::ViewState);
    void did_change_title(Utf16String);
    void did_change_url(URL::URL);
    void did_change_loading_state(bool is_loading);
    void did_change_favicon(RefPtr<Gfx::Bitmap const>);

private:
    SwiftUIView(u64 view_id, Hub::ViewState);

    void notify_change();

    u64 m_view_id { 0 };
    Hub::ViewState m_state;
    RefPtr<Gfx::Bitmap const> m_favicon;
};

}

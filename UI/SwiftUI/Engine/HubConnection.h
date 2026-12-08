/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#pragma once

#include <AK/HashTable.h>
#include <AK/Vector.h>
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

    // ^IPC::ConnectionBase
    virtual void die() override;

    bool m_did_initialize { false };
    HashTable<StringView> m_ignored_messages;
    Vector<StringView> m_ignored_message_names;
};

}

/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#pragma once

#include <AK/ByteString.h>
#include <AK/Error.h>
#include <AK/NonnullRefPtr.h>
#include <AK/Optional.h>
#include <AK/Vector.h>
#include <Hub/HubClientEndpoint.h>
#include <LibCore/Process.h>
#include <UI/SwiftUI/Engine/HubConnection.h>

namespace Ladybird {

struct HubLaunch {
    // Set when the Hub answered initialize(): the browser runs, with this connection.
    RefPtr<SwiftUIHubConnection> connection;
    Optional<Core::Process> process;
    Optional<Hub::InitialState> initial_state;

    // Otherwise the Hub found nothing for this launch to do and ended, as when another Ladybird with this profile took
    // its URLs. How it ended is how the app should end.
    Optional<int> exit_status;
};

// Starts ladybird-hub, hands it its end of a Mach connection, and waits for it to answer initialize().
// This is the macOS part of the Qt frontend's Application::connect_to_hub() (UI/Qt/Application.cpp), without its Qt UI.
// Call it on the main thread, once the main event loop exists.
ErrorOr<HubLaunch> launch_hub(Vector<ByteString> const& browser_arguments);

// What only the UI can tell the Hub, from what this app supports today and the system's settings.
Hub::UIInfo current_ui_info();
// Tells every page and the Hub the app's appearance, after the system's changed or Spinne's own choice did.
void app_appearance_did_change();

}

/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import LadybirdBridge
import SwiftUI

@main
struct LadybirdApp: App {
    init() {
        // NB: Otherwise AppKit takes each command-line argument that isn't an option, such as a URL to open, for a file to
        //     open, and SwiftUI then shows no window at launch. The Hub gets the URLs (LBHub.launch) and resolves them.
        UserDefaults.standard.register(defaults: ["NSTreatUnknownArgumentsAsOpen": "NO"])
        LBEnvironment.initializePlatform()
        // Blocks until the Hub answers, as the Qt frontend does before showing anything. The window says how it went.
        LBHub.launch()
    }

    var body: some Scene {
        WindowGroup {
            BrowserWindowView()
                .frame(minWidth: 640, minHeight: 400)
        }
        .windowStyle(.hiddenTitleBar)
    }
}

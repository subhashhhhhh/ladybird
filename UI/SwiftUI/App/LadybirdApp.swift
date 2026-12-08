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
        BrowserController.shared.install()
    }

    var body: some Scene {
        WindowGroup(id: "browser") {
            BrowserWindowView()
                .frame(minWidth: 640, minHeight: 400)
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            TabCommands()
        }
    }
}

// The File menu's tab commands, and switching tabs from the keyboard. They act on the key window.
private struct TabCommands: Commands {
    @FocusedValue(\.browserWindow) private var window

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Tab") { window?.composeNewTab() }
                .keyboardShortcut("t")
                .disabled(window == nil)
            Button("Open Location…") { window?.focusAddressField() }
                .keyboardShortcut("l")
                .disabled(window == nil)
        }
        CommandGroup(after: .newItem) {
            Button("Close Tab") {
                guard let window else { return }
                if let tab = window.selectedTab {
                    window.close(tab)
                } else {
                    NSApp.keyWindow?.performClose(nil)
                }
            }
            .keyboardShortcut("w")
            .disabled(window == nil)
        }
        CommandGroup(before: .toolbar) {
            Button("Reload Page") { window?.selectedTab?.reload() }
                .keyboardShortcut("r")
                .disabled(window?.selectedTab == nil)
            Button("Stop Loading") { window?.selectedTab?.stopLoading() }
                .keyboardShortcut(".")
                .disabled(!(window?.selectedTab?.isLoading ?? false))
            Divider()
            Button("Back") { window?.selectedTab?.goBack() }
                .keyboardShortcut("[")
                .disabled(!(window?.selectedTab?.canGoBack ?? false))
            Button("Forward") { window?.selectedTab?.goForward() }
                .keyboardShortcut("]")
                .disabled(!(window?.selectedTab?.canGoForward ?? false))
            Divider()
        }
        CommandMenu("Tabs") {
            Button("Show Next Tab") { window?.selectNextTab(by: 1) }
                .keyboardShortcut(.tab, modifiers: .control)
            Button("Show Previous Tab") { window?.selectNextTab(by: -1) }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
            Divider()
            ForEach(1...9, id: \.self) { number in
                Button(number == 9 ? "Show Last Tab" : "Show Tab \(number)") { window?.selectTab(number: number) }
                    .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: .command)
            }
            Divider()
            Button("Clear Tabs") { window?.closeUnpinnedTabs() }
                .disabled(window?.tabs.isEmpty ?? true)
        }
    }
}

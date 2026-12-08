/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import LadybirdBridge
import SwiftUI

@main
struct LadybirdApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate

    init() {
        // NB: Otherwise AppKit takes each command-line argument that isn't an option, such as a URL to open, for a file to
        //     open, and SwiftUI then shows no window at launch. The Hub gets the URLs (LBHub.launch) and resolves them.
        // The windows come back through session restore (LAD-17), not through AppKit's window restoration, which would
        // bring back empty windows next to the ones the launch opens.
        UserDefaults.standard.register(defaults: [
            "NSTreatUnknownArgumentsAsOpen": "NO",
            "ApplePersistenceIgnoreState": true,
            "NSQuitAlwaysKeepsWindows": false,
        ])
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
            Button("New Window") { BrowserController.shared.openNewWindow() }
                .keyboardShortcut("n")
            Button("Open Location…") { window?.focusAddressField() }
                .keyboardShortcut("l")
                .disabled(window == nil)
        }
        CommandGroup(after: .newItem) {
            Button("Close Tab") {
                guard let window else { return }
                if let tab = window.selectedTab {
                    window.closeAskingPage(tab)
                } else {
                    window.requestWindowClose()
                }
            }
            .keyboardShortcut("w")
            .disabled(window == nil)
            Button("Close Window") { window?.requestWindowClose() }
                .keyboardShortcut("w", modifiers: [.command, .shift])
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
            Button("Move Tab to New Window") {
                if let tab = window?.selectedTab {
                    BrowserController.shared.moveToNewWindow(tab)
                }
            }
            .disabled(window?.selectedTab == nil)
            Button("Clear Tabs") { window?.closeUnpinnedTabs() }
                .disabled(window?.tabs.isEmpty ?? true)
        }
    }
}

// Before the app quits, pages that listen for beforeunload may ask the user, window by window, as in the Qt frontend.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            let controller = BrowserController.shared
            guard controller.anyPageNeedsBeforeUnloadCheck else { return .terminateNow }
            controller.runQuitPreflight { approved in
                NSApp.reply(toApplicationShouldTerminate: approved)
            }
            return .terminateLater
        }
    }
}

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

    // The app's settings (its window frames, compact mode, which side the tabs are on…) from before it was named
    // Spinne, when its bundle, and so its settings' domain, was Ladybird's. Copied once, into settings that have none.
    private static func adoptSettingsFromBeforeTheName() {
        guard let domain = Bundle.main.bundleIdentifier, UserDefaults.standard.persistentDomain(forName: domain)?.isEmpty ?? true else { return }
        for oldDomain in ["org.ladybird.Ladybird.Development.SwiftUI", "org.ladybird.Ladybird.SwiftUI"] {
            if let settings = UserDefaults.standard.persistentDomain(forName: oldDomain), !settings.isEmpty {
                UserDefaults.standard.setPersistentDomain(settings, forName: domain)
                return
            }
        }
    }

    init() {
        Self.adoptSettingsFromBeforeTheName()
        // NB: Otherwise AppKit takes each command-line argument that isn't an option, such as a URL to open, for a file to
        //     open, and SwiftUI then shows no window at launch. The Hub gets the URLs (LBHub.launch) and resolves them.
        // The windows come back through session restore (LAD-17), not through AppKit's window restoration, which would
        // bring back empty windows next to the ones the launch opens.
        UserDefaults.standard.register(defaults: [
            "NSTreatUnknownArgumentsAsOpen": "NO",
            "ApplePersistenceIgnoreState": true,
            "NSQuitAlwaysKeepsWindows": false,
        ])
        // NB: The app's tabs are its own, in the sidebar. AppKit's would add a second tab bar, and menu items for it.
        NSWindow.allowsAutomaticWindowTabbing = false
        LBEnvironment.initializePlatform()
        // Blocks until the Hub answers, as the Qt frontend does before showing anything. The window says how it went.
        // A Hub that ends before answering found a browser already running with this profile, and gave it what this
        // launch asked for (URLs, --new-window). There is nothing left to do, so the app ends with the Hub's status, as
        // the Qt frontend does.
        if LBHub.launch() == .ended {
            exit(LBHub.exitStatus)
        }
        BrowserController.shared.install()
        LBSession.start()
    }

    var body: some Scene {
        WindowGroup(id: "browser") {
            BrowserWindowView()
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            TabCommands()
            DebugCommands()
        }
        Window("Task Manager", id: "task-manager") {
            TaskManagerView()
        }
        .defaultSize(width: 820, height: 620)
        Window("Compositor Layers", id: "compositor-layers") {
            CompositorLayersView()
        }
        .defaultSize(width: 1240, height: 560)
    }
}

// The File menu's tab commands, and switching tabs from the keyboard. They act on the key window.
private struct TabCommands: Commands {
    @FocusedValue(\.browserWindow) private var window
    @Environment(\.openWindow) private var openWindow

    private var hasSpaces: Bool { window.map { !$0.isPrivate } ?? false }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Tab") { window?.composeNewTab() }
                .keyboardShortcut("t")
                .disabled(window == nil)
            Button("New Window") { BrowserController.shared.openNewWindow() }
                .keyboardShortcut("n")
            Button("New Private Window") { BrowserController.shared.openNewWindow(isPrivate: true) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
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
            // NB: Not disabled from LBSession.hasClosedUnits, which SwiftUI wouldn't see change.
            Button("Reopen Closed Tab") { BrowserController.shared.reopenClosed(from: window) }
                .keyboardShortcut("t", modifiers: [.command, .shift])
        }
        CommandGroup(before: .toolbar) {
            Button("Reload Page") { window?.selectedTab?.reload() }
                .keyboardShortcut("r")
                .disabled(window?.selectedTab == nil)
            Button("Reload Page Without Cache") { window?.selectedTab?.reloadBypassingCache() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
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
            // NB: ⌘=, as + needs Shift on most keyboards.
            Button("Zoom In") { window?.selectedTab?.zoomIn() }
                .keyboardShortcut("=")
                .disabled(window?.selectedTab == nil)
            Button("Zoom Out") { window?.selectedTab?.zoomOut() }
                .keyboardShortcut("-")
                .disabled(window?.selectedTab == nil)
            Button("Actual Size") { window?.selectedTab?.resetZoom() }
                .keyboardShortcut("0")
                .disabled(window?.selectedTab == nil)
            Divider()
            Button("View Page Source") { window?.selectedTab?.viewSource() }
                .keyboardShortcut("u", modifiers: [.command, .option])
                .disabled(!(window?.selectedTab?.canViewSource ?? false))
            Toggle("Compact Mode", isOn: Binding(get: { SidebarLayout.shared.isCompact }, set: { SidebarLayout.shared.isCompact = $0 }))
                .keyboardShortcut("s")
            Toggle("Tabs on the Right", isOn: Binding(get: { SidebarLayout.shared.isOnRight }, set: { SidebarLayout.shared.isOnRight = $0 }))
            Button("Take Screenshot…") { window?.selectedTab?.startScreenshot() }
                .disabled(window?.selectedTab == nil)
            Divider()
            // NB: For Firefox's developer tools to connect (LAD-45). The bar over the page tells the port while it's on.
            Button(NotificationBarsModel.shared.devToolsPort == nil ? "Enable DevTools" : "Disable DevTools") { LBHub.toggleDevTools() }
            Divider()
        }
        CommandGroup(after: .textEditing) {
            Button("Find…") { window?.selectedTab?.openFindBar() }
                .keyboardShortcut("f")
                .disabled(window?.selectedTab == nil)
            Button("Find Next") { window?.selectedTab?.findNext() }
                .keyboardShortcut("g")
                .disabled(window?.selectedTab == nil)
            Button("Find Previous") { window?.selectedTab?.findPrevious() }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(window?.selectedTab == nil)
        }
        CommandGroup(after: .pasteboard) {
            // NB: For the page, and for a text field, each of which handles pasteAsPlainText:.
            Button("Paste and Match Style") { NSApp.sendAction(#selector(NSTextView.pasteAsPlainText(_:)), to: nil, from: nil) }
                .keyboardShortcut("v", modifiers: [.command, .option, .shift])
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { BrowserController.shared.activateOrOpenTab(with: URL(string: "about:settings")!) }
                .keyboardShortcut(",")
        }
        CommandMenu("History") {
            Button("Show All History") { BrowserController.shared.activateOrOpenTab(with: URL(string: "about:history")!) }
                .keyboardShortcut("y")
            Button("Clear Browsing Data…") { BrowserController.shared.activateOrOpenTab(with: URL(string: "about:settings#clearBrowsingData")!) }
                .keyboardShortcut(.delete, modifiers: [.command, .shift])
        }
        CommandMenu("Bookmarks") {
            Button(window.flatMap { w in w.selectedTab?.url.map { BookmarksModel.shared.isBookmarked($0) } } == true ? "Edit Bookmark…" : "Bookmark This Page…") {
                window?.toggleBookmarkEditor()
            }
            .keyboardShortcut("d")
            .disabled(window?.selectedTab?.url == nil)
            Button("Show All Bookmarks") { BrowserController.shared.activateOrOpenTab(with: URL(string: "about:bookmarks")!) }
                .keyboardShortcut("b", modifiers: [.command, .option])
            Divider()
            BookmarkMenuItems(items: BookmarksModel.shared.rootItems)
        }
        CommandGroup(before: .windowList) {
            Button("Downloads") { BrowserController.shared.activateOrOpenTab(with: URL(string: "about:downloads")!) }
                .keyboardShortcut("l", modifiers: [.command, .option])
            Button("Task Manager") { openWindow(id: "task-manager") }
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
            Button(window?.selectedTab?.isPinned == true ? "Unpin Tab" : "Pin Tab") {
                guard let window, let tab = window.selectedTab else { return }
                if tab.isPinned {
                    window.unpin(tab)
                } else {
                    window.pin(tab)
                }
            }
            .disabled(window?.selectedTab == nil)
            Button("Clear Tabs") { window?.closeUnpinnedTabs() }
                .disabled(window?.listTabs.isEmpty ?? true)
            Divider()
            // Spaces (LAD-47). A private window has one only.
            Button("Next Space") { window?.switchToAdjacentSpace(by: 1) }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                .disabled(!hasSpaces)
            Button("Previous Space") { window?.switchToAdjacentSpace(by: -1) }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                .disabled(!hasSpaces)
            ForEach(1...9, id: \.self) { number in
                Button("Show Space \(number)") { window?.switchToSpace(number: number) }
                    .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: .control)
                    .disabled(!hasSpaces)
            }
            Button("New Space") { window?.addSpace() }
                .keyboardShortcut("n", modifiers: [.control, .shift])
                .disabled(!hasSpaces)
            Button("Edit Space…") { window?.editingSpaceID = window?.activeSpaceID }
                .disabled(!hasSpaces)
            Button("Delete Space") {
                if let window {
                    window.requestDeleteSpace(window.activeSpaceID)
                }
            }
            .disabled(!hasSpaces || (window?.spaces.count ?? 0) < 2)
        }
    }
}

// Before the app quits, pages that listen for beforeunload may ask the user, window by window, as in the Qt frontend.
// Then every page is closed, as when its tab closes.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidBecomeActive(_ notification: Notification) {
        LBHub.applicationDidBecomeActive()
    }

    // NB: The links and files the browser was launched with went to the Hub before AppKit started (HubLauncher), so
    //     these are only the ones opened while it runs.
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            BrowserController.shared.openExternalURLs(urls)
        }
    }

        func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        QuitWatchdog.start()
        return MainActor.assumeIsolated {
            let controller = BrowserController.shared
            // The windows stay open in the session store as they close, for the next launch.
            LBSession.applicationQuitting()
            controller.isQuitting = true
            guard controller.anyPageNeedsBeforeUnloadCheck else {
                return closePagesAndTerminate(controller)
            }
            controller.runQuitPreflight { approved in
                guard approved else {
                    QuitWatchdog.stop()
                    LBSession.applicationQuitAborted()
                    controller.isQuitting = false
                    NSApp.reply(toApplicationShouldTerminate: false)
                    return
                }
                // NB: Not from inside the page's reply.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { _ = self.closePagesAndTerminate(controller, replying: true) }
                }
            }
            return .terminateLater
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            LBSession.markCleanExit()
            SidebarStore.shared.saveNow()
        }
    }

    // NB: Each page is asked to unload as its view closes. The Hub finishes those closes on its own.
    @MainActor
    private func closePagesAndTerminate(_ controller: BrowserController, replying: Bool = false) -> NSApplication.TerminateReply {
        _ = controller.closeAllPages()
        if replying {
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateNow
    }
}

// A quit ends even when the Hub hangs: asking whether a page wants to be asked before it goes is a call to the Hub that
// waits for its answer, and a Hub stuck (as on a system prompt for the Downloads folder that no one answers) left the app
// waiting with it, and it never quit. While a quit goes on, a thread of its own checks that the main thread still
// answers; once it hasn't for a while, the app ends, and the process reaper ends the helpers. A quit waiting on the user,
// as on a page's "Leave this page?", keeps the main thread answering, so it waits as long as the user takes.
enum QuitWatchdog {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var generation = 0
    nonisolated(unsafe) private static var lastAnswer = Date()
    private static let patience: TimeInterval = 6

    static func start() {
        lock.lock()
        generation += 1
        let running = generation
        lastAnswer = Date()
        lock.unlock()
        let thread = Thread {
            while true {
                Thread.sleep(forTimeInterval: 0.5)
                lock.lock()
                let current = generation
                let silence = Date().timeIntervalSince(lastAnswer)
                lock.unlock()
                guard current == running else { return }
                if silence > patience {
                    FileHandle.standardError.write(Data("Spinne: the app stopped answering while it quit; quitting now\n".utf8))
                    _exit(0)
                }
                DispatchQueue.main.async {
                    lock.lock()
                    lastAnswer = Date()
                    lock.unlock()
                }
            }
        }
        thread.name = "Quit watchdog"
        thread.start()
    }

    // The quit was called off.
    static func stop() {
        lock.lock()
        generation += 1
        lock.unlock()
    }
}

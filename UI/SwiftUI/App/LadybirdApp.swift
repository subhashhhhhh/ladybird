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
        // NB: A test launch that asks for a keychain of its own learns at once whether it was refused (LAD-56).
        if UserDefaults.standard.string(forKey: "LadybirdTestKeychain") != nil {
            _ = PasswordStore.testKeychain
        }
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
        // Light, dark or the system's, as the theme picker's buttons last set it (LAD-63).
        if AppearanceChoice.current != .auto {
            AppearanceChoice.current.apply(saving: false)
        }
        LBSession.start()
    }

    var body: some Scene {
        WindowGroup(id: "browser") {
            BrowserWindowView()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 820)
        .commands {
            TabCommands()
            DebugCommands()
        }
        // Spinne's own Settings (LAD-72).
        Window("Settings", id: "settings") {
            SettingsWindowView()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1000, height: 700)
        // Spinne's own Bookmarks and History (LAD-71).
        Window("Bookmarks", id: "bookmarks") {
            BookmarksWindowView()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1100, height: 720)
        Window("History", id: "history") {
            HistoryWindowView()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1100, height: 720)
        Window("Passwords", id: "passwords") {
            PasswordsView()
        }
        .defaultSize(width: 620, height: 480)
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

    private var context: CommandContext {
        let openWindow = openWindow
        return CommandContext(window: window, openWindow: { openWindow(id: $0) })
    }

    // NB: Each item is a command of BrowserCommands, which the command bar lists too (LAD-55).
    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            CommandMenuButton(BrowserCommands.newTab, context)
            CommandMenuButton(BrowserCommands.newWindow, context)
            CommandMenuButton(BrowserCommands.newPrivateWindow, context)
            CommandMenuButton(BrowserCommands.openLocation, context)
        }
        CommandGroup(after: .newItem) {
            CommandMenuButton(BrowserCommands.closeTab, context)
            CommandMenuButton(BrowserCommands.closeWindow, context)
            CommandMenuButton(BrowserCommands.reopenClosedTab, context)
            Divider()
            CommandMenuButton(BrowserCommands.importFromBrowser, context)
        }
        CommandGroup(before: .toolbar) {
            CommandMenuButton(BrowserCommands.reload, context)
            CommandMenuButton(BrowserCommands.reloadWithoutCache, context)
            CommandMenuButton(BrowserCommands.stopLoading, context)
            Divider()
            CommandMenuButton(BrowserCommands.back, context)
            CommandMenuButton(BrowserCommands.forward, context)
            Divider()
            CommandMenuButton(BrowserCommands.zoomIn, context)
            CommandMenuButton(BrowserCommands.zoomOut, context)
            CommandMenuButton(BrowserCommands.actualSize, context)
            Divider()
            CommandMenuButton(BrowserCommands.viewSource, context)
            // NB: Check marks in the menu; the command bar names what each does instead.
            Toggle("Compact Mode", isOn: Binding(get: { SidebarLayout.shared.isCompact }, set: { SidebarLayout.shared.isCompact = $0 }))
                .keyboardShortcut(BrowserCommands.compactMode.shortcut)
            Toggle("Tabs on the Right", isOn: Binding(get: { SidebarLayout.shared.isOnRight }, set: { SidebarLayout.shared.isOnRight = $0 }))
                .keyboardShortcut(BrowserCommands.tabsOnRight.shortcut)
            CommandMenuButton(BrowserCommands.screenshot, context)
            Divider()
            CommandMenuButton(BrowserCommands.devTools, context)
            Divider()
        }
        CommandGroup(after: .textEditing) {
            CommandMenuButton(BrowserCommands.find, context)
            CommandMenuButton(BrowserCommands.findNext, context)
            CommandMenuButton(BrowserCommands.findPrevious, context)
        }
        CommandGroup(after: .pasteboard) {
            // NB: For the page, and for a text field, each of which handles pasteAsPlainText:.
            Button("Paste and Match Style") { NSApp.sendAction(#selector(NSTextView.pasteAsPlainText(_:)), to: nil, from: nil) }
                .keyboardShortcut("v", modifiers: [.command, .option, .shift])
        }
        CommandGroup(replacing: .appSettings) {
            CommandMenuButton(BrowserCommands.settings, context)
            CommandMenuButton(BrowserCommands.passwords, context)
        }
        CommandMenu("History") {
            CommandMenuButton(BrowserCommands.home, context)
            CommandMenuButton(BrowserCommands.history, context)
            CommandMenuButton(BrowserCommands.clearBrowsingData, context)
        }
        CommandMenu("Bookmarks") {
            CommandMenuButton(BrowserCommands.bookmark, context)
            CommandMenuButton(BrowserCommands.showBookmarks, context)
            Divider()
            BookmarkMenuItems(items: BookmarksModel.shared.rootItems)
        }
        // The welcome again (LAD-59), after what the Help menu already has.
        CommandGroup(after: .help) {
            CommandMenuButton(BrowserCommands.showWelcome, context)
        }
        CommandGroup(before: .windowList) {
            CommandMenuButton(BrowserCommands.downloads, context)
            CommandMenuButton(BrowserCommands.taskManager, context)
            Divider()
        }
        CommandMenu("Tabs") {
            CommandMenuButton(BrowserCommands.nextTab, context)
            CommandMenuButton(BrowserCommands.previousTab, context)
            Divider()
            ForEach(1...9, id: \.self) { number in
                Button(number == 9 ? "Show Last Tab" : "Show Tab \(number)") { window?.selectTab(number: number) }
                    .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: .command)
            }
            Divider()
            CommandMenuButton(BrowserCommands.muteTab, context)
            CommandMenuButton(BrowserCommands.duplicateTab, context)
            CommandMenuButton(BrowserCommands.moveTabToNewWindow, context)
            CommandMenuButton(BrowserCommands.pinTab, context)
            CommandMenuButton(BrowserCommands.clearTabs, context)
            Divider()
            // Spaces (LAD-47). A private window has one only.
            CommandMenuButton(BrowserCommands.nextSpace, context)
            CommandMenuButton(BrowserCommands.previousSpace, context)
            ForEach(1...9, id: \.self) { number in
                Button("Show Space \(number)") { window?.switchToSpace(number: number) }
                    .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: .control)
                    .disabled(!hasSpaces)
            }
            CommandMenuButton(BrowserCommands.newSpace, context)
            CommandMenuButton(BrowserCommands.editSpace, context)
            CommandMenuButton(BrowserCommands.deleteSpace, context)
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

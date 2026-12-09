/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import AppKit
import LadybirdBridge
import SwiftUI

// The command bar (LAD-55): one box over the page, as Arc's, Zen's and Yab's. What is typed into it is an address to go
// to or words to search for, as the omnibox suggests (LAD-28), the name of an open tab to show, or the name of a command,
// from the same list as the menu bar's. ⌘T opens it for a new tab, ⌘L for the tab shown.
struct CommandBar: View {
    let window: WindowModel
    @Environment(\.openWindow) private var openWindow
    @State private var text = ""
    // The text the app put in the field, rather than the user: no edit, so the omnibox isn't told of it.
    @State private var textSetByApp = ""
    // What the user typed, which the tab and command rows are found by: not what the omnibox put in the field.
    @State private var query = ""
    @FocusState private var fieldIsFocused: Bool
    @State private var hasHadFocus = false
    @State private var suggestions = AddressSuggestions()
    // The tab or command row chosen with the arrow keys, if one is, before the omnibox's rows.
    @State private var selection: Int?
    // ⌘Return opens what was chosen in a new tab, even from the tab shown.
    @State private var opensInNewTab = false

    private static let maximumTabRows = 4
    private static let maximumCommandRows = 5

    private var opensForNewTab: Bool { window.commandBarTarget == .newTab }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: opensForNewTab ? "plus" : "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                TextField(opensForNewTab ? "Search, enter an address, or find a tab or command" : "Search or enter address", text: $text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 17))
                    .focused($fieldIsFocused)
                    .accessibilityIdentifier("command-bar-field")
                    // NB: Return from the keyboard goes to the rows or the omnibox before this (see handleKey); this is
                    //     for an assistive app's confirm.
                    .onSubmit { confirm() }
                    .onExitCommand { window.closeCommandBar() }
                    .onChange(of: text) { _, newText in
                        // NB: Not while an input method composes, as after a dead key: the text isn't the user's yet.
                        guard fieldIsFocused, newText != textSetByApp, !isComposing else { return }
                        query = newText
                        selection = nil
                        suggestions.textEdited(newText, cursorAtEnd: cursorIsAtEnd)
                    }
            }
            .padding(.horizontal, 16)
            .frame(height: 52)

            let tabs = tabRows
            let commands = commandRows
            if !tabs.isEmpty || !commands.isEmpty || suggestions.isVisible {
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        if !tabs.isEmpty {
                            SectionTitle(text: "Switch to Tab")
                            ForEach(Array(tabs.enumerated()), id: \.element.tab.id) { index, match in
                                OwnRow(icon: match.tab.favicon.map(Image.init(nsImage:)) ?? Image(systemName: "square.on.square"),
                                    title: match.tab.title.isEmpty ? match.tab.siteForDisplay : match.tab.title,
                                    detail: match.window === window ? match.tab.siteForDisplay : "\(match.tab.siteForDisplay) · other window",
                                    shortcut: nil, kind: "tab", isSelected: selection == index) {
                                    perform(row: index)
                                }
                            }
                        }
                        if !commands.isEmpty {
                            SectionTitle(text: "Commands")
                            ForEach(Array(commands.enumerated()), id: \.element.id) { index, command in
                                OwnRow(icon: Image(systemName: "command"), title: command.title(window), detail: nil,
                                    shortcut: command.shortcutText, kind: "command", isSelected: selection == tabs.count + index) {
                                    perform(row: tabs.count + index)
                                }
                            }
                        }
                        if suggestions.isVisible {
                            if !tabs.isEmpty || !commands.isEmpty {
                                SectionTitle(text: "Go or Search")
                            }
                            ForEach(Array(suggestions.rows.enumerated()), id: \.offset) { index, row in
                                SuggestionRow(row: row, isSelected: selection == nil && index == suggestions.selectedRow)
                                    .contentShape(Rectangle())
                                    .onTapGesture { suggestions.choose(row: index) }
                                    .accessibilityAction(.default) { suggestions.choose(row: index) }
                                    .accessibilityIdentifier("command-bar-row")
                            }
                        }
                    }
                    .padding(6)
                }
                .frame(maxHeight: 420)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(width: 640)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.12)))
        .shadow(color: .black.opacity(0.35), radius: 24, y: 10)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Command Bar")
        .accessibilityIdentifier("command-bar")
        .onAppear {
            suggestions.onShowText = { shown, selectionStart in
                // NB: Setting the text would end a composition the user is in the middle of.
                guard !isComposing else { return }
                setText(shown)
                // NB: After SwiftUI has put the text in the field editor.
                DispatchQueue.main.async {
                    guard let editor = window.nsWindow?.firstResponder as? NSTextView, editor.string == shown else { return }
                    let length = (shown as NSString).length
                    let start = min(selectionStart ?? length, length)
                    editor.setSelectedRange(NSRange(location: start, length: length - start))
                }
            }
            suggestions.onCommit = { committed, url in
                go(url?.absoluteString ?? committed)
            }
            suggestions.keyInterceptor = { event in handleKey(event) }
            start()
        }
        .onChange(of: window.commandBarRequests) { _, _ in start() }
        .onChange(of: fieldIsFocused) { _, focused in
            window.addressIsFocused = focused
            if focused {
                hasHadFocus = true
                suggestions.beginEditing(text, isPrivate: window.isPrivate, window: window.nsWindow)
            } else if hasHadFocus {
                // The user went elsewhere, as by clicking the page: the bar closes, and does nothing. A new tab is
                // still composed if the keyboard went to the sidebar's address field, which takes it from here.
                suggestions.endEditing()
                let keepsComposing = window.nsWindow?.firstResponder is NSTextView
                window.closeCommandBar(focusingPage: false, keepsComposing: keepsComposing)
            }
        }
        .onDisappear {
            suggestions.keyInterceptor = nil
            suggestions.endEditing()
        }
    }

    // MARK: Opening

    // The bar starts over: the tab's address to type over, or nothing for a new tab, all selected.
    private func start() {
        selection = nil
        opensInNewTab = false
        query = ""
        setText(opensForNewTab ? "" : editableURL)
        // NB: The page view has the keyboard, and keeps it from SwiftUI's focus unless AppKit lets go of it first.
        DispatchQueue.main.async {
            if window.nsWindow?.firstResponder is LBPageView {
                window.nsWindow?.makeFirstResponder(nil)
            }
            fieldIsFocused = true
            if hasHadFocus {
                suggestions.beginEditing(text, isPrivate: window.isPrivate, window: window.nsWindow)
            }
            DispatchQueue.main.async {
                (window.nsWindow?.firstResponder as? NSTextView)?.selectAll(nil)
            }
        }
    }

    private func setText(_ newText: String) {
        textSetByApp = newText
        text = newText
    }

    // The new tab page's own URL never shows, as in Chrome and Safari: it is empty, to type in.
    private var editableURL: String {
        guard let tab = window.selectedTab, tab.url?.absoluteString != LBHub.newTabPageURL.absoluteString else { return "" }
        return tab.url?.absoluteString ?? ""
    }

    private var isComposing: Bool {
        (window.nsWindow?.firstResponder as? NSTextView)?.hasMarkedText() ?? false
    }

    private var cursorIsAtEnd: Bool {
        guard let editor = window.nsWindow?.firstResponder as? NSTextView else { return true }
        return NSMaxRange(editor.selectedRange()) == (editor.string as NSString).length
    }

    // MARK: Rows of its own

    private struct TabMatch {
        let tab: TabModel
        let window: WindowModel
    }

    // What the user typed, as words to find, ignoring case.
    private var queryWords: [String] {
        query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private static func matches(_ words: [String], in haystacks: [String]) -> Bool {
        let haystack = haystacks.joined(separator: " ").lowercased()
        return words.allSatisfy { haystack.contains($0) }
    }

    // Open tabs whose title or address has what was typed, in every window of the same kind: a private window's bar
    // finds only private tabs, and a normal one's only normal tabs. Not the tab shown when the bar is for it (⌘L), as
    // the user is there already; after ⌘T it is one to go back to like any other.
    private var tabRows: [TabMatch] {
        let words = queryWords
        guard !words.isEmpty else { return [] }
        var found: [TabMatch] = []
        let windows = [window] + BrowserController.shared.allWindows.filter { $0 !== window && $0.isPrivate == window.isPrivate && !$0.isPopup }
        for candidate in windows {
            for tab in candidate.tabs where opensForNewTab || !(candidate === window && tab.id == window.selectedTabID) {
                if Self.matches(words, in: [tab.title, tab.url?.absoluteString ?? ""]) {
                    found.append(TabMatch(tab: tab, window: candidate))
                    if found.count == Self.maximumTabRows {
                        return found
                    }
                }
            }
        }
        return found
    }

    // Commands whose name has what was typed, of those that can be done now: the menu bar's, and going to or moving the
    // tab to each other Space of the window.
    private var commandRows: [BrowserCommand] {
        let words = queryWords
        guard !words.isEmpty else { return [] }
        var commands = BrowserCommands.all.filter { $0.showsInCommandBar }
        if !window.isPrivate {
            for space in window.spaces where space.id != window.activeSpaceID {
                commands.append(BrowserCommand("switch-to-space-\(space.id)", "Switch to Space \(space.name)", keywords: ["space"]) {
                    $0.window?.switchToSpace(space.id)
                })
                // NB: Into another container, the tab is reopened once the user agrees (LAD-54), so the title asks.
                let asks = window.selectedTab.map { !window.canMove($0, toSpace: space.id) } ?? false
                commands.append(BrowserCommand("move-tab-to-space-\(space.id)", "Move Tab to \(space.name)\(asks ? "…" : "")", keywords: ["space"],
                    isAvailable: { window in
                        guard let window, let tab = window.selectedTab else { return false }
                        return window.canRequestMove(tab, toSpace: space.id)
                    }) { context in
                    if let window = context.window, let tab = window.selectedTab {
                        window.requestMove(tab, toSpace: space.id)
                    }
                })
            }
        }
        return Array(commands.filter { command in
            command.isAvailable(window) && command.isOfferedInBar() && Self.matches(words, in: [command.title(window)] + command.keywords)
        }.prefix(Self.maximumCommandRows))
    }

    private func perform(row: Int) {
        let tabs = tabRows
        if row < tabs.count {
            let match = tabs[row]
            window.closeCommandBar(focusingPage: false)
            match.window.select(match.tab)
            if match.window !== window {
                match.window.nsWindow?.makeKeyAndOrderFront(nil)
            }
            match.window.focusPage()
            return
        }
        let commands = commandRows
        guard row - tabs.count < commands.count else { return }
        let command = commands[row - tabs.count]
        window.closeCommandBar()
        let openWindow = openWindow
        command.perform(CommandContext(window: window, openWindow: { openWindow(id: $0) }))
    }

    // MARK: Going

    private func confirm() {
        if let selection {
            perform(row: selection)
        } else if suggestions.isAvailable {
            suggestions.returnPressed()
        } else {
            go(text)
        }
    }

    private func go(_ input: String) {
        let newTab = opensForNewTab || opensInNewTab || window.selectedTab == nil
        opensInNewTab = false
        if newTab {
            if window.openNewTab(userInput: input) {
                window.closeCommandBar()
            }
        } else if let tab = window.selectedTab, tab.load(userInput: input) {
            window.closeCommandBar()
        }
    }

    // The keys the bar takes before the omnibox: ↑ and ↓ through its own rows first, Return and ⌘Return to do the
    // row chosen, Tab to take the completion, and Escape to close. Nil leaves a key to the omnibox.
    private func handleKey(_ event: NSEvent) -> Bool? {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let ownCount = tabRows.count + commandRows.count
        switch event.keyCode {
        case 125 where modifiers.isEmpty: // ↓
            if let current = selection {
                if current + 1 < ownCount {
                    selection = current + 1
                } else if suggestions.selectNextSuggestion() {
                    selection = nil
                }
                return true
            }
            if ownCount > 0, !suggestions.omniboxHasSelection {
                selection = 0
                return true
            }
            return nil
        case 126 where modifiers.isEmpty: // ↑
            if let current = selection {
                selection = current > 0 ? current - 1 : nil
                return true
            }
            if ownCount > 0, suggestions.selectedRow == 0 {
                _ = suggestions.selectPreviousSuggestion()
                selection = ownCount - 1
                return true
            }
            return nil
        case 36, 76: // Return and Enter
            if modifiers == .command {
                opensInNewTab = true
            } else if !modifiers.isEmpty {
                return nil
            }
            confirm()
            return true
        case 48 where modifiers.isEmpty: // Tab
            _ = suggestions.acceptCompletion()
            return true
        case 53: // Escape
            window.closeCommandBar()
            return true
        default:
            return nil
        }
    }
}

private struct SectionTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.top, 6)
            .padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }
}

// A row for an open tab or a command: what it is, where or what it does, and a command's shortcut.
private struct OwnRow: View {
    let icon: Image
    let title: String
    let detail: String?
    let shortcut: String?
    let kind: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            icon
                .resizable()
                .scaledToFit()
                .frame(width: 16, height: 16)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: title)
                    .lineLimit(1)
                if let detail, !detail.isEmpty {
                    Text(verbatim: detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if kind == "tab" {
                Text("Switch to Tab")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let shortcut {
                Text(verbatim: shortcut)
                    .font(.system(size: 12, design: .rounded))
                    .foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(isSelected ? Color.accentColor.opacity(0.35) : .clear, in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityHint(Text(verbatim: [kind == "tab" ? "Switch to tab" : "Command", detail, shortcut].compactMap { $0 }.joined(separator: ", ")))
        .accessibilityValue(kind)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, action)
        .accessibilityIdentifier("command-bar-row")
    }
}

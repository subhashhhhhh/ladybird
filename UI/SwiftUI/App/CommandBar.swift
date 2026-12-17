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
//
// How it looks and behaves follows the best of the reference browsers (LAD-58, references/COMMAND-BAR-COMPARE.md): one
// ranked list in one row style, recent tabs before anything is typed, an Actions list on Tab, a site to search on Tab,
// Escape backing out one step at a time, and no motion but a shake when Return has nowhere to go.
struct CommandBar: View {
    let window: WindowModel
    var width: CGFloat = 652
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var text = ""
    // The text the app put in the field, rather than the user: no edit, so the omnibox isn't told of it.
    // Text the bar itself has just put in the field, until the field reports it: that one change is not the user's.
    // NB: Only until then. Kept longer, it swallowed every later edit that came to the same text: the field emptied
    //     again after typing, a completion typed out in full, the draft the bar reopened with typed once more. The rows
    //     then stayed those of the text before.
    @State private var textSetByApp: String?
    // Watches the field's own text while it has the keyboard, for text set there without typing (see followEditor()).
    @State private var editorObserver: NSObjectProtocol?
    // What the user typed, which the rows are found by: not what the omnibox completed in the field.
    @State private var query = ""
    @FocusState private var fieldIsFocused: Bool
    @State private var hasHadFocus = false
    @State private var suggestions = AddressSuggestions()
    // The row chosen with the arrow keys. Until the user moves, the first row that goes somewhere is chosen.
    @State private var chosenRow: Int?
    @State private var userChoseRow = false
    // Return's variants: ⌘ opens a new tab, ⌥ opens beside the tab shown.
    @State private var opensInNewTab = false
    @State private var opensInSplit = false
    // Tab on the empty field lists every command, with an "Actions" pill.
    @State private var isInActions = false
    // A site to search, as a chip in the field, after Tab on "Search YouTube".
    @State private var siteChip: SiteSearch?
    // The rows stay as they are while the pointer is over them, so that what it is about to click doesn't move.
    @State private var isPointerOverList = false
    @State private var heldRows: [BarRow]?
    @State private var heldQuery = ""
    // Return had nowhere to go: a red ring, and a shake, until the next key.
    @State private var nowhereToGo = false
    @State private var shakes = 0
    @State private var frequentSites: [LBHistorySite] = []
    // The row under the pointer, once the pointer has moved: one resting where the bar opened doesn't choose (Yab).
    @State private var hoveredRowID: String?
    @State private var pointerRestingAt: CGPoint?
    // Keys typed after ⌘T but before the field has the keyboard, which the field gets once it does.
    @State private var earlyKeys = ""
    @State private var earlyKeyMonitor: Any?

    private static let maximumRows = 8
    private static let maximumTabRows = 2
    private static let maximumCommandRows = 4
    private static let maximumPageRows = 4
    private static let maximumRecentTabs = 5
    private static let maximumFrequentSites = 3
    private static let draftLifetime: TimeInterval = 45
    private static let rowHeight: CGFloat = 44
    private static let rowSpacing: CGFloat = 2
    // Concentric corners: the box's, and the rows' inside the list's inset.
    private static let cornerRadius: CGFloat = 16
    private static let listInset: CGFloat = 8

    private var opensForNewTab: Bool { window.commandBarTarget == .newTab }
    private var barContainer: TabContainer? {
        opensForNewTab ? window.composingContainer : ContainerStore.shared.container(window.selectedTab?.containerID)
    }

    var body: some View {
        let rows = self.rows
        let selected = selectedRow(in: rows)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                // The chosen row's icon, as Ardia's field shows where Return goes; the magnifier when nothing is chosen.
                Group {
                    if let selected, selected < rows.count {
                        rowIcon(rows[selected])
                            .resizable()
                            .scaledToFit()
                            .frame(width: 18, height: 18)
                    } else {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 16))
                    }
                }
                .foregroundStyle(.secondary)
                .frame(width: 22)
                .accessibilityHidden(true)
                if isInActions {
                    Pill(text: "Actions")
                        .accessibilityIdentifier("command-bar-actions-pill")
                }
                if let siteChip {
                    Pill(text: siteChip.name)
                        .accessibilityIdentifier("command-bar-site-chip")
                }
                // The container the tab opens in (LAD-27): the one chosen for a new tab, or the shown tab's own.
                if let container = barContainer {
                    ContainerChip(container: container)
                        .accessibilityIdentifier("command-bar-container-chip")
                }
                TextField("", text: $text, prompt: Text(verbatim: placeholder).foregroundStyle(Color.primary.opacity(0.3)))
                    .textFieldStyle(.plain)
                    .font(.system(size: 18, weight: .regular))
                    .accessibilityLabel(Text(verbatim: placeholder))
                    // NB: The field fills its row, so all of the row takes a click, and assistive apps see it so.
                    .frame(maxWidth: .infinity, minHeight: 56, maxHeight: 56)
                    .contentShape(Rectangle())
                    .focused($fieldIsFocused)
                    .accessibilityIdentifier("command-bar-field")
                    // NB: Return from the keyboard goes to the rows or the omnibox before this (see handleKey); this is
                    //     for an assistive app's confirm.
                    .onSubmit {
                        // NB: Text an assistive app set and confirmed at once may not have reached the bar yet; it goes
                        //     where it says, as the rows are still those of the text before it.
                        if let typed = textTheBarMissed() {
                            Self.log("submit of text set without typing")
                            text = typed
                            query = typed
                            go(typed)
                        } else {
                            confirm()
                        }
                    }
                    .onExitCommand { escape() }
                    .onChange(of: text) { _, newText in
                        // NB: Not while an input method composes, as after a dead key: the text isn't the user's yet.
                        //     Text that arrives before the field has the keyboard, as from an assistive app, counts:
                        //     the rows follow whatever the field holds.
                        let setByApp = textSetByApp
                        textSetByApp = nil
                        Self.log("text changed: \(newText.count), set by the app \(setByApp?.count ?? -1), query \(query.count)")
                        guard newText != setByApp, !isComposing else { return }
                        // A hold is for a late answer to the same text; another text ends it, wherever the pointer is.
                        if newText != query {
                            heldRows = nil
                        }
                        query = newText
                        userChoseRow = false
                        chosenRow = nil
                        if siteChip == nil, !isInActions {
                            suggestions.textEdited(newText, cursorAtEnd: cursorIsAtEnd)
                        }
                    }
                // The Space the bar opens things in, as a tag at the field's end (LAD-67).
                if !window.isPrivate {
                    Text(verbatim: window.activeSpace.name)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(colorScheme == .dark ? AnyShapeStyle(.secondary) : AnyShapeStyle(Spinne.ink2))
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(colorScheme == .dark ? AnyShapeStyle(Color.white.opacity(0.15)) : AnyShapeStyle(Spinne.rule)))
                        .accessibilityLabel(Text(verbatim: "Space: \(window.activeSpace.name)"))
                        .accessibilityIdentifier("command-bar-space-tag")
                }
            }
            .padding(.horizontal, 18)
            .frame(height: 56)
            .contentShape(Rectangle())
            .onTapGesture { fieldIsFocused = true }
            .overlay(alignment: .bottom) {
                Rectangle().fill(colorScheme == .dark ? AnyShapeStyle(Color.white.opacity(0.08)) : AnyShapeStyle(Spinne.rule)).frame(height: 1).accessibilityHidden(true)
            }

            if !rows.isEmpty {
                ScrollViewReader { scroller in
                    ScrollView {
                        VStack(alignment: .leading, spacing: Self.rowSpacing) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                                // NB: Only over the lists the bar offers by itself. What answers typed text is one list,
                                //     best first, as in Zen and Arc: headings between its rows came back over and over
                                //     as pages and searches took turns.
                                if query.isEmpty || isInActions, index == 0 || rows[index - 1].section(isEmptyQuery: query.isEmpty) != row.section(isEmptyQuery: query.isEmpty) {
                                    Text(verbatim: row.section(isEmptyQuery: query.isEmpty))
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(colorScheme == .dark ? AnyShapeStyle(.secondary) : AnyShapeStyle(Spinne.ink3))
                                        .padding(.horizontal, 6)
                                        .padding(.top, index == 0 ? 6 : 8)
                                        .padding(.bottom, 2)
                                        .accessibilityAddTraits(.isHeader)
                                        .accessibilityIdentifier("command-bar-section")
                                }
                                rowView(row, isSelected: selected == index, isHovered: hoveredRowID == row.id) { perform(rows[index]) }
                                    .id(row.id)
                                    .onContinuousHover { phase in
                                        switch phase {
                                        case .active:
                                            // NB: Only a pointer that moved, in the window the user works in. Rows
                                            //     laid out anew under a pointer at rest report it as over them again.
                                            let location = NSEvent.mouseLocation
                                            if let resting = pointerRestingAt, resting == location { return }
                                            guard window.nsWindow?.isKeyWindow ?? false else { return }
                                            pointerRestingAt = location
                                            hoveredRowID = row.id
                                            // The rows hold still from here on, for this text (see rows).
                                            // NB: Not before the omnibox has answered the text: the rows on show are
                                            //     still those of the text before, and held under the new text they
                                            //     stayed for as long as the pointer was over the list.
                                            if !suggestions.isAwaitingRows, heldRows == nil || heldQuery != query {
                                                Self.log("rows held: \(rows.count), query \(query.count)")
                                                heldRows = rows
                                                heldQuery = query
                                            }
                                        case .ended:
                                            if hoveredRowID == row.id { hoveredRowID = nil }
                                        }
                                    }
                            }
                        }
                        .padding(.horizontal, Self.listInset)
                        .padding(.top, 2)
                        .padding(.bottom, Self.listInset)
                    }
                    .frame(maxHeight: CGFloat(Self.maximumRows) * (Self.rowHeight + Self.rowSpacing) + 4 * 30 + Self.listInset)
                    .fixedSize(horizontal: false, vertical: !isInActions)
                    .onChange(of: selected) { _, index in
                        if let index, index < rows.count {
                            scroller.scrollTo(rows[index].id)
                        }
                    }
                }
                .onHover { inside in
                    isPointerOverList = inside
                    // NB: The rows are held once the pointer moves over one, not as soon as it is over the list: a
                    //     pointer resting where the list comes up held the rows of that moment for as long as it
                    //     rested, and a bar that opened on its draft kept showing the rows of the empty field.
                    if !inside {
                        heldRows = nil
                    }
                }
            }

            // The foot: its own band, a little darker, with where Return goes on a pill at the right, as Ardia's Go pill.
            if let destination = goDestination(rows: rows, selected: selected) {
                HStack(spacing: 18) {
                    FootHint(key: "↩", label: destination, isDark: colorScheme == .dark)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(verbatim: "Return: \(destination)"))
                        .accessibilityIdentifier("command-bar-go-hint")
                    FootHint(key: "⌘↩", label: "In a new tab", isDark: colorScheme == .dark)
                    FootHint(key: "esc", label: "Close", isDark: colorScheme == .dark)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 18)
                .frame(height: 40)
                .background(colorScheme == .dark ? AnyShapeStyle(Color.white.opacity(0.04)) : AnyShapeStyle(Spinne.paper2))
                .overlay(alignment: .top) {
                    Rectangle().fill(colorScheme == .dark ? AnyShapeStyle(Color.white.opacity(0.08)) : AnyShapeStyle(Spinne.rule)).frame(height: 1)
                }
            }
        }
        .frame(width: width)
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .modifier(BarSurface(isPrivate: window.isPrivate, isDark: colorScheme == .dark, reduceTransparency: reduceTransparency,
            cornerRadius: Self.cornerRadius))
        .overlay {
            // A visible 1 pt ring, as Ardia's #454749 on its #2D2D2D, and the faintest light along the top; red while
            // Return had nowhere to go.
            let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
            ZStack {
                shape.strokeBorder(nowhereToGo ? Color.red.opacity(0.85) : (colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.10)),
                    lineWidth: nowhereToGo ? 1.5 : 1)
                if colorScheme == .dark, !nowhereToGo {
                    shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.07), .white.opacity(0)], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.06)),
                        lineWidth: 1)
                }
            }
            .allowsHitTesting(false)
        }
        .background(BarShadow(cornerRadius: Self.cornerRadius, isDark: colorScheme == .dark))
        .modifier(Shake(amount: CGFloat(shakes)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Command Bar")
        .accessibilityValue(nowhereToGo ? "nowhere-to-go" : "")
        .accessibilityIdentifier("command-bar")
        // VoiceOver's Escape, and an assistive app's cancel: what the Esc key does.
        .accessibilityAction(.escape) { escape() }
        .onAppear {
            suggestions.onShowText = { shown, selectionStart in
                // NB: Setting the text would end a composition the user is in the middle of.
                guard !isComposing, siteChip == nil, !isInActions else {
                    AddressSuggestions.log("bar ignores the omnibox's text: composing \(isComposing), site \(siteChip != nil), actions \(isInActions)")
                    return
                }
                guard let editor = window.nsWindow?.firstResponder as? NSTextView, fieldIsFocused else {
                    AddressSuggestions.log("bar sets its text: editor \(window.nsWindow?.firstResponder is NSTextView), focused \(fieldIsFocused)")
                    setText(shown)
                    return
                }
                // NB: What the editor then tells the binding is the app's, not the user's. Only when the text did change:
                //     a completion that is what was typed changes nothing, the binding is told nothing, and the mark
                //     would stay for the next edit that comes to the same text.
                let before = editor.string
                if let shownText = AddressSuggestions.show(shown, selectionStart: selectionStart, in: editor), shownText != before {
                    textSetByApp = shownText
                }
            }
            suggestions.onCommit = { committed, url in
                go(url?.absoluteString ?? committed, url: url)
            }
            suggestions.keyInterceptor = { event in handleKey(event) }
            start()
        }
        .onChange(of: window.commandBarRequests) { _, _ in start() }
        // A click outside closes the bar at once, from Actions or a site too, and keeps what was typed for the next ⌘T,
        // as Escape does.
        .onChange(of: window.commandBarClicksOutside) { _, _ in
            saveDraft()
            window.closeCommandBar()
        }
        .onChange(of: fieldIsFocused) { _, focused in
            window.addressIsFocused = focused
            if focused {
                hasHadFocus = true
                suggestions.beginEditing(text, isPrivate: window.isPrivate, window: window.nsWindow)
                // NB: This can run after focusField has asked for the rows of the text the bar opened on, as its draft:
                //     SwiftUI tells of the focus when it likes. Beginning drops that ask, and the bar then showed the
                //     matching tabs alone, about one opening in two. So the rows are asked for again here; when this
                //     runs first, focusField's ask is the second one.
                if !query.isEmpty, siteChip == nil, !isInActions {
                    suggestions.textEdited(query, cursorAtEnd: true)
                }
                DispatchQueue.main.async { followEditor() }
            } else if hasHadFocus {
                stopFollowingEditor()
                // The user went elsewhere, as by clicking the page: the bar closes, and does nothing. A new tab is
                // still composed if the keyboard went to the sidebar's address field, which takes it from here.
                suggestions.endEditing()
                saveDraft()
                let keepsComposing = window.nsWindow?.firstResponder is NSTextView
                window.closeCommandBar(focusingPage: false, keepsComposing: keepsComposing)
            }
        }
        .onDisappear {
            stopFollowingEditor()
            stopKeepingEarlyKeys()
            suggestions.keyInterceptor = nil
            suggestions.endEditing()
        }
    }

    private var placeholder: String {
        if let siteChip { return "Search \(siteChip.name)" }
        if isInActions { return "Find an action" }
        return "Search or enter address"
    }

    // MARK: Opening

    // The bar starts over: the tab's address to type over, or for a new tab nothing, or what was typed in the last
    // 45 seconds and left, all selected.
    private func start() {
        chosenRow = nil
        userChoseRow = false
        opensInNewTab = false
        opensInSplit = false
        isInActions = false
        siteChip = nil
        nowhereToGo = false
        heldRows = nil
        hoveredRowID = nil
        pointerRestingAt = NSEvent.mouseLocation
        var initial = opensForNewTab ? "" : editableURL
        if opensForNewTab, let draft = window.commandBarDraft, Date().timeIntervalSince(draft.savedAt) < Self.draftLifetime {
            initial = draft.text
        }
        window.commandBarDraft = nil
        Self.log("start: for a new tab \(opensForNewTab), text \(text.count), begins with \(initial.count)")
        query = opensForNewTab ? initial : ""
        setText(initial)
        let startedAt = Date()
        frequentSites = window.isPrivate ? [] : LBCommandBarData.frequentSites(Self.maximumFrequentSites + 8)
        Self.log("start: \(frequentSites.count) frequent sites in \(Int(Date().timeIntervalSince(startedAt) * 1000)) ms: \(frequentSites.map { URL(string: $0.url)?.path() ?? "?" }.joined(separator: ", "))")
        keepEarlyKeys()
        focusField(startedAt: startedAt, attempt: 0)
    }

    // NB: The page view has the keyboard, and keeps it from SwiftUI's focus unless AppKit lets go of it first. Focus
    //     set before the field is in the window does nothing, so it is set again until the field has the keyboard.
    // NB: An assistive app or Dictation can set the text of the field while it has the keyboard, which the field editor
    //     takes without telling the field, so the binding, and the rows with it, would stay as they were. Any change to
    //     the editor's text that the binding missed is passed on to it, after the field's own has been.
    private func followEditor() {
        stopFollowingEditor()
        guard let editor = window.nsWindow?.firstResponder as? NSTextView, let storage = editor.textStorage else { return }
        editorObserver = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification, object: storage, queue: .main) { _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard fieldIsFocused, !isComposing, !editor.hasMarkedText(), window.nsWindow?.firstResponder === editor else { return }
                    let shown = editor.string
                    guard shown != text, shown != textSetByApp else { return }
                    Self.log("field's text set without typing")
                    text = shown
                }
            }
        }
    }

    // The field's own text, if it differs from what the bar has, as when an assistive app set it.
    private func textTheBarMissed() -> String? {
        guard siteChip == nil, !isInActions, !isComposing, let editor = window.nsWindow?.firstResponder as? NSTextView, !editor.hasMarkedText() else { return nil }
        let shown = editor.string
        guard shown != text, shown != textSetByApp, !shown.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return shown
    }

    private func stopFollowingEditor() {
        if let editorObserver {
            NotificationCenter.default.removeObserver(editorObserver)
        }
        editorObserver = nil
    }

    private func focusField(startedAt: Date, attempt: Int) {
        let requests = window.commandBarRequests
        DispatchQueue.main.async {
            if window.nsWindow?.firstResponder is LBPageView {
                window.nsWindow?.makeFirstResponder(nil)
            }
            fieldIsFocused = true
            if hasHadFocus, attempt == 0 {
                suggestions.beginEditing(text, isPrivate: window.isPrivate, window: window.nsWindow)
            }
            DispatchQueue.main.async {
                guard requests == window.commandBarRequests else { return }
                if !(window.nsWindow?.firstResponder is NSTextView), attempt < 20 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
                        guard requests == window.commandBarRequests else { return }
                        focusField(startedAt: startedAt, attempt: attempt + 1)
                    }
                    return
                }
                Self.log("start: field has the keyboard \(window.nsWindow?.firstResponder is NSTextView) after \(Int(Date().timeIntervalSince(startedAt) * 1000)) ms, \(attempt + 1) tries")
                let editor = window.nsWindow?.firstResponder as? NSTextView
                editor?.selectAll(nil)
                if !query.isEmpty {
                    suggestions.textEdited(query, cursorAtEnd: true)
                }
                // What was typed while the field was getting the keyboard goes in as typed, over the selection.
                let typed = earlyKeys
                stopKeepingEarlyKeys()
                if let editor, !typed.isEmpty {
                    editor.insertText(typed, replacementRange: editor.selectedRange())
                }
            }
        }
    }

    private func keepEarlyKeys() {
        stopKeepingEarlyKeys()
        earlyKeys = ""
        earlyKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.window === window.nsWindow, !(event.window?.firstResponder is NSTextView),
                event.modifierFlags.intersection([.command, .control]).isEmpty,
                let characters = event.characters, !characters.isEmpty,
                characters.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && !(0xF700...0xF8FF).contains($0.value) })
            else { return event }
            earlyKeys += characters
            return nil
        }
    }

    private func stopKeepingEarlyKeys() {
        if let earlyKeyMonitor {
            NSEvent.removeMonitor(earlyKeyMonitor)
        }
        earlyKeyMonitor = nil
    }

    private func setText(_ newText: String) {
        // NB: Text the field already holds makes no change to wait for.
        textSetByApp = newText == text ? nil : newText
        text = newText
    }

    // An address as two rows for one page would have it: without the part after #, and without a slash at its end.
    private static func addressForComparing(_ address: String) -> String {
        var address = address.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? address
        while address.hasSuffix("/") {
            address.removeLast()
        }
        return address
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

    // What the user typed and left is kept for the next ⌘T, for a while.
    private func saveDraft() {
        let typed = query.trimmingCharacters(in: .whitespaces)
        if opensForNewTab, siteChip == nil, !isInActions, !typed.isEmpty {
            window.commandBarDraft = (query, Date())
        }
    }

    // MARK: Rows

    // The rows shown: held as they were while the pointer is over them and the typed text is the same.
    private var rows: [BarRow] {
        if isPointerOverList, let heldRows, heldQuery == query {
            return heldRows
        }
        return computedRows
    }

    private var computedRows: [BarRow] {
        if isInActions { return actionRows }
        if siteChip != nil { return [] }
        let typed = query.trimmingCharacters(in: .whitespaces)
        return typed.isEmpty ? emptyRows : rankedRows(for: typed)
    }

    // The windows whose tabs the bar finds: a private window's bar only private ones, and a normal one's only normal.
    private var windowsToSearch: [WindowModel] {
        [window] + BrowserController.shared.allWindows.filter { $0 !== window && $0.isPrivate == window.isPrivate && !$0.isPopup }
    }

    private var frontTabID: UInt64? { window.selectedTabID }

    // Whether an open tab is offered to switch to. A bar opened for a new tab in a container (LAD-27) offers only that
    // container's: the user asked for the page there, and the same address open elsewhere is another account's.
    private func offersSwitching(to tab: TabModel) -> Bool {
        guard opensForNewTab, let container = window.composingContainer else { return true }
        return tab.containerID == container.id
    }

    // Before anything is typed: the tabs shown last, the newest first and not the tab in front, then the sites visited
    // most that aren't open. No headers, as in Ardia's and Yab's bars.
    private var emptyRows: [BarRow] {
        var tabs: [(TabModel, WindowModel)] = []
        for candidate in windowsToSearch {
            for tab in candidate.tabs where !(candidate === window && tab.id == frontTabID) && offersSwitching(to: tab) {
                tabs.append((tab, candidate))
            }
        }
        tabs.sort { $0.0.lastShownAt > $1.0.lastShownAt }
        var rows = tabs.prefix(Self.maximumRecentTabs).map { BarRow(tab: $0.0, in: $0.1) }
        let openURLs = Set(windowsToSearch.flatMap(\.tabs).filter(offersSwitching(to:)).compactMap { $0.url?.absoluteString })
        for site in frequentSites where !openURLs.contains(site.url) && rows.count < Self.maximumRecentTabs + Self.maximumFrequentSites {
            if rows.filter({ if case .frequent = $0.kind { true } else { false } }).count == Self.maximumFrequentSites { break }
            rows.append(BarRow(id: "frequent:\(site.url)", kind: .frequent(site)))
        }
        return rows
    }

    private func tabScore(_ tab: TabModel, _ typed: String) -> Double? {
        // NB: The typed words may be found across the title and the address together, as "page a.html" for Page A at
        //     /a.html; such a match counts as one inside the words.
        let url = tab.url?.absoluteString ?? ""
        let quality = [CommandBarRanking.quality(of: typed, in: tab.title),
            CommandBarRanking.quality(of: typed, in: tab.siteForDisplay),
            CommandBarRanking.quality(of: typed, in: url).map { min($0, CommandBarRanking.contained) },
            CommandBarRanking.quality(of: typed, in: "\(tab.title) \(url)").map { min($0, CommandBarRanking.contained) }]
            .compactMap { $0 }.max()
        guard let quality else { return nil }
        // Tabs shown long ago a little lower: never enough to pass a better kind of match.
        let hours = min(Date().timeIntervalSince(tab.lastShownAt) / 3600, 48)
        return quality - 0.1 * hours / 48
    }

    private func commandScore(_ command: BrowserCommand, _ typed: String) -> Double? {
        let byTitle = CommandBarRanking.quality(of: typed, in: command.title(window))
        let byKeyword = command.keywords.compactMap { CommandBarRanking.quality(of: typed, in: $0) }.max()
            .map { min($0, CommandBarRanking.contained) }
        guard let quality = [byTitle, byKeyword].compactMap({ $0 }).max() else { return nil }
        return quality + CommandLearning.shared.bonus(for: command.id)
    }

    // One list, at most 8 rows: a site to search first, as a hint; then the command named exactly or the page the
    // omnibox completed; a tab with every typed word; the search; the commands; and the rest of the tabs and pages.
    private func rankedRows(for typed: String) -> [BarRow] {
        var rows: [BarRow] = []
        if let site = SiteSearch.matching(typed) {
            rows.append(BarRow(id: "site:\(site.name)", kind: .siteSearch(site)))
        }

        var commands: [(BrowserCommand, Double)] = []
        if typed.count >= 2 {
            commands = commandCandidates.compactMap { command in commandScore(command, typed).map { (command, $0) } }
                .sorted { $0.1 > $1.1 }
        }
        var tabs: [(BarRow, Double)] = []
        for candidate in windowsToSearch {
            for tab in candidate.tabs where (opensForNewTab || !(candidate === window && tab.id == frontTabID)) && offersSwitching(to: tab) {
                if let score = tabScore(tab, typed) {
                    tabs.append((BarRow(tab: tab, in: candidate), score))
                }
            }
        }
        tabs.sort { $0.1 > $1.1 }
        tabs = Array(tabs.prefix(Self.maximumTabRows))

        // A private window's bar never shows the history.
        var omnibox = suggestions.isVisible
            ? suggestions.rows.enumerated().filter { !(window.isPrivate && $0.element.kind == .history) }
                .map { BarRow(id: "omnibox:\($0.offset):\($0.element.text)", kind: .suggestion($0.offset, $0.element)) }
            : []

        // A page that is listed as an open tab doesn't show again as a page from the history or the bookmarks. The row
        // the omnibox completed stays, as Return goes to it.
        let listedTabAddresses = Set(tabs.compactMap { row -> String? in
            guard case .tab(let tab, _) = row.0.kind else { return nil }
            return tab.url.map { Self.addressForComparing($0.absoluteString) }
        })
        omnibox.removeAll { row in
            guard let suggestion = row.suggestion, suggestion.kind == .history || suggestion.kind == .bookmark,
                row.omniboxIndex != suggestions.selectedRow
            else { return false }
            return listedTabAddresses.contains(Self.addressForComparing(suggestion.text))
        }

        if let exact = commands.first, exact.1 >= CommandBarRanking.exact {
            rows.append(BarRow(command: exact.0))
            commands.removeFirst()
        } else if let completed = suggestions.selectedRow, let index = omnibox.firstIndex(where: { $0.omniboxIndex == completed }),
            let kind = omnibox[index].suggestion?.kind, kind != .search, kind != .chooseSearchEngine {
            rows.append(omnibox.remove(at: index))
        }
        // With no search engine, the row that offers to choose one comes last, and is never chosen for the user.
        var chooseEngine: [BarRow] = []
        if let index = omnibox.firstIndex(where: { $0.suggestion?.kind == .chooseSearchEngine }) {
            chooseEngine.append(omnibox.remove(at: index))
        }
        // NB: A tab that holds every typed word, anywhere in its title and address, comes before the search, as the
        //     user is more likely after the tab than a search for its name and address ("page a.html" for Page A at
        //     /a.html). Only one matched despite a typo goes after it.
        if let best = tabs.first, best.1 >= CommandBarRanking.contained - 0.1 {
            rows.append(best.0)
            tabs.removeFirst()
        }
        // NB: The row for the text as typed, its address or its search, rather than whichever search row comes first,
        //     which may be one the search engine suggested.
        if let typed = omnibox.firstIndex(where: { $0.suggestion?.isVerbatim == true }) ?? omnibox.firstIndex(where: { $0.suggestion?.kind == .search }) {
            rows.append(omnibox.remove(at: typed))
        }
        rows += commands.prefix(Self.maximumCommandRows).map { BarRow(command: $0.0) }
        rows += tabs.map(\.0)
        // The pages from the history and bookmarks together, before the searches the search engine suggests, rather
        // than taking turns with them. A few, so that some searches always show.
        let pages = omnibox.filter { $0.suggestion?.kind != .search }
        let searches = omnibox.filter { $0.suggestion?.kind == .search }
        rows += pages.prefix(Self.maximumPageRows)
        rows += searches
        rows += pages.dropFirst(Self.maximumPageRows)
        return Array(rows.prefix(Self.maximumRows - chooseEngine.count)) + chooseEngine
    }

    // An address as a row's second line shows it: without the scheme, "www." and a lone trailing slash.
    static func addressForDisplay(_ text: String) -> String {
        var shown = text
        for prefix in ["https://", "http://"] where shown.lowercased().hasPrefix(prefix) {
            shown = String(shown.dropFirst(prefix.count))
            if shown.lowercased().hasPrefix("www.") {
                shown = String(shown.dropFirst(4))
            }
            if shown.hasSuffix("/"), shown.dropLast().firstIndex(of: "/") == nil {
                shown = String(shown.dropLast())
            }
            return shown
        }
        return text
    }

    // Every command that can be done now, after Tab on the empty field: those that match what is typed then, best first.
    private var actionRows: [BarRow] {
        let typed = query.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty else {
            return commandCandidates.map { BarRow(command: $0) }
        }
        return commandCandidates.compactMap { command in commandScore(command, typed).map { (command, $0) } }
            .sorted { $0.1 > $1.1 }
            .map { BarRow(command: $0.0) }
    }

    // The commands that can be done now: the menu bar's, and going to or moving the tab to each other Space.
    private var commandCandidates: [BrowserCommand] {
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
        return commands.filter { $0.isAvailable(window) && $0.isOfferedInBar() }
    }

    // The row Return does: the one the user chose, or else the first that goes somewhere, once something is typed.
    private func selectedRow(in rows: [BarRow]) -> Int? {
        if userChoseRow {
            return chosenRow.flatMap { $0 < rows.count ? $0 : nil }
        }
        let typed = query.trimmingCharacters(in: .whitespaces)
        guard isInActions || !typed.isEmpty else { return nil }
        return rows.firstIndex { !$0.isHint }
    }

    // MARK: Doing

    private func perform(_ row: BarRow) {
        Self.log("perform \(row.kindName)")
        switch row.kind {
        case .tab(let tab, let tabWindow):
            window.commandBarDraft = nil
            window.closeCommandBar(focusingPage: false)
            tabWindow.select(tab)
            if tabWindow !== window {
                tabWindow.nsWindow?.makeKeyAndOrderFront(nil)
            }
            tabWindow.focusPage()
        case .command(let command):
            let shown = rows.compactMap { row -> String? in if case .command(let c) = row.kind { c.id } else { nil } }
            CommandLearning.shared.picked(command.id, passingOver: isInActions ? [] : shown)
            window.closeCommandBar()
            let openWindow = openWindow
            command.perform(CommandContext(window: window, openWindow: { openWindow(id: $0) }))
        case .suggestion(let index, let suggestion):
            // NB: Rows held still under the pointer may no longer be the omnibox's, which then can't be asked for them.
            if index < suggestions.rows.count, suggestions.rows[index] === suggestion {
                if index == suggestions.selectedRow {
                    suggestions.returnPressed()
                } else {
                    suggestions.choose(row: index)
                }
            } else {
                go(suggestion.text)
            }
        case .siteSearch(let site):
            enterSiteChip(site)
        case .frequent(let site):
            go(site.url, url: URL(string: site.url))
        }
    }

    private func enterSiteChip(_ site: SiteSearch) {
        siteChip = site
        query = ""
        userChoseRow = false
        chosenRow = nil
        setText("")
    }

    private func confirm() {
        Self.log("confirm: \(rows.count) rows, chosen \(selectedRow(in: rows).map(String.init) ?? "none"), field \(text.isEmpty ? "empty" : "not empty")")
        if let siteChip {
            let typed = query.trimmingCharacters(in: .whitespaces)
            guard !typed.isEmpty, let url = siteChip.url(for: typed) else { return refuse() }
            go(url.absoluteString, url: url)
            return
        }
        let rows = self.rows
        // NB: Return never takes a suggestion of the search engine the user didn't choose: one that arrived as they
        //     typed could be first, before the rows for the text they ended with.
        if let index = selectedRow(in: rows), !userChoseRow, case .suggestion(_, let suggestion) = rows[index].kind,
            suggestion.kind == .search, !suggestion.isVerbatim, siteChip == nil, !isInActions {
            Self.log("confirm: the first row is the search engine's suggestion, so the text goes as typed")
            go(text)
            return
        }
        if let index = selectedRow(in: rows) {
            perform(rows[index])
        } else if isInActions || text.trimmingCharacters(in: .whitespaces).isEmpty {
            refuse()
        } else if suggestions.isAvailable {
            suggestions.returnPressed()
        } else {
            go(text)
        }
    }

    // ⇧⌘Return searches for what was typed, even when it looks like an address.
    private func search() {
        let typed = (siteChip == nil ? text : query).trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty else { return refuse() }
        let url = siteChip.flatMap { $0.url(for: typed) } ?? LBCommandBarData.searchURL(forQuery: typed)
        guard let url else { return refuse() }
        go(url.absoluteString, url: url)
    }

    private func go(_ input: String, url: URL? = nil) {
        let newTab = opensForNewTab || opensInNewTab || window.selectedTab == nil
        let split = opensInSplit
        opensInNewTab = false
        opensInSplit = false
        window.commandBarDraft = nil
        if split, let url, window.selectedTab != nil, let tab = window.openNewTab(url: url, activate: false, inContainer: window.composingContainerID) {
            window.closeCommandBar()
            window.openInSplitView(tab)
            return
        }
        if newTab {
            if window.openNewTab(userInput: input) {
                window.closeCommandBar()
            }
        } else if let tab = window.selectedTab, tab.load(userInput: input) {
            window.closeCommandBar()
        }
    }

    // For the tester's checks: -LadybirdLogCommandBar YES says on stderr what Return and a pick did.
    static func log(_ message: @autoclosure () -> String) {
        if UserDefaults.standard.bool(forKey: "LadybirdLogCommandBar") {
            FileHandle.standardError.write(Data("CommandBar: \(message())\n".utf8))
        }
    }

    // Return had nowhere to go: the box shakes, and a red ring stays until the next key.
    private func refuse() {
        Self.log("refused")
        nowhereToGo = true
        if reduceMotion {
            return
        }
        withAnimation(.linear(duration: 0.36)) {
            shakes += 1
        }
    }

    // Escape backs out one step: from the Actions list, from the site's chip, from a row the user chose; then it
    // closes the bar, keeping what was typed for the next ⌘T.
    private func escape() {
        if isInActions {
            isInActions = false
            query = ""
            setText("")
        } else if siteChip != nil {
            siteChip = nil
            query = ""
            setText("")
        } else if userChoseRow {
            userChoseRow = false
            chosenRow = nil
        } else {
            saveDraft()
            window.closeCommandBar()
        }
    }

    // The keys the bar takes before the omnibox. Nil leaves a key to the omnibox.
    private func handleKey(_ event: NSEvent) -> Bool? {
        if nowhereToGo {
            Self.log("refusal ended by a key")
        }
        nowhereToGo = false
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let rows = self.rows
        let selected = selectedRow(in: rows)
        switch event.keyCode {
        case 125 where modifiers.isEmpty: // ↓
            guard !rows.isEmpty else { return true }
            chosenRow = selected.map { min($0 + 1, rows.count - 1) } ?? 0
            userChoseRow = true
            return true
        case 126 where modifiers.isEmpty: // ↑
            guard !rows.isEmpty else { return true }
            chosenRow = selected.map { max($0 - 1, 0) } ?? 0
            userChoseRow = true
            return true
        case 36, 76: // Return and Enter
            switch modifiers {
            case []: break
            case .command: opensInNewTab = true
            case .option: opensInSplit = true
            case [.command, .shift]:
                search()
                return true
            default: return nil
            }
            confirm()
            return true
        case 48 where modifiers.isEmpty: // Tab
            if !isInActions, siteChip == nil, text.isEmpty {
                isInActions = true
                query = ""
                userChoseRow = false
                chosenRow = nil
            } else if !isInActions, siteChip == nil, let first = rows.first, case .siteSearch(let site) = first.kind {
                enterSiteChip(site)
            } else if isInActions || siteChip != nil || !suggestions.acceptCompletion() {
                if !rows.isEmpty {
                    chosenRow = selected.map { ($0 + 1) % rows.count } ?? 0
                    userChoseRow = true
                }
            }
            return true
        case 51 where modifiers == .shift: // ⇧⌫ takes the page chosen out of the history.
            guard let selected, case .suggestion(_, let suggestion) = rows[selected].kind, suggestion.kind == .history else { return nil }
            LBCommandBarData.removeHistoryEntry(forURL: suggestion.text)
            heldRows = nil
            suggestions.textEdited(query, cursorAtEnd: true)
            return true
        case 51 where modifiers.isEmpty: // ⌫ on the empty field leaves the Actions list or the site.
            guard text.isEmpty, isInActions || siteChip != nil else { return nil }
            isInActions = false
            siteChip = nil
            return true
        case 53: // Escape
            escape()
            return true
        default:
            return nil
        }
    }

    // Where Return goes, as the foot of the bar names it.
    private func goDestination(rows: [BarRow], selected: Int?) -> String? {
        if let siteChip {
            return query.trimmingCharacters(in: .whitespaces).isEmpty ? nil : "Search \(siteChip.name)"
        }
        if let selected, selected < rows.count {
            switch rows[selected].kind {
            case .tab: return "Switch to Tab"
            case .command: return "Run"
            case .suggestion(_, let suggestion):
                return suggestion.kind == .search ? (LBCommandBarData.searchEngineName() ?? "Search") : "Open"
            case .siteSearch(let site): return "Search \(site.name)"
            case .frequent: return "Open"
            }
        }
        return isInActions || text.trimmingCharacters(in: .whitespaces).isEmpty ? nil : "Go"
    }

    // MARK: Drawing

    // The chosen row: a soft grey of the Space's hue, lighter than the body in dark (as Ardia's #565473), with white
    // text; a pale one in light, with dark text.
    private var selectionColor: Color {
        Self.selectionColor(theme: window.shownTheme, isDark: colorScheme == .dark)
    }

    static func selectionColor(theme: SpaceTheme, isDark: Bool) -> Color {
        let space = theme.shownColors(dark: isDark)[1]
        let hue = NSColor(srgbRed: space.red, green: space.green, blue: space.blue, alpha: 1).hueComponent
        return color(hue: hue, saturation: isDark ? 0.18 : 0.2, lightness: isDark ? 0.39 : 0.88)
    }

    // HSL, as the design numbers are given.
    private static func color(hue: CGFloat, saturation: CGFloat, lightness: CGFloat) -> Color {
        let chroma = (1 - abs(2 * lightness - 1)) * saturation
        let sector = hue * 6
        let x = chroma * (1 - abs(sector.truncatingRemainder(dividingBy: 2) - 1))
        let (r, g, b): (CGFloat, CGFloat, CGFloat) = switch Int(sector) % 6 {
        case 0: (chroma, x, 0)
        case 1: (x, chroma, 0)
        case 2: (0, chroma, x)
        case 3: (0, x, chroma)
        case 4: (x, 0, chroma)
        default: (chroma, 0, x)
        }
        let m = lightness - chroma / 2
        return Color(.sRGB, red: r + m, green: g + m, blue: b + m)
    }

    @ViewBuilder
    private func rowView(_ row: BarRow, isSelected: Bool, isHovered: Bool, action: @escaping () -> Void) -> some View {
        rowContent(row, isSelected: isSelected, action: action)
            .background(isHovered && !isSelected ? Color.primary.opacity(0.04) : .clear,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func rowIcon(_ row: BarRow) -> Image {
        switch row.kind {
        case .tab(let tab, _): tab.favicon.map(Image.init(nsImage:)) ?? Image(systemName: "square.on.square")
        case .command: Image(systemName: "command")
        case .suggestion(_, let suggestion):
            suggestion.faviconPNG.flatMap(NSImage.init(data:)).map(Image.init(nsImage:)) ?? Image(systemName: Self.symbol(for: suggestion.kind))
        case .siteSearch: Image(systemName: "magnifyingglass")
        case .frequent(let site): site.faviconPNG.flatMap(NSImage.init(data:)).map(Image.init(nsImage:)) ?? Image(systemName: "clock")
        }
    }

    @ViewBuilder
    private func rowContent(_ row: BarRow, isSelected: Bool, action: @escaping () -> Void) -> some View {
        switch row.kind {
        case .tab(let tab, let tabWindow):
            BarRowView(icon: rowIcon(row),
                title: tab.title.isEmpty ? tab.siteForDisplay : tab.title,
                detail: tabWindow === window ? tab.siteForDisplay : "\(tab.siteForDisplay) · other window",
                hint: "Switch to Tab", keys: [], kind: row.kindName, isSelected: isSelected, selectionColor: selectionColor, isDark: colorScheme == .dark, action: action)
        case .command(let command):
            BarRowView(icon: rowIcon(row), title: command.title(window), detail: nil, hint: nil,
                keys: KeyPlate.keys(of: command.shortcutText), kind: row.kindName, isSelected: isSelected,
                selectionColor: selectionColor, isDark: colorScheme == .dark, action: action)
        case .suggestion(_, let suggestion):
            BarRowView(icon: rowIcon(row),
                title: suggestion.title ?? suggestion.text,
                // NB: A bookmark shows its address, as a page from the history does, not the folders it is filed in:
                //     the address is often what the typed words matched.
                detail: suggestion.title == nil ? nil : Self.addressForDisplay(suggestion.kind == .bookmark ? suggestion.text : (suggestion.subtitle ?? suggestion.text)),
                hint: suggestion.kind == .search ? LBCommandBarData.searchEngineName() : nil, keys: [], kind: row.kindName,
                isSelected: isSelected, selectionColor: selectionColor, isDark: colorScheme == .dark, action: action)
        case .siteSearch(let site):
            BarRowView(icon: rowIcon(row), title: "Search \(site.name)", detail: site.host, hint: nil,
                keys: ["⇥"], kind: row.kindName, isSelected: isSelected, selectionColor: selectionColor, isDark: colorScheme == .dark, action: action)
        case .frequent(let site):
            BarRowView(icon: rowIcon(row),
                title: site.title ?? URL(string: site.url)?.host() ?? site.url, detail: URL(string: site.url)?.host(), hint: nil,
                keys: [], kind: row.kindName, isSelected: isSelected, selectionColor: selectionColor, isDark: colorScheme == .dark, action: action)
        }
    }

    private static func symbol(for kind: LBSuggestionKind) -> String {
        switch kind {
        case .history: "clock"
        case .bookmark: "star"
        case .search: "magnifyingglass"
        case .chooseSearchEngine: "gearshape"
        default: "globe"
        }
    }
}

// One row of the bar: an open tab, a command, a page or search the omnibox suggests, a site to search, or a site
// visited often.
private struct BarRow: Identifiable {
    enum Kind {
        case tab(TabModel, WindowModel)
        case command(BrowserCommand)
        case suggestion(Int, LBSuggestion)
        case siteSearch(SiteSearch)
        case frequent(LBHistorySite)
    }

    let id: String
    let kind: Kind

    init(id: String, kind: Kind) {
        self.id = id
        self.kind = kind
    }

    init(tab: TabModel, in window: WindowModel) {
        self.init(id: "tab:\(tab.id)", kind: .tab(tab, window))
    }

    init(command: BrowserCommand) {
        self.init(id: "command:\(command.id)", kind: .command(command))
    }

    // The heading the row falls under, which shows where the kind of row changes (LAD-67).
    func section(isEmptyQuery: Bool) -> String {
        switch kind {
        case .tab: isEmptyQuery ? "Recent tabs" : "Open tabs"
        case .command: "Commands"
        case .siteSearch: "Search"
        case .frequent: "Visited often"
        case .suggestion(_, let suggestion):
            switch suggestion.kind {
            case .search, .chooseSearchEngine: "Search"
            case .history, .bookmark: "Bookmarks and history"
            default: "Go to"
            }
        }
    }

    // A row that only offers something, which Return doesn't do until the user chooses it.
    var isHint: Bool {
        switch kind {
        case .siteSearch: true
        case .suggestion(_, let suggestion): suggestion.kind == .chooseSearchEngine
        default: false
        }
    }

    var omniboxIndex: Int? {
        if case .suggestion(let index, _) = kind { index } else { nil }
    }

    var suggestion: LBSuggestion? {
        if case .suggestion(_, let suggestion) = kind { suggestion } else { nil }
    }

    // The row's kind, as assistive apps and the tester's checks read it.
    var kindName: String {
        switch kind {
        case .tab: "tab"
        case .command: "command"
        case .siteSearch: "site-search"
        case .frequent: "history"
        case .suggestion(_, let suggestion):
            switch suggestion.kind {
            case .history: "history"
            case .bookmark: "bookmark"
            case .search: "search"
            case .chooseSearchEngine: "choose-search-engine"
            default: "address"
            }
        }
    }
}

// Every row looks the same, as in Ardia's bar: 36 tall, a 16 pt icon, the title, the detail muted after it, and a hint
// or keys on the right. The selected row is the Space's colour, with white text.
private struct BarRowView: View {
    let icon: Image
    let title: String
    let detail: String?
    let hint: String?
    let keys: [String]
    let kind: String
    let isSelected: Bool
    let selectionColor: Color
    let isDark: Bool
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            // The icon in a soft square (LAD-67).
            icon
                .resizable()
                .scaledToFit()
                .frame(width: 16, height: 16)
                .foregroundStyle(titleColor.opacity(0.75))
                .frame(width: 28, height: 28)
                .background(isDark ? AnyShapeStyle(Color.white.opacity(0.06)) : AnyShapeStyle(Spinne.paper2), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(titleColor)
                    .lineLimit(1)
                if let detail, !detail.isEmpty, detail != title {
                    Text(verbatim: detail)
                        .font(.system(size: 12))
                        .foregroundStyle(detailColor)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let hint {
                Text(verbatim: hint)
                    .font(.system(size: 12))
                    .foregroundStyle(detailColor)
            }
            if !keys.isEmpty {
                HStack(spacing: 3) {
                    ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                        KeyPlate(key: key, onSelection: false)
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 44)
        // NB: No animation: the chosen row changes at once.
        .background(isSelected ? (isDark ? AnyShapeStyle(Color.white.opacity(0.12)) : AnyShapeStyle(Spinne.tint)) : AnyShapeStyle(Color.clear), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .transaction { $0.animation = nil }
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityHint(Text(verbatim: [kindDescription, detail, keys.isEmpty ? nil : keys.joined(), isSelected ? "selected" : nil]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")))
        .accessibilityValue(kind)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, action)
        .accessibilityIdentifier("command-bar-row")
    }

    private var detailColor: AnyShapeStyle { isDark ? AnyShapeStyle(Color.white.opacity(0.55)) : AnyShapeStyle(Spinne.ink2) }

    // White in dark, as Ardia's titles; near black in light, the chosen row too.
    private var titleColor: AnyShapeStyle { isDark ? AnyShapeStyle(Color.white) : AnyShapeStyle(Spinne.ink) }

    private var kindDescription: String {
        switch kind {
        case "tab": "Switch to tab"
        case "command": "Command"
        case "site-search": "Search the site"
        case "search": "Search"
        default: "Page"
        }
    }
}

// A key on a little plate, as a shortcut's.
private struct KeyPlate: View {
    let key: String
    var onSelection = false

    var body: some View {
        Text(verbatim: key)
            .font(.system(size: 11, weight: .medium))
            .frame(minWidth: 18, minHeight: 18)
            .padding(.horizontal, key.count > 1 ? 4 : 0)
            .background(onSelection ? Color.white.opacity(0.18) : Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(onSelection ? Color.white.opacity(0.3) : Color.primary.opacity(0.12), lineWidth: 0.5))
            .foregroundStyle(onSelection ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
    }

    // A shortcut's keys, as "⇧⌘T" becomes ⇧, ⌘ and T.
    static func keys(of shortcut: String?) -> [String] {
        guard let shortcut else { return [] }
        var keys: [String] = []
        var rest = Substring(shortcut)
        while let first = rest.first, "⌃⌥⇧⌘".contains(first) {
            keys.append(String(first))
            rest = rest.dropFirst()
        }
        if !rest.isEmpty {
            keys.append(String(rest))
        }
        return keys
    }
}

// A key and what it does, in the bar's foot (LAD-67).
private struct FootHint: View {
    let key: String
    let label: String
    let isDark: Bool

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: key)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isDark ? AnyShapeStyle(Color.white) : AnyShapeStyle(Spinne.ink))
                .padding(.horizontal, 5)
                .frame(minWidth: 20, minHeight: 20)
                .background(isDark ? Color.white.opacity(0.1) : Color.white, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(isDark ? AnyShapeStyle(Color.white.opacity(0.15)) : AnyShapeStyle(Spinne.rule)))
            Text(verbatim: label)
                .font(.system(size: 12))
                .foregroundStyle(isDark ? AnyShapeStyle(Color.white.opacity(0.7)) : AnyShapeStyle(Spinne.ink2))
                .lineLimit(1)
        }
    }
}

// The pill before the field: "Actions", or the site to search.
private struct Pill: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(Color.accentColor.opacity(0.18), in: Capsule())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: text))
    }
}

// The bar shakes sideways once when Return has nowhere to go, as Search's and Yab's do.
private struct Shake: GeometryEffect {
    var amount: CGFloat

    var animatableData: CGFloat {
        get { amount }
        set { amount = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 7 * sin(amount * .pi * 6), y: 0))
    }
}

// The bar's surface: a neutral grey, as all four reference bars are. On macOS 26 it is Liquid Glass tinted so heavily
// with it that only a hint of the page shows, as Ardia's; elsewhere, and with Reduce Transparency, it is solid. A
// private window's has a faint purple in it.
private struct BarSurface: ViewModifier {
    let isPrivate: Bool
    let isDark: Bool
    let reduceTransparency: Bool
    let cornerRadius: CGFloat

    static func color(isDark: Bool) -> ThemeColor {
        isDark ? ThemeColor(0x2D / 255.0, 0x2D / 255.0, 0x2D / 255.0) : ThemeColor(1, 1, 1)
    }

    static func glassTint(isDark: Bool) -> ThemeColor {
        isDark ? ThemeColor(0x2A / 255.0, 0x2A / 255.0, 0x2A / 255.0) : ThemeColor(1, 1, 1)
    }

    static func usesGlass(reduceTransparency: Bool) -> Bool {
        if #available(macOS 26, *) { return !reduceTransparency }
        return false
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let tinted = content.background(isPrivate ? SpaceTheme.privateWindow.colors[0].color.opacity(0.06) : .clear, in: shape)
        if #available(macOS 26, *), !reduceTransparency {
            // NB: Glass's tint alone lets a bright page show through, so a nearly solid body lies over it: the glass shows
            //     only at the rim and in the foot's pill.
            GlassEffectContainer {
                tinted.background(Self.glassTint(isDark: isDark).color.opacity(0.92), in: shape)
                    .glassEffect(.regular.tint(Self.glassTint(isDark: isDark).color.opacity(0.85)), in: shape)
            }
        } else {
            tinted.background(Self.color(isDark: isDark).color, in: shape)
        }
    }
}

// The foot's controls are glass of their own on macOS 26, where the glass shows, as Ardia's Go pill; elsewhere a
// light fill.
private struct FootCapsule: ViewModifier {
    let isDark: Bool
    let reduceTransparency: Bool

    func body(content: Content) -> some View {
        if #available(macOS 26, *), !reduceTransparency {
            content.glassEffect(.regular, in: Capsule())
        } else {
            content.background(isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.05), in: Capsule())
        }
    }
}

// Two shadows, near and far, cut out under the bar so none shows through the glass, as Yab's FieldShadow.
private struct BarShadow: View {
    let cornerRadius: CGFloat
    let isDark: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape.fill(Color.black)
            .shadow(color: .black.opacity(isDark ? 0.30 : 0.06), radius: 3, y: 1)
            .shadow(color: .black.opacity(isDark ? 0.42 : 0.14), radius: 36, y: 16)
            .mask {
                Rectangle()
                    .padding(-120)
                    .overlay(shape.blendMode(.destinationOut))
                    .compositingGroup()
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

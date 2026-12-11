/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import AppKit
import LadybirdBridge
import Observation
import SwiftUI

// What the address field suggests as the user types, and the text it completes inline (LAD-28). The engine's omnibox
// decides it all, as for the Qt frontend's location bar; this passes it the field's edits and keys, and shows its rows.
@Observable
@MainActor
final class AddressSuggestions {
    private(set) var rows: [LBSuggestion] = []
    private(set) var selectedRow: Int?
    private(set) var isVisible = false

    // The field's text, as the omnibox shows it: set it as the user's edit, unless this is what the omnibox showed.
    var onShowText: ((String, Int?) -> Void)?
    // Where the user chose to go: the text, and its address.
    var onCommit: ((String, URL?) -> Void)?
    // Sees each key first, for a field that lists rows of its own besides the omnibox's, as the command bar does: true
    // takes the key, false passes it on, and nil leaves it to the omnibox.
    @ObservationIgnored var keyInterceptor: ((NSEvent) -> Bool?)?

    @ObservationIgnored private var omnibox: LBOmnibox?
    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored private(set) var isShowingText = false
    // From an edit until the omnibox has answered it: the rows are still those of the text before.
    @ObservationIgnored private(set) var isAwaitingRows = false

    var isAvailable: Bool { omnibox?.isAvailable ?? false }

    func beginEditing(_ text: String, isPrivate: Bool, window: NSWindow?) {
        if omnibox == nil {
            let omnibox = LBOmnibox(withPrivate: isPrivate)
            omnibox.onDisplayChange = { [weak self] text, selectionStart in
                self?.show(text, selectionStart: selectionStart < 0 ? nil : selectionStart)
            }
            omnibox.onPopupChange = { [weak self] in self?.refreshRows() }
            omnibox.onCommit = { [weak self] text, url in self?.onCommit?(text, url) }
            self.omnibox = omnibox
        }
        Self.log("begin editing: \(text.count)")
        omnibox?.beginEditing(text)
        watchKeys(in: window)
    }

    func endEditing() {
        stopWatchingKeys()
        Self.log("end editing")
        omnibox?.endEditing()
        refreshRows()
    }

    // The user changed the text, as typing does.
    func textEdited(_ text: String, cursorAtEnd: Bool) {
        Self.log("text edited: \(text.count), caret at end \(cursorAtEnd), showing \(isShowingText), editing \(omnibox != nil)")
        guard !isShowingText else { return }
        isAwaitingRows = omnibox != nil
        omnibox?.textEdited(text, cursorAtEnd: cursorAtEnd)
    }

    func returnPressed() {
        omnibox?.returnPressed()
    }

    func choose(row: Int) {
        omnibox?.suggestionClicked(row)
    }

    func dismiss() {
        Self.log("rows dismissed")
        omnibox?.popupDismissed()
    }

    // The row the omnibox has chosen, if any, and whether there is a completion to take.
    var omniboxHasSelection: Bool { selectedRow != nil }

    func acceptCompletion() -> Bool {
        omnibox?.acceptCompletion() ?? false
    }

    func selectNextSuggestion() -> Bool {
        omnibox?.selectNextSuggestion() ?? false
    }

    func selectPreviousSuggestion() -> Bool {
        omnibox?.selectPreviousSuggestion() ?? false
    }

    // Puts what the omnibox shows in the field's editor at once, the completion selected after what was typed so that
    // the next key replaces it. Nothing changes while a key is still to come, which makes its own completion, nor when
    // the completion is for other text than the field now holds. Returns the field's text, if it changed.
    // NB: Through SwiftUI's binding the text arrives in the editor later, and a key typed before then lands after the
    //     completion instead of over it.
    static func show(_ shown: String, selectionStart: Int?, in editor: NSTextView) -> String? {
        if NSApp.nextEvent(matching: .keyDown, until: .distantPast, inMode: .default, dequeue: false) != nil {
            log("completion waits for a key: shown \(shown.count), selection from \(selectionStart ?? -1)")
            return nil
        }
        let current = editor.string as NSString
        let shownText = shown as NSString
        let selection = editor.selectedRange()
        let range: NSRange
        let replacement: String
        let selectedFrom: Int
        if let selectionStart {
            // What the user typed is what the field holds up to a selection that runs to its end.
            let typedLength = selection.length > 0 && NSMaxRange(selection) == current.length ? selection.location : current.length
            let typed = current.substring(to: typedLength)
            guard selectionStart == typedLength, shownText.length >= typedLength,
                shownText.substring(to: typedLength).lowercased() == typed.lowercased()
            else {
                log("completion doesn't fit: field \(current.length), selection \(selection.location)+\(selection.length), typed \(typedLength), shown \(shownText.length), selection from \(selectionStart)")
                return nil
            }
            range = NSRange(location: typedLength, length: current.length - typedLength)
            replacement = shownText.substring(from: typedLength)
            selectedFrom = typedLength
        } else {
            // NB: A completion that was taken is the field's text already, and only the caret moves to its end.
            guard editor.string != shown else {
                editor.setSelectedRange(NSRange(location: shownText.length, length: 0))
                return nil
            }
            range = NSRange(location: 0, length: current.length)
            replacement = shown
            selectedFrom = shownText.length
        }
        guard editor.shouldChangeText(in: range, replacementString: replacement) else {
            log("completion refused by the field")
            return nil
        }
        editor.replaceCharacters(in: range, with: replacement)
        let length = (editor.string as NSString).length
        editor.setSelectedRange(NSRange(location: min(selectedFrom, length), length: length - min(selectedFrom, length)))
        let text = editor.string
        editor.didChangeText()
        log("completion shown: field \(length), selected from \(min(selectedFrom, length))")
        return text
    }

    // With -LadybirdLogAddressField YES, how the address fields complete, on stderr: lengths only, never what is typed.
    static func log(_ message: @autoclosure () -> String) {
        if UserDefaults.standard.bool(forKey: "LadybirdLogAddressField") {
            FileHandle.standardError.write(Data("AddressField: \(message())\n".utf8))
        }
    }

    private func show(_ text: String, selectionStart: Int?) {
        Self.log("omnibox shows: \(text.count), selection from \(selectionStart ?? -1), has a field \(onShowText != nil)")
        isShowingText = true
        onShowText?(text, selectionStart)
        isShowingText = false
    }

    private func refreshRows() {
        guard let omnibox else { return }
        isAwaitingRows = false
        isVisible = omnibox.isPopupVisible
        rows = isVisible ? omnibox.popupSuggestions : []
        selectedRow = omnibox.popupSelectedRow >= 0 ? omnibox.popupSelectedRow : nil
        Self.log("rows: showing \(isVisible), \(rows.count), selected \(selectedRow ?? -1)")
    }

    // The field's keys that the omnibox takes: ↑ and ↓ through the rows, → and End to take the completion, Return to
    // go, and Escape to close the rows. The rest the field handles, as typing.
    // NB: SwiftUI's TextField has its keys handled by AppKit's field editor before any SwiftUI handler sees them.
    private func watchKeys(in window: NSWindow?) {
        stopWatchingKeys()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak window] event in
            // NB: Not while an input method composes in the field: its keys are the composition's.
            guard let self, let window, event.window === window, let editor = window.firstResponder as? NSTextView, !editor.hasMarkedText() else { return event }
            nonisolated(unsafe) let event = event
            let taken = MainActor.assumeIsolated { self.handle(event) }
            return taken ? nil : event
        }
    }

    private func stopWatchingKeys() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = nil
    }

    private func handle(_ event: NSEvent) -> Bool {
        if let keyInterceptor, let taken = keyInterceptor(event) {
            return taken
        }
        guard let omnibox, omnibox.isAvailable else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard modifiers.isEmpty else { return false }
        switch event.keyCode {
        case 125: // ↓
            return omnibox.selectNextSuggestion()
        case 126: // ↑
            return omnibox.selectPreviousSuggestion()
        case 124, 119: // → and End
            return omnibox.acceptCompletion()
        case 36, 76: // Return and Enter
            omnibox.returnPressed()
            return true
        case 53: // Escape
            return omnibox.escapeClosedPopup()
        case 51, 117: // ⌫ and ⌦
            omnibox.willDeleteText()
            return false
        default:
            return false
        }
    }
}

// The rows under the address field.
struct AddressSuggestionList: View {
    let suggestions: AddressSuggestions

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(suggestions.rows.enumerated()), id: \.offset) { index, row in
                SuggestionRow(row: row, isSelected: index == suggestions.selectedRow)
                    .contentShape(Rectangle())
                    .onTapGesture { suggestions.choose(row: index) }
                    .accessibilityAction(.default) { suggestions.choose(row: index) }
            }
        }
        .padding(4)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .shadow(color: .black.opacity(0.25), radius: 8, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Suggestions")
        .accessibilityIdentifier("address-suggestions")
    }
}

struct SuggestionRow: View {
    let row: LBSuggestion
    let isSelected: Bool

    // The row's kind, as assistive apps and the tester's checks read it.
    private var kindName: String {
        switch row.kind {
        case .history: "history"
        case .bookmark: "bookmark"
        case .search: "search"
        default: "address"
        }
    }

    private var symbol: String {
        switch row.kind {
        case .history: "clock"
        case .bookmark: "star"
        case .search: "magnifyingglass"
        default: "globe"
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            if let png = row.faviconPNG, let image = NSImage(data: png) {
                Image(nsImage: image)
                    .resizable()
                    .frame(width: 16, height: 16)
            } else {
                Image(systemName: symbol)
                    .frame(width: 16, height: 16)
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: row.title ?? row.text)
                    .lineLimit(1)
                if row.title != nil {
                    Text(verbatim: row.subtitle ?? row.text)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(isSelected ? Color.accentColor.opacity(0.35) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: row.title ?? row.text))
        .accessibilityHint(Text(verbatim: row.text))
        .accessibilityValue(kindName)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("address-suggestion")
    }
}

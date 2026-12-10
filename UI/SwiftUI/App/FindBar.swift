/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import AppKit
import LadybirdBridge
import SwiftUI

// Find in page (LAD-33): a bar at the top right of the page, as the Qt frontend's FindInPageWidget. It looks as the user
// types; Return and ⇧Return go to the next and previous match, and Escape closes it, back to the page.
struct FindBar: View {
    let tab: TabModel
    let window: WindowModel
    @State private var query = ""
    @FocusState private var fieldIsFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Find in page", text: $query)
                .textFieldStyle(.plain)
                .frame(width: 180)
                .focused($fieldIsFocused)
                .accessibilityIdentifier("find-field")
                .onChange(of: query) { _, query in
                    // NB: Only the user's typing changes the tab's query. As another tab's bar takes the window's
                    //     field editor, this field can be told its text is empty, which isn't the user's.
                    if fieldIsFocused, query != tab.findQuery {
                        tab.find(query)
                    }
                }
                .onSubmit {
                    if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                        tab.findPrevious()
                    } else {
                        tab.findNext()
                    }
                    fieldIsFocused = true
                }
                .onExitCommand(perform: close)
                .accessibilityAction(.escape, close)
            Text(verbatim: tab.findResult ?? "")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(tab.findResult == "No matches" ? .red : .secondary)
                .frame(minWidth: 60, alignment: .trailing)
                .accessibilityIdentifier("find-result")
            Toggle(isOn: Binding(get: { tab.findIsCaseSensitive }, set: { tab.setFindCaseSensitive($0) })) {
                Text(verbatim: "Aa")
            }
            .toggleStyle(.button)
            .help("Match Case")
            .accessibilityLabel("Match Case")
            .accessibilityIdentifier("find-case-button")
            Button(action: tab.findPrevious) { Image(systemName: "chevron.up") }
                .help("Previous Match")
                .accessibilityLabel("Previous Match")
                .accessibilityIdentifier("find-previous-button")
                .disabled(tab.findQuery.isEmpty || tab.findResult == "No matches")
            Button(action: tab.findNext) { Image(systemName: "chevron.down") }
                .help("Next Match")
                .accessibilityLabel("Next Match")
                .accessibilityIdentifier("find-next-button")
                .disabled(tab.findQuery.isEmpty || tab.findResult == "No matches")
            Button(action: close) { Image(systemName: "xmark") }
                .help("Done")
                .accessibilityLabel("Done")
                .accessibilityIdentifier("find-close-button")
        }
        .buttonStyle(.borderless)
        .font(.system(size: 12))
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .shadow(color: .black.opacity(0.2), radius: 6, y: 3)
        .padding(10)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Find in page")
        .accessibilityIdentifier("find-bar")
        .onAppear {
            query = tab.findQuery
            focusField()
        }
        .onChange(of: tab.findFocusRequests) { _, _ in
            query = tab.findQuery
            focusField()
        }
    }

    // NB: The page view has the keyboard until it gives it up.
    private func focusField() {
        DispatchQueue.main.async {
            if window.nsWindow?.firstResponder is LBPageView {
                window.nsWindow?.makeFirstResponder(nil)
            }
            fieldIsFocused = true
            DispatchQueue.main.async {
                (window.nsWindow?.firstResponder as? NSTextView)?.selectAll(nil)
            }
        }
    }

    private func close() {
        tab.closeFindBar()
        window.focusPage()
    }
}

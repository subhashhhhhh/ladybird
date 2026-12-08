/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import AppKit
import LadybirdBridge
import SwiftUI

// What a page asks of the user, shown over its page and inside it: the page's dialogs (alert(), confirm(), prompt() and
// beforeunload), a <select>'s dropdown, and the date picker.
//
// NB: These are views in the window rather than sheets or alerts, which are windows of their own. A page can't cover
//     the browser with them, they never bring the app forward or raise its window, each tab keeps its own, and
//     assistive apps reach them while the app is in the background.

// The card over the page, for whichever the tab shows: the question of a page that is about to be left, its dialog,
// or its date picker.
struct PageOverlay: View {
    let tab: TabModel
    let window: WindowModel

    var body: some View {
        ZStack {
            if let prompt = window.beforeUnloadPrompt, prompt.tabID == tab.id {
                Scrim()
                BeforeUnloadCard(window: window)
                    .id(prompt.id)
            } else if let dialog = tab.pageDialog {
                Scrim()
                PageDialogCard(tab: tab, window: window)
                    .id(dialog.id)
            } else if let picker = tab.datePicker {
                Scrim { tab.closeDatePicker(value: nil) }
                DatePickerCard(tab: tab, window: window, picker: picker)
                    .id(picker.id)
            }
            if let dropdown = tab.selectDropdown {
                SelectDropdownView(tab: tab, window: window, dropdown: dropdown)
                    .id(dropdown.id)
                    // NB: A dropdown that goes from the screen, as its tab does, closes with nothing picked.
                    .onDisappear { tab.closeSelectDropdown(itemID: nil, reason: "disappeared") }
            }
        }
        // NB: Each tab's overlay is its own, so that one tab's cards never stand in for another's.
        .id(tab.id)
    }
}

// Dims the page behind a card, and takes the clicks meant for it: the page waits for the card's answer.
private struct Scrim: View {
    var onTap: (() -> Void)?

    var body: some View {
        Color.black.opacity(0.2)
            .contentShape(Rectangle())
            .onTapGesture { onTap?() }
            .accessibilityHidden(true)
    }
}

// The card's look, which stays inside the page: never wider or taller than it, less a margin.
private struct CardStyle: ViewModifier {
    var width: CGFloat = 400

    func body(content: Content) -> some View {
        content
            .padding(18)
            .frame(maxWidth: width, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .shadow(color: .black.opacity(0.3), radius: 16, y: 4)
            .padding(16)
    }
}

// Takes the keyboard from the page (or the address field) for a card, so that Return and Escape answer it. Doesn't make
// the window key or bring the app forward.
@MainActor
private func takeKeyboardFromPage(in window: WindowModel, then focus: @escaping () -> Void = {}) {
    DispatchQueue.main.async {
        window.nsWindow?.makeFirstResponder(nil)
        focus()
    }
}

// MARK: Dialogs

private struct PageDialogCard: View {
    let tab: TabModel
    let window: WindowModel
    @FocusState private var fieldIsFocused: Bool

    var body: some View {
        if let dialog = tab.pageDialog {
            VStack(alignment: .leading, spacing: 12) {
                Text(verbatim: dialog.title)
                    .font(.headline)
                    .accessibilityIdentifier("page-dialog-title")
                DialogMessage(text: dialog.message)
                if dialog.kind == .prompt {
                    TextField("", text: Binding(get: { tab.pageDialog?.text ?? "" }, set: { tab.pageDialog?.text = $0 }))
                        .textFieldStyle(.roundedBorder)
                        .focused($fieldIsFocused)
                        .onSubmit { tab.answerDialog(accepted: true) }
                        .accessibilityLabel(dialog.message)
                        .accessibilityIdentifier("page-dialog-field")
                        .onChange(of: dialog.textRevision) { selectField() }
                }
                if dialog.offersToBlockFurtherDialogs {
                    Toggle("Don't let this page show more dialogs", isOn: Binding(get: { tab.pageDialog?.blocksFurtherDialogs ?? false }, set: { tab.pageDialog?.blocksFurtherDialogs = $0 }))
                        .toggleStyle(.checkbox)
                        .accessibilityIdentifier("page-dialog-block-checkbox")
                }
                HStack {
                    Spacer()
                    if dialog.kind == .alert {
                        // NB: An alert has only OK, which Escape answers too.
                        Button("") { tab.answerDialog(accepted: false) }
                            .keyboardShortcut(.cancelAction)
                            .frame(width: 0, height: 0)
                            .opacity(0)
                            .accessibilityHidden(true)
                    } else {
                        Button("Cancel") { tab.answerDialog(accepted: false) }
                            .keyboardShortcut(.cancelAction)
                            .accessibilityIdentifier("page-dialog-cancel-button")
                    }
                    Button("OK") { tab.answerDialog(accepted: true) }
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("page-dialog-ok-button")
                }
            }
            .modifier(CardStyle())
            .accessibilityElement(children: .contain)
            .accessibilityLabel(dialog.title)
            .accessibilityIdentifier("page-dialog")
            .onAppear {
                takeKeyboardFromPage(in: window) {
                    if dialog.kind == .prompt {
                        selectField()
                    }
                }
            }
        }
    }

    // The prompt's field gets the keyboard, with all its text selected, so that typing replaces the page's default.
    private func selectField() {
        fieldIsFocused = true
        DispatchQueue.main.async {
            (window.nsWindow?.firstResponder as? NSTextView)?.selectAll(nil)
        }
    }
}

// A page's message, as plain text: the page can't style it or make it a link. A long one scrolls.
private struct DialogMessage: View {
    let text: String

    var body: some View {
        ViewThatFits(in: .vertical) {
            message
            ScrollView { message }
        }
        .frame(maxHeight: 260)
    }

    private var message: some View {
        Text(verbatim: text)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("page-dialog-message")
    }
}

// A page that is about to be left, or closed, asks the user first, as it has changes it would lose.
private struct BeforeUnloadCard: View {
    let window: WindowModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Leave this page?")
                .font(.headline)
                .accessibilityIdentifier("page-dialog-title")
            Text("Changes you made may not be saved.")
                .accessibilityIdentifier("page-dialog-message")
            HStack {
                Spacer()
                Button("Stay") { window.answerBeforeUnloadPrompt(leave: false) }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("stay-on-page-button")
                Button("Leave", role: .destructive) { window.answerBeforeUnloadPrompt(leave: true) }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("leave-page-button")
            }
        }
        .modifier(CardStyle(width: 360))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Leave this page?")
        .accessibilityIdentifier("page-dialog")
        .onAppear { takeKeyboardFromPage(in: window) }
    }
}

// MARK: <select>

// A <select>'s options, under the control where the page asked. It stays inside the page: it moves up where there is
// no room below, and scrolls where the page is too short for all of it.
private struct SelectDropdownView: View {
    let tab: TabModel
    let window: WindowModel
    let dropdown: TabModel.SelectDropdown

    @State private var highlightedID: UInt32?
    @FocusState private var isFocused: Bool

    private static let optionHeight: CGFloat = 24
    private static let groupHeight: CGFloat = 22
    private static let separatorHeight: CGFloat = 9
    private static let margin: CGFloat = 8

    // The options, in order, with those of groups after their heading.
    private var options: [LBSelectItem] {
        dropdown.items.flatMap { item -> [LBSelectItem] in
            switch item.kind {
            case .option: [item]
            case .group: item.items
            default: []
            }
        }
    }

    private var contentHeight: CGFloat {
        dropdown.items.reduce(8) { height, item in
            switch item.kind {
            case .option: height + Self.optionHeight
            case .group: height + Self.groupHeight + CGFloat(item.items.count) * Self.optionHeight
            default: height + Self.separatorHeight
            }
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let bounds = proxy.size
            let width = min(max(dropdown.minimumWidth, 160), bounds.width - 2 * Self.margin)
            let height = min(contentHeight, bounds.height - 2 * Self.margin)
            let x = min(max(dropdown.position.x, Self.margin), bounds.width - Self.margin - width)
            let y = min(max(dropdown.position.y, Self.margin), bounds.height - Self.margin - height)
            ZStack(alignment: .topLeading) {
                // A click anywhere else closes the dropdown with nothing picked.
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { tab.closeSelectDropdown(itemID: nil, reason: "click outside") }
                    .accessibilityHidden(true)
                list
                    .frame(width: max(width, 0), height: max(height, 0))
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.separator))
                    .shadow(color: .black.opacity(0.25), radius: 10, y: 3)
                    .offset(x: x, y: y)
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onKeyPress(.downArrow) { moveHighlight(by: 1); return .handled }
        .onKeyPress(.upArrow) { moveHighlight(by: -1); return .handled }
        .onKeyPress(.return) {
            tab.closeSelectDropdown(itemID: highlightedID)
            return .handled
        }
        .onKeyPress(.escape) {
            tab.closeSelectDropdown(itemID: nil, reason: "escape")
            return .handled
        }
        .onAppear {
            highlightedID = options.first { $0.isSelected }?.itemID
            takeKeyboardFromPage(in: window) { isFocused = true }
        }
    }

    private var list: some View {
        ScrollViewReader { scroller in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(dropdown.items.enumerated()), id: \.offset) { _, item in
                        switch item.kind {
                        case .option:
                            row(for: item, indented: false)
                        case .group:
                            Text(verbatim: item.label)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 10)
                                .frame(maxWidth: .infinity, minHeight: Self.groupHeight, maxHeight: Self.groupHeight, alignment: .leading)
                                .accessibilityAddTraits(.isHeader)
                                .accessibilityIdentifier("select-group")
                            ForEach(item.items, id: \.itemID) { option in
                                row(for: option, indented: true)
                            }
                        default:
                            Divider().padding(.vertical, 4)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .onAppear {
                if let highlightedID {
                    scroller.scrollTo(highlightedID, anchor: .center)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Options")
        .accessibilityIdentifier("select-dropdown")
    }

    private func row(for option: LBSelectItem, indented: Bool) -> some View {
        let isHighlighted = option.itemID == highlightedID
        return HStack(spacing: 6) {
            Image(systemName: "checkmark")
                .font(.system(size: 10, weight: .semibold))
                .opacity(option.isSelected ? 1 : 0)
            Text(verbatim: option.label)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.leading, indented ? 18 : 8)
        .padding(.trailing, 10)
        .frame(height: Self.optionHeight)
        .foregroundStyle(option.isDisabled ? AnyShapeStyle(.tertiary) : (isHighlighted ? AnyShapeStyle(.white) : AnyShapeStyle(.primary)))
        .background(isHighlighted && !option.isDisabled ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 4))
        .padding(.horizontal, 4)
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering && !option.isDisabled {
                highlightedID = option.itemID
            }
        }
        .onTapGesture {
            guard !option.isDisabled else { return }
            tab.closeSelectDropdown(itemID: option.itemID)
        }
        .id(option.itemID)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(option.label)
        .accessibilityAddTraits(option.isSelected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction(.default) {
            guard !option.isDisabled else { return }
            tab.closeSelectDropdown(itemID: option.itemID)
        }
        .accessibilityIdentifier("select-option")
        // NB: A disabled option takes no clicks, and assistive apps see it as disabled. Outermost, so that it applies
        //     to the element assistive apps see, rather than to what that element hides.
        .disabled(option.isDisabled)
    }

    private func moveHighlight(by offset: Int) {
        let enabled = options.filter { !$0.isDisabled }
        guard !enabled.isEmpty else { return }
        guard let current = enabled.firstIndex(where: { $0.itemID == highlightedID }) else {
            highlightedID = (offset > 0 ? enabled.first : enabled.last)?.itemID
            return
        }
        highlightedID = enabled[min(max(current + offset, 0), enabled.count - 1)].itemID
    }
}

// MARK: Dates and times

// An <input> of type date, month, week, time or datetime-local asks for a value. The field holds it in the form HTML
// gives for the type, which the page checks; a calendar or clock sets it too, for the types that have one.
private struct DatePickerCard: View {
    let tab: TabModel
    let window: WindowModel
    let picker: TabModel.DatePicker

    @State private var value: String
    @State private var problem: String?
    @FocusState private var fieldIsFocused: Bool

    init(tab: TabModel, window: WindowModel, picker: TabModel.DatePicker) {
        self.tab = tab
        self.window = window
        self.picker = picker
        _value = State(initialValue: picker.value)
    }

    private var title: String {
        switch picker.inputType {
        case "time": "Choose a time"
        case "month": "Choose a month"
        case "week": "Choose a week"
        case "datetime-local": "Choose a date and time"
        default: "Choose a date"
        }
    }

    // How the type writes a value, for the calendar and clock. A week has neither.
    private var format: String? {
        let hasSeconds = timePart(of: value).count > 5
        let time = hasSeconds ? "HH:mm:ss" : "HH:mm"
        switch picker.inputType {
        case "date": return "yyyy-MM-dd"
        case "month": return "yyyy-MM"
        case "time": return time
        case "datetime-local": return "yyyy-MM-dd'T'\(time)"
        default: return nil
        }
    }

    private var placeholder: String {
        switch picker.inputType {
        case "time": "hh:mm"
        case "month": "yyyy-mm"
        case "week": "yyyy-Www"
        case "datetime-local": "yyyy-mm-ddThh:mm"
        default: "yyyy-mm-dd"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            if let format {
                let formatter = Self.formatter(format)
                let date = Binding<Date>(
                    get: { formatter.date(from: value) ?? Date() },
                    set: { value = formatter.string(from: $0) })
                switch picker.inputType {
                case "time":
                    DatePicker("", selection: date, displayedComponents: .hourAndMinute)
                        .labelsHidden()
                case "datetime-local":
                    DatePicker("", selection: date, displayedComponents: [.date, .hourAndMinute])
                        .datePickerStyle(.graphical)
                        .labelsHidden()
                default:
                    DatePicker("", selection: date, displayedComponents: .date)
                        .datePickerStyle(.graphical)
                        .labelsHidden()
                }
            }
            TextField(placeholder, text: $value)
                .textFieldStyle(.roundedBorder)
                .focused($fieldIsFocused)
                .onSubmit(accept)
                .onChange(of: value) { problem = nil }
                .accessibilityLabel(title)
                .accessibilityIdentifier("date-picker-field")
            if let problem {
                Text(verbatim: problem)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("date-picker-problem")
            }
            HStack {
                Button("Clear") { tab.closeDatePicker(value: "") }
                    .accessibilityIdentifier("date-picker-clear-button")
                Spacer()
                Button("Cancel") { tab.closeDatePicker(value: nil) }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("date-picker-cancel-button")
                Button("OK", action: accept)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("date-picker-ok-button")
            }
        }
        .modifier(CardStyle(width: 320))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityIdentifier("date-picker")
        .onAppear {
            takeKeyboardFromPage(in: window) {
                fieldIsFocused = true
                DispatchQueue.main.async {
                    (window.nsWindow?.firstResponder as? NSTextView)?.selectAll(nil)
                }
            }
        }
    }

    // OK takes a value only in the type's form, and within the input's min and max: otherwise the card stays, and says why.
    // An empty value clears the input.
    private func accept() {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            tab.closeDatePicker(value: "")
            return
        }
        guard trimmed.wholeMatch(of: Self.form(of: picker.inputType)) != nil, isRealDate(trimmed) else {
            problem = "Enter a value like \(placeholder)."
            return
        }
        // NB: Values of one type in these forms sort as they compare.
        if !picker.minimum.isEmpty, trimmed < picker.minimum {
            problem = "Enter \(picker.minimum) or later."
            return
        }
        if !picker.maximum.isEmpty, trimmed > picker.maximum {
            problem = "Enter \(picker.maximum) or earlier."
            return
        }
        tab.closeDatePicker(value: trimmed)
    }

    private static func form(of inputType: String) -> Regex<AnyRegexOutput> {
        let time = #"([01][0-9]|2[0-3]):[0-5][0-9](:[0-5][0-9](\.[0-9]{1,3})?)?"#
        let pattern = switch inputType {
        case "time": time
        case "month": #"[0-9]{4,}-(0[1-9]|1[0-2])"#
        case "week": #"[0-9]{4,}-W(0[1-9]|[1-4][0-9]|5[0-3])"#
        case "datetime-local": #"[0-9]{4,}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])T"# + time
        default: #"[0-9]{4,}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])"#
        }
        return try! Regex(pattern)
    }

    // Whether a day exists, as 2026-02-30 does not.
    private func isRealDate(_ value: String) -> Bool {
        guard picker.inputType == "date" || picker.inputType == "datetime-local" else { return true }
        let day = String(value.prefix(10))
        return Self.formatter("yyyy-MM-dd").date(from: day).map { Self.formatter("yyyy-MM-dd").string(from: $0) == day } ?? false
    }

    private func timePart(of value: String) -> Substring {
        if picker.inputType == "time" { return Substring(value) }
        guard let separator = value.firstIndex(of: "T") else { return "" }
        return value[value.index(after: separator)...]
    }

    // NB: HTML's forms are fixed, whatever the user's locale and calendar.
    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = format
        return formatter
    }
}

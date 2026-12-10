/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import LadybirdBridge
import SwiftUI

// A step of a passkey ceremony (LAD-36), at the top left of its page, under the address field, as the Qt frontend's
// PasskeyPopover: an account to sign in with, or where to keep a new passkey; the touch of a security key or a phone's
// scan of a QR code; a PIN; or why the ceremony can't go on. Cancel, OK and Escape leave it.
struct PasskeyPromptCard: View {
    let tab: TabModel
    let prompt: LBPasskeyPrompt
    @State private var pin = ""
    // The step on which the user chose a phone, which then shows its QR code (LAD-36).
    @State private var phoneStepID: UInt64?
    @State private var pinAgain = ""
    @FocusState private var focus: Focus?

    private enum Focus: Hashable {
        case firstOption
        case pin
    }

    // NB: More rows than these scroll.
    private static let optionsShownAtOnce = 5
    private static let optionRowHeight: CGFloat = 30

    private var symbol: String {
        prompt.step == .message ? "exclamationmark.triangle" : "person.badge.key"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 16))
                    .foregroundStyle(.tint)
                    .frame(width: 32, height: 32)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityHidden(true)
                Text(verbatim: prompt.title)
                    .font(.system(size: 13, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("passkey-prompt-title")
            }
            if let body = prompt.body {
                Text(verbatim: body)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("passkey-prompt-body")
            }
            switch prompt.step {
            case .choice:
                choice
            case .securityKey:
                securityKey
            case .pin:
                pinEntry
            case .message:
                button("OK", id: "passkey-ok") { tab.leavePasskeyPrompt() }
            @unknown default:
                EmptyView()
            }
        }
        .disabled(prompt.isWaiting)
        .padding(14)
        .frame(width: 320)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
        .padding(10)
        .onExitCommand { tab.leavePasskeyPrompt() }
        .accessibilityAction(.escape) { tab.leavePasskeyPrompt() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Passkey")
        .accessibilityIdentifier("passkey-prompt")
        .onAppear {
            // The user is in a form control of the page and can go on typing there.
            guard !prompt.leavesKeyboardToPage else { return }
            switch prompt.step {
            case .choice where !prompt.options.isEmpty: focus = .firstOption
            case .pin: focus = .pin
            default: break
            }
        }
    }

    // MARK: Steps

    @ViewBuilder
    private var choice: some View {
        if prompt.options.isEmpty {
            button("OK", id: "passkey-ok") { tab.leavePasskeyPrompt() }
        } else {
            let rows = VStack(spacing: 2) {
                ForEach(Array(prompt.options.enumerated()), id: \.offset) { index, name in
                    if index == prompt.separatedOptionIndex {
                        Divider().padding(.vertical, 4)
                    }
                    if index == 0 {
                        option(index: index, name: name).focused($focus, equals: .firstOption)
                    } else {
                        option(index: index, name: name)
                    }
                }
            }
            if prompt.options.count > Self.optionsShownAtOnce {
                ScrollView { rows }
                    .frame(height: CGFloat(Self.optionsShownAtOnce) * Self.optionRowHeight + Self.optionRowHeight / 2)
            } else {
                rows
            }
            button("Cancel", id: "passkey-cancel") { tab.leavePasskeyPrompt() }
        }
    }

    private func option(index: Int, name: String) -> some View {
        let kind = LBPasskeyOptionKind(rawValue: prompt.optionKinds[index].intValue) ?? .account
        let symbol = switch kind {
        case .passkey: "person.badge.key"
        case .securityKey: "key.horizontal"
        default: "person.crop.circle"
        }
        return Button {
            tab.choosePasskeyOption(index)
        } label: {
            Label {
                Text(verbatim: name).lineLimit(1).truncationMode(.middle)
            } icon: {
                Image(systemName: symbol)
            }
            .frame(maxWidth: .infinity, minHeight: Self.optionRowHeight - 4, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(name)
        .accessibilityLabel(name)
        .accessibilityIdentifier("passkey-option")
    }

    @ViewBuilder
    private var securityKey: some View {
        if prompt.qrCode != nil, phoneStepID != prompt.stepID {
            // NB: Bluetooth, and the system's request to allow it, wait until the user chooses a phone.
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity)
                .accessibilityLabel("Waiting for your security key")
                .accessibilityIdentifier("passkey-touch-indicator")
            button("Use a Phone or Tablet", id: "passkey-use-phone") {
                phoneStepID = prompt.stepID
                tab.usePhoneForPasskey()
            }
        } else if let qrCode = prompt.qrCode {
            Text("Scan this code with the camera of your phone or tablet.")
                .font(.system(size: 12))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
            if let status = prompt.phoneStatus {
                // NB: A phone that scanned the QR code has no more use for it, and no other phone can use it.
                Text(verbatim: status)
                    .font(.system(size: 12))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("passkey-phone-status")
            } else {
                QRCodeView(modules: qrCode, size: prompt.qrCodeSize)
                    .frame(width: 180, height: 180)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("QR code for your phone")
                    .accessibilityIdentifier("passkey-qr-code")
            }
        } else {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity)
                .accessibilityLabel("Waiting for your security key")
                .accessibilityIdentifier("passkey-touch-indicator")
        }
        button("Cancel", id: "passkey-cancel") { tab.leavePasskeyPrompt() }
    }

    @ViewBuilder
    private var pinEntry: some View {
        SecureField("PIN", text: $pin)
            .textFieldStyle(.roundedBorder)
            .focused($focus, equals: .pin)
            .onSubmit(submitPin)
            .accessibilityLabel(prompt.pinFieldName ?? "PIN")
            .accessibilityIdentifier("passkey-pin-field")
        if prompt.asksForNewPin {
            SecureField("PIN again", text: $pinAgain)
                .textFieldStyle(.roundedBorder)
                .onSubmit(submitPin)
                .accessibilityLabel("New PIN for your passkeys, again")
                .accessibilityIdentifier("passkey-pin-confirmation-field")
        }
        if let error = prompt.pinError {
            Text(verbatim: error)
                .font(.system(size: 12))
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("passkey-pin-error")
        }
        HStack(spacing: 8) {
            button("Cancel", id: "passkey-cancel") { tab.leavePasskeyPrompt() }
            button("Continue", id: "passkey-continue", action: submitPin)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmitPin)
        }
    }

    // NB: The browser and a security key count the code points of the PIN in Unicode Normalization Form C.
    private var canSubmitPin: Bool {
        guard pin.precomposedStringWithCanonicalMapping.unicodeScalars.count >= prompt.shortestPin else { return false }
        return !prompt.asksForNewPin || pinAgain == pin
    }

    private func submitPin() {
        guard canSubmitPin else { return }
        let submitted = pin
        // NB: The PIN stays in the field no longer than the user needs it there.
        pin = ""
        pinAgain = ""
        tab.submitPasskeyPin(submitted)
    }

    private func button(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).frame(maxWidth: .infinity)
        }
        .controlSize(.large)
        .accessibilityIdentifier(id)
    }
}

// A QR code's modules, one byte each, row by row: dark where non-zero, on a white quiet zone that phones need.
private struct QRCodeView: View {
    let modules: Data
    let size: Int

    var body: some View {
        Canvas { context, canvasSize in
            context.fill(Path(CGRect(origin: .zero, size: canvasSize)), with: .color(.white))
            // NB: Four modules of quiet zone on each side, as the QR code standard asks.
            let side = CGFloat(size + 8)
            let module = min(canvasSize.width, canvasSize.height) / side
            var path = Path()
            for row in 0..<size {
                for column in 0..<size where modules[modules.startIndex + row * size + column] != 0 {
                    path.addRect(CGRect(x: CGFloat(column + 4) * module, y: CGFloat(row + 4) * module, width: module, height: module))
                }
            }
            context.fill(path, with: .color(.black))
        }
    }
}

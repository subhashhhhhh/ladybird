/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import LadybirdBridge
import SwiftUI

// A site's request for the camera, microphone, location or notifications (LAD-35), at the top left of its page, under
// the address field, as the Qt frontend's PermissionPromptPopover. Every answer is a plain button: the browser
// recommends none. Escape dismisses it, which decides nothing.
struct PermissionPromptCard: View {
    let tab: TabModel
    let prompt: LBPermissionPrompt
    @State private var deviceIndex = 0

    private var symbol: String {
        switch prompt.feature {
        case "camera": "video"
        case "microphone": "mic"
        case "location": "location"
        default: "bell"
        }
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
                    .accessibilityIdentifier("permission-prompt-title")
            }
            if let detail = prompt.detail {
                Text(verbatim: detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("permission-prompt-detail")
            }
            if !prompt.deviceNames.isEmpty {
                Picker("Device", selection: $deviceIndex) {
                    ForEach(Array(prompt.deviceNames.enumerated()), id: \.offset) { index, name in
                        Text(verbatim: name).tag(index)
                    }
                }
                .accessibilityIdentifier("permission-prompt-device")
            }
            VStack(spacing: 6) {
                if prompt.isSystemNotice {
                    button("Open Settings", id: "permission-open-settings") {
                        tab.openSystemSettingsForPermissionPrompt()
                        tab.answerPermissionPrompt(.dismissed, deviceIndex: -1)
                    }
                    button("Not now", id: "permission-not-now") { tab.answerPermissionPrompt(.dismissed, deviceIndex: -1) }
                } else {
                    button(prompt.offersOneTimeGrant ? "Allow while visiting the site" : "Allow", id: "permission-allow") {
                        tab.answerPermissionPrompt(.allowAlways, deviceIndex: deviceIndex)
                    }
                    if prompt.offersOneTimeGrant {
                        button("Allow this time", id: "permission-allow-once") {
                            tab.answerPermissionPrompt(.allowOnce, deviceIndex: deviceIndex)
                        }
                    }
                    button("Never allow", id: "permission-block") { tab.answerPermissionPrompt(.block, deviceIndex: deviceIndex) }
                }
            }
        }
        .padding(14)
        .frame(width: 320)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
        .padding(10)
        .onExitCommand { tab.answerPermissionPrompt(.dismissed, deviceIndex: -1) }
        .accessibilityAction(.escape) { tab.answerPermissionPrompt(.dismissed, deviceIndex: -1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Permission request")
        .accessibilityIdentifier("permission-prompt")
        .onAppear {
            deviceIndex = max(prompt.defaultDeviceIndex, 0)
            tab.permissionPromptWasShown()
        }
    }

    private func button(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).frame(maxWidth: .infinity)
        }
        .controlSize(.large)
        .accessibilityIdentifier(id)
    }
}

// The page asks to read the clipboard, as the Qt frontend's PastePopover: nothing is given until the user says Paste,
// and Escape or Don't Paste refuses.
struct PasteRequestCard: View {
    let tab: TabModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "doc.on.clipboard")
                    .font(.system(size: 16))
                    .foregroundStyle(.tint)
                    .frame(width: 32, height: 32)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityHidden(true)
                Text(verbatim: "\(tab.siteForDisplay.isEmpty ? "This page" : tab.siteForDisplay) wants to read what you copied")
                    .font(.system(size: 13, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("paste-request-title")
            }
            HStack(spacing: 6) {
                Button { tab.answerPaste(false) } label: { Text("Don't Paste").frame(maxWidth: .infinity) }
                    .controlSize(.large)
                    .accessibilityIdentifier("paste-request-deny")
                Button { tab.answerPaste(true) } label: { Text("Paste").frame(maxWidth: .infinity) }
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("paste-request-allow")
            }
        }
        .padding(14)
        .frame(width: 320)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
        .padding(10)
        .onExitCommand { tab.answerPaste(false) }
        .accessibilityAction(.escape) { tab.answerPaste(false) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Paste request")
        .accessibilityIdentifier("paste-request")
    }
}

// The page's site settings (LAD-35), from its icon in the address field: what the user decided for each permission the
// site has, or that the page asked for, each changeable, and Reset, as the Qt frontend's SiteSettingsPopover.
struct SiteSettingsView: View {
    let tab: TabModel

    private static let labels = ["camera": "Camera", "microphone": "Microphone", "location": "Location", "notifications": "Notifications"]
    private static let symbols = ["camera": "video", "microphone": "mic", "location": "location", "notifications": "bell"]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let site = tab.permissionSite {
                Text(verbatim: site)
                    .font(.headline)
                    .accessibilityIdentifier("site-settings-site")
                if tab.sitePermissions.isEmpty {
                    Text("No permissions are set for this site.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("site-settings-empty")
                }
                ForEach(tab.sitePermissions, id: \.feature) { permission in
                    HStack {
                        Image(systemName: Self.symbols[permission.feature] ?? "questionmark")
                            .frame(width: 18)
                            .accessibilityHidden(true)
                        Picker(Self.labels[permission.feature] ?? permission.feature, selection: Binding(
                            get: { permission.decision },
                            set: { tab.bridgeTab?.setSitePermission(permission.feature, decision: $0) }
                        )) {
                            Text("Allow").tag(LBSitePermissionDecision.allow)
                            // A one-time grant can be kept while it lasts, but not given from here.
                            if permission.oneTimeGrantIsLive || permission.decision == .allowOnce {
                                Text("Allow this time").tag(LBSitePermissionDecision.allowOnce)
                            }
                            Text("Ask").tag(LBSitePermissionDecision.ask)
                            Text("Block").tag(LBSitePermissionDecision.block)
                        }
                        .accessibilityIdentifier("site-permission-\(permission.feature)")
                    }
                }
                if tab.sitePermissions.contains(where: { $0.decision != .ask }) {
                    Button("Reset Permissions") { tab.bridgeTab?.resetSitePermissions() }
                        .accessibilityIdentifier("site-settings-reset")
                }
            } else {
                Text(verbatim: tab.title.isEmpty ? "This page" : tab.title)
                    .font(.headline)
                    .lineLimit(1)
                Text("This page isn't from a website, so it has no site settings.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("site-settings-empty")
            }
        }
        .padding(14)
        .frame(width: 300, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("site-settings")
    }
}

// What a tab shows once its page's process crashed (LAD-40), as the Qt frontend's crash screen: what happened, the
// page's address, and Reload, which Return presses.
struct CrashScreen: View {
    let tab: TabModel

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: tab.crashWasForMemoryLimit ? "memorychip" : "exclamationmark.triangle")
                        .font(.system(size: 26))
                        .foregroundStyle(.secondary)
                        .frame(width: 40, height: 40)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(tab.crashWasForMemoryLimit ? "This tab ran out of memory" : "This tab crashed")
                            .font(.system(size: 20, weight: .semibold))
                            .accessibilityIdentifier("crash-title")
                        if !tab.crashedURL.isEmpty {
                            Text(verbatim: tab.crashedURL)
                                .font(.system(size: 12))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                                .accessibilityIdentifier("crash-url")
                        }
                        Text(tab.crashWasForMemoryLimit ? "This page used too much memory, so it was stopped." : "Something went wrong while showing this page. Your other tabs are fine.")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("crash-message")
                    }
                }
                Button("Reload") { tab.reload() }
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.large)
                    .padding(.leading, 54)
                    .accessibilityIdentifier("crash-reload-button")
            }
            .frame(maxWidth: 480, alignment: .leading)
            .padding(32)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("crash-screen")
    }
}

// The bars at the top of the page (LAD-40), as the Qt frontend's NotificationBar and DevToolsBanner: the sandbox is
// off, pages are painted on the CPU (until closed), and DevTools listens on a port (until disabled).
struct NotificationBars: View {
    @State private var model = NotificationBarsModel.shared

    var body: some View {
        VStack(spacing: 0) {
            if model.sandboxIsDisabled {
                bar("The sandbox is off. Websites are less isolated from your computer.", id: "sandbox-off-bar") {}
            }
            if model.showsCPUPaintingBar {
                bar("Pages are painted on the CPU, which can be slow.", id: "cpu-painting-bar") {
                    Button {
                        model.dismissCPUPaintingBar()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Close")
                    .accessibilityIdentifier("cpu-painting-bar-close")
                }
            }
            if let port = model.devToolsPort {
                bar("DevTools is enabled on port \(port)", id: "devtools-bar") {
                    Button("Open client") { LBHub.launchDevToolsClient() }
                        .accessibilityIdentifier("devtools-open-client")
                    Button("Disable") { LBHub.disableDevTools() }
                        .accessibilityIdentifier("devtools-disable")
                }
            }
        }
    }

    private func bar<Buttons: View>(_ message: String, id: String, @ViewBuilder buttons: () -> Buttons) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(verbatim: message)
                .font(.system(size: 12))
                .accessibilityIdentifier("\(id)-message")
            Spacer()
            buttons()
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(id)
    }
}

@Observable
@MainActor
final class NotificationBarsModel {
    static let shared = NotificationBarsModel()

    let sandboxIsDisabled = LBHub.sandboxIsDisabled
    private(set) var showsCPUPaintingBar = LBHub.showsCPUPaintingBar
    private(set) var devToolsPort: Int?

    private init() {
        devToolsPort = LBHub.devToolsPort?.intValue
        LBHub.onDevToolsChange = {
            MainActor.assumeIsolated {
                NotificationBarsModel.shared.devToolsPort = LBHub.devToolsPort?.intValue
                NotificationBarsModel.shared.showsCPUPaintingBar = LBHub.showsCPUPaintingBar
            }
        }
    }

    func dismissCPUPaintingBar() {
        LBHub.dismissCPUPaintingBar()
        showsCPUPaintingBar = false
    }
}

// A page asks to open a link in another app, as mailto: (LAD-42), as the Qt frontend's question: Cancel is the default,
// as a page could otherwise open apps with a stray Return.
struct ExternalURLConfirmationCard: View {
    let tab: TabModel
    let confirmation: TabModel.ExternalURLConfirmation

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: confirmation.title)
                .font(.headline)
                .accessibilityIdentifier("external-url-title")
            Text(verbatim: confirmation.message)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("external-url-message")
            Text(verbatim: confirmation.url)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
                .accessibilityIdentifier("external-url-link")
            HStack {
                Spacer()
                Button(confirmation.openTitle) { tab.answerExternalURLConfirmation(true) }
                    .accessibilityIdentifier("external-url-open-button")
                Button("Cancel") { tab.answerExternalURLConfirmation(false) }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("external-url-cancel-button")
            }
        }
        .padding(16)
        .frame(width: 380)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
        .padding(.top, 24)
        .onExitCommand { tab.answerExternalURLConfirmation(false) }
        .accessibilityAction(.escape) { tab.answerExternalURLConfirmation(false) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("external-url-confirmation")
    }
}

// The page's translation menu, from a button in the address field while the page is offered a translation (LAD-43), as
// the Qt frontend's: a language to translate to, the languages to download first, Show Original, the slower and better
// models, and the user's preferred languages in Settings.
struct TranslateButton: View {
    let tab: TabModel

    private static func symbol(_ name: String) -> NSImage {
        NSImage(systemSymbolName: name, accessibilityDescription: "Translate") ?? NSImage()
    }

    var body: some View {
        Menu {
            if let bridgeTab = tab.bridgeTab {
                ForEach(Array(bridgeTab.translationTargets.enumerated()), id: \.offset) { index, target in
                    if target.canTranslate {
                        Toggle(target.translateTitle, isOn: Binding(get: { target.isCurrent }, set: { _ in bridgeTab.translateToTarget(at: index) }))
                    }
                    if let downloadTitle = target.downloadTitle {
                        Button(downloadTitle) { bridgeTab.downloadLanguagesForTarget(at: index) }
                            .disabled(target.isDownloading)
                    }
                }
                Button("Show Original") { bridgeTab.showOriginal() }
                    .disabled(!bridgeTab.isTranslated)
                Divider()
                if let title = bridgeTab.higherQualityTranslationTitle {
                    Toggle(title, isOn: Binding(get: { bridgeTab.prefersHigherQualityTranslation }, set: { bridgeTab.setPrefersHigherQualityTranslation($0) }))
                }
                Button("Preferred Languages…") {
                    BrowserController.shared.activateOrOpenTab(with: URL(string: "about:settings#editLanguages")!)
                }
            }
        } label: {
            // NB: The menu's button takes its accessibility description from its image's, not from SwiftUI's label, so the
            //     image itself is described as "Translate" rather than for its symbol.
            Image(nsImage: Self.symbol(tab.isTranslated ? "translate" : "character.bubble"))
                .renderingMode(.template)
                .foregroundStyle(tab.isTranslated ? Color.accentColor : .white.opacity(0.7))
                .symbolEffect(.pulse, isActive: tab.isDownloadingTranslationLanguages)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(tab.isTranslated ? "Showing translation" : tab.isDownloadingTranslationLanguages ? "Downloading a language to translate this page" : "Translate this page")
        .accessibilityLabel("Translate")
        .accessibilityValue(tab.isTranslated ? "Showing translation" : "")
        .accessibilityIdentifier("translate-button")
    }
}

// Selecting part of the page for a screenshot (LAD-43), as the Qt frontend's ScreenshotSelectionOverlay: the page's
// frame, frozen and dimmed, with a drag to select the part to save, or buttons for the visible or the whole page.
// Escape, or the close button, takes no screenshot.
struct ScreenshotSelection: View {
    let tab: TabModel
    let frame: NSImage
    @State private var start: CGPoint?
    @State private var end: CGPoint?

    private func selection(in size: CGSize) -> CGRect? {
        // NB: A drag the page view took instead shows the same way.
        if start == nil, let unit = tab.screenshotSelection {
            return CGRect(x: unit.minX * size.width, y: unit.minY * size.height, width: unit.width * size.width, height: unit.height * size.height)
        }
        guard let start, let end else { return nil }
        return CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .top) {
                Image(nsImage: frame)
                    .resizable()
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .accessibilityHidden(true)
                // The dimming, cut out where the selection is.
                Rectangle()
                    .fill(.black.opacity(0.45))
                    .reverseMask {
                        if let selection = selection(in: proxy.size) {
                            Rectangle().frame(width: selection.width, height: selection.height)
                                .position(x: selection.midX, y: selection.midY)
                        }
                    }
                    .accessibilityHidden(true)
                if let selection = selection(in: proxy.size) {
                    Rectangle()
                        .strokeBorder(.white, lineWidth: 1)
                        .frame(width: selection.width, height: selection.height)
                        .position(x: selection.midX, y: selection.midY)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                instructions
                    .padding(.top, 14)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .local)
                .onChanged { value in
                    if start == nil {
                        BrowserController.log("screenshot drag starts on the overlay at \(Int(value.startLocation.x)),\(Int(value.startLocation.y))")
                    }
                    start = clamped(value.startLocation, to: proxy.size)
                    end = clamped(value.location, to: proxy.size)
                }
                .onEnded { _ in
                    defer { start = nil; end = nil }
                    let selection = selection(in: proxy.size)
                    BrowserController.log("screenshot area: \(selection.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))×\(Int($0.height))" } ?? "none") of \(Int(proxy.size.width))×\(Int(proxy.size.height)) points")
                    guard let selection, selection.width >= 4, selection.height >= 4 else { return }
                    tab.saveScreenshot(of: CGRect(x: selection.minX / proxy.size.width, y: selection.minY / proxy.size.height,
                        width: selection.width / proxy.size.width, height: selection.height / proxy.size.height))
                })
            .onExitCommand { tab.endScreenshot() }
            .accessibilityAction(.escape) { tab.endScreenshot() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screenshot-selection")
    }

    private var instructions: some View {
        HStack(spacing: 10) {
            Text("Drag to select the part of the page to save.")
                .accessibilityIdentifier("screenshot-instructions")
            Button("Capture Visible Page") { tab.saveVisibleScreenshot() }
                .accessibilityIdentifier("screenshot-visible-button")
            Button("Capture Full Page") { tab.saveFullPageScreenshot() }
                .accessibilityIdentifier("screenshot-full-page-button")
            Button { tab.endScreenshot() } label: {
                Label("Close", systemImage: "xmark").labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .keyboardShortcut(.cancelAction)
            .help("Close")
            .accessibilityIdentifier("screenshot-close-button")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
    }

    private func clamped(_ point: CGPoint, to size: CGSize) -> CGPoint {
        CGPoint(x: min(max(point.x, 0), size.width), y: min(max(point.y, 0), size.height))
    }
}

private extension View {
    // Shows the view except where the mask is drawn.
    func reverseMask<Mask: View>(@ViewBuilder _ mask: () -> Mask) -> some View {
        self.mask {
            Rectangle()
                .overlay { mask().blendMode(.destinationOut) }
                .compositingGroup()
        }
    }
}

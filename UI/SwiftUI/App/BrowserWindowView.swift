/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import LadybirdBridge
import SwiftUI

// The window's layout: a sidebar on the left, and the page as an inset card with rounded corners. The bottom of the
// sidebar shows the engine's state, for development and the tester's checks.
struct BrowserWindowView: View {
    @State private var heartbeat = 0
    // The window's one tab for now (LAD-10). Tabs and Spaces come with the sidebar (LAD-13).
    @State private var tab: TabModel?
    @State private var frameModel = PageFrameModel()

    var body: some View {
        HStack(spacing: 0) {
            SidebarView(tab: tab, heartbeat: heartbeat, frameModel: frameModel)
                .frame(width: 240)

            PageView(tab: tab, frameModel: frameModel, cornerRadius: 10)
                // NB: The page view clips itself to its rounded corners. The shadow goes on a shape behind it, as a
                //     shadow of the page view would be clipped with it.
                .background {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(nsColor: .windowBackgroundColor))
                        .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
                }
                .padding([.top, .bottom, .trailing], 8)
        }
        .background(Color(red: 0.16, green: 0.35, blue: 0.27))
        .ignoresSafeArea()
        // The title bar is hidden, but the Window menu, Mission Control and the Dock still show the window's title.
        .navigationTitle(windowTitle)
        .onAppear {
            LBEnvironment.startHeartbeat(withInterval: 1) { count in
                heartbeat = count
            }
            if tab == nil, let newTab = TabModel() {
                tab = newTab
                // NB: Until the profile's first run is complete, the Hub puts about:welcome before the URLs asked for.
                // FIXME: Open each URL in its own tab, as the Qt frontend does, once the sidebar has tabs (LAD-13). Until
                //        then the one tab shows the last URL, which is what was asked for.
                if let url = LBHub.initialURLs.last {
                    newTab.load(url)
                }
            }
            // NB: Sent once the window shows what it starts out with, as the Qt frontend does after opening its windows.
            LBHub.notifyUIDidStart()
        }
        .onDisappear {
            // A closed window's page must stop running, even if SwiftUI holds on to this view's state.
            tab?.close()
            tab = nil
        }
    }
}

extension BrowserWindowView {
    private var windowTitle: String {
        guard let tab else { return "Ladybird" }
        if !tab.title.isEmpty { return tab.title }
        if !tab.siteForDisplay.isEmpty { return tab.siteForDisplay }
        return "New Tab"
    }
}

private struct SidebarView: View {
    let tab: TabModel?
    let heartbeat: Int
    let frameModel: PageFrameModel
    @State private var address = ""
    @FocusState private var addressIsFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Leaves room for the window's close, minimize and zoom buttons, which sit over the sidebar.
            Color.clear.frame(height: 28)

            HStack(spacing: 4) {
                Button { tab?.goBack() } label: { Image(systemName: "chevron.left") }
                    .disabled(!(tab?.canGoBack ?? false))
                    .accessibilityLabel("Back")
                    .help("Back")
                    .accessibilityIdentifier("tab-back")
                Button { tab?.goForward() } label: { Image(systemName: "chevron.right") }
                    .disabled(!(tab?.canGoForward ?? false))
                    .accessibilityLabel("Forward")
                    .help("Forward")
                    .accessibilityIdentifier("tab-forward")
                Spacer()
                Button {
                    if tab?.isLoading ?? false { tab?.stopLoading() } else { tab?.reload() }
                } label: {
                    Image(systemName: (tab?.isLoading ?? false) ? "xmark" : "arrow.clockwise")
                }
                // NB: Without a label, VoiceOver reads the symbol's name ("Close" for the stop symbol).
                .accessibilityLabel((tab?.isLoading ?? false) ? "Stop" : "Reload")
                .help((tab?.isLoading ?? false) ? "Stop" : "Reload")
                .accessibilityIdentifier("tab-reload")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.white.opacity(0.85))
            .disabled(tab == nil)

            HStack(spacing: 6) {
                PageStatusIcon(tab: tab)
                TextField("Search or enter address", text: $address)
                    .textFieldStyle(.plain)
                    .foregroundStyle(.white)
                    .focused($addressIsFocused)
                    .accessibilityIdentifier("address-field")
                    .onSubmit {
                        if tab?.load(userInput: address) ?? false {
                            addressIsFocused = false
                        }
                    }
            }
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                // The field shows the tab's site whenever the user isn't editing it: when the URL changes, when a load
                // ends without changing it (as after Stop), and when the user leaves the field without loading what they
                // typed. Editing starts from the whole URL.
                // NB: What the user is typing is not replaced by the page changing under them.
                .onChange(of: tab?.url) { _, _ in showTabURLUnlessEditing() }
                .onChange(of: tab?.isLoading) { _, _ in showTabURLUnlessEditing() }
                .onChange(of: addressIsFocused) { _, isFocused in
                    if isFocused {
                        address = tab?.url?.absoluteString ?? ""
                    } else {
                        showTabURLUnlessEditing()
                    }
                }
                .disabled(tab == nil)

            Spacer()

            EngineStatusPanel(tab: tab, heartbeat: heartbeat, frameModel: frameModel)
                .padding(.bottom, 10)
        }
        .padding(.horizontal, 10)
    }

    private func showTabURLUnlessEditing() {
        guard !addressIsFocused else { return }
        address = tab?.siteForDisplay ?? ""
    }
}

// At the start of the address field: a spinner while the page loads, and its icon once it has.
private struct PageStatusIcon: View {
    let tab: TabModel?

    var body: some View {
        Group {
            if tab?.isLoading ?? false {
                ProgressView()
                    .controlSize(.small)
                    .tint(.white)
                    .accessibilityLabel("Loading")
                    .accessibilityIdentifier("loading-indicator")
            } else if let favicon = tab?.favicon {
                Image(nsImage: favicon)
                    .resizable()
                    .interpolation(.high)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: "globe")
                    .foregroundStyle(.white.opacity(0.6))
                    .accessibilityHidden(true)
            }
        }
        .frame(width: 16, height: 16)
    }
}

struct HelperStatus: Identifiable {
    let name: String
    let path: String?
    var id: String { name }

    // The helpers the Hub needs first. The app must find them next to its own executable.
    static func current() -> [HelperStatus] {
        ["ladybird-hub", "ladybird-render", "ladybird-net", "ladybird-gpu"].map {
            HelperStatus(name: $0, path: LBEnvironment.path(forHelperProcess: $0))
        }
    }
}

private struct HubStatusView: View {
    // Only there so the view is read again on each heartbeat tick.
    let tick: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(summary, systemImage: LBHub.state == .connected ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(LBHub.state == .connected ? Color.green : Color.orange)
                .accessibilityIdentifier("hub-status")
            if LBHub.state == .connected {
                Text(verbatim: "Profile: \(LBHub.configDirectory ?? "?")")
                    .help(LBHub.configDirectory ?? "?")
                Text(verbatim: "Hub messages with no handler yet: \(LBHub.unhandledMessageNames.count)")
                    .accessibilityIdentifier("hub-unhandled-messages")
            }
        }
    }

    private var summary: String {
        switch LBHub.state {
        case .connected:
            return "Hub: connected, pid \(LBHub.processIdentifier)"
        case .ended:
            // FIXME: The Qt frontend ends the app here, as another Ladybird took over. Do the same once this app is the
            //        browser people use; until then, saying so is more useful than vanishing.
            return "Hub: ended with status \(LBHub.exitStatus). Is another Ladybird using this profile?"
        case .failed:
            return "Hub: failed to start: \(LBHub.failureReason ?? "unknown reason")"
        case .notLaunched:
            return "Hub: not started"
        @unknown default:
            return "Hub: unknown state"
        }
    }
}

// The engine's state, small, at the bottom of the sidebar. Each line keeps its full text for accessibility and in its
// tooltip, however it is truncated on screen.
private struct EngineStatusPanel: View {
    private let helperStatus = HelperStatus.current()
    let tab: TabModel?
    let heartbeat: Int
    let frameModel: PageFrameModel

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(helperStatus) { helper in
                Label {
                    Text(verbatim: "\(helper.name) \(helper.path ?? "not found")")
                } icon: {
                    Image(systemName: helper.path == nil ? "xmark.circle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(helper.path == nil ? .red : .green)
                }
                .help(helper.path ?? "not found")
            }
            Text(verbatim: "Resources: \(LBEnvironment.resourceRoot)")
                .help(LBEnvironment.resourceRoot)
            // Counts up once a second from a timer of the engine's own event loop (LAD-8). If it stops, the engine's event
            // loop is not running inside SwiftUI's.
            Label { Text(verbatim: "Engine event loop: \(heartbeat) ticks") } icon: { Image(systemName: heartbeat > 0 ? "waveform.path.ecg" : "hourglass") }
                .accessibilityIdentifier("engine-heartbeat")
            // Whether the app started the Hub and connected to it (LAD-9). Read again on every tick.
            HubStatusView(tick: heartbeat)
            if let tab {
                TabStatusView(tab: tab)
            }
            // What the page view shows (LAD-11), in device pixels.
            // NB: verbatim, so that the sizes don't get thousands separators.
            Text(verbatim: "\(frameModel.hasPresentedFrame ? "frame shown" : "no frame yet") · viewport \(Int(frameModel.viewportSize.width))×\(Int(frameModel.viewportSize.height))")
                .accessibilityIdentifier("page-frame")
        }
        .font(.system(size: 9).monospacedDigit())
        .foregroundStyle(.white.opacity(0.6))
        .lineLimit(1)
        .truncationMode(.middle)
    }
}

// What the tab reports.
private struct TabStatusView: View {
    let tab: TabModel

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                if let favicon = tab.favicon {
                    Image(nsImage: favicon).resizable().frame(width: 10, height: 10)
                        .accessibilityIdentifier("tab-favicon")
                }
                Text(tab.title.isEmpty ? "(no title)" : tab.title)
                    .accessibilityIdentifier("tab-title")
            }
            Text(tab.url?.absoluteString ?? "(nothing loaded)")
                .accessibilityIdentifier("tab-url")
            Text(verbatim: "view \(tab.viewID) · \(tab.isLoading ? "loading" : "idle") · back \(tab.canGoBack ? "yes" : "no") · forward \(tab.canGoForward ? "yes" : "no") · zoom \(Int((tab.zoomLevel * 100).rounded()))% · \(tab.changeCount) changes")
                .accessibilityIdentifier("tab-state")
        }
    }
}

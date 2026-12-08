/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import AppKit
import LadybirdBridge
import SwiftUI

// The window's layout: a sidebar on the left with the address field and the tabs, and the current tab's page as an
// inset card with rounded corners. The bottom of the sidebar shows the engine's state, for development and the tester's
// checks.
struct BrowserWindowView: View {
    @State private var heartbeat = 0
    @State private var window = WindowModel()
    @State private var frameModel = PageFrameModel()
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 0) {
            SidebarView(window: window, heartbeat: heartbeat, frameModel: frameModel)
                .frame(width: 240)

            PageCard(tab: window.selectedTab, frameModel: frameModel)
                .padding([.top, .bottom, .trailing], 8)
        }
        .background(Color(red: 0.16, green: 0.35, blue: 0.27))
        .ignoresSafeArea()
        // The title bar is hidden, but the Window menu, Mission Control and the Dock still show the window's title.
        .navigationTitle(window.selectedTab?.displayTitle ?? "Ladybird")
        .focusedSceneValue(\.browserWindow, window)
        .background(WindowActivityObserver { BrowserController.shared.windowDidBecomeActive(window) })
        .onAppear {
            LBEnvironment.startHeartbeat(withInterval: 1) { count in
                heartbeat = count
            }
            BrowserController.shared.openWindow = { openWindow(id: "browser") }
            BrowserController.shared.register(window)
            openInitialTabs()
            // NB: Sent once the window shows what it starts out with, as the Qt frontend does after opening its windows.
            LBHub.notifyUIDidStart()
        }
        .onDisappear {
            // A closed window's pages must stop running, even if SwiftUI holds on to this view's state.
            window.windowDidClose()
        }
    }

    // The first window opens a tab for each URL the app was launched with, and shows the first, as the Qt frontend
    // does. Until the profile's first run is complete, the Hub puts about:welcome first: it then waits in its own tab,
    // and the first URL the user asked for is shown.
    private func openInitialTabs() {
        struct Once { @MainActor static var done = false }
        guard window.tabs.isEmpty else { return }
        // Every later window starts with the new tab page.
        guard !Once.done else {
            window.openNewTab(url: LBHub.newTabPageURL)
            return
        }
        Once.done = true
        let urls = LBHub.initialURLs
        let shown = urls.firstIndex { $0.absoluteString != "about:welcome" } ?? 0
        for (index, url) in urls.enumerated() {
            window.openNewTab(url: url, activate: index == shown)
        }
        if urls.isEmpty {
            window.composeNewTab()
        }
    }
}

// The current tab's page, or a hint when there is none.
private struct PageCard: View {
    let tab: TabModel?
    let frameModel: PageFrameModel

    var body: some View {
        ZStack {
            if tab == nil {
                Text("Press ⌘T to open a new tab")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("no-tab-hint")
            }
            PageView(tab: tab, frameModel: frameModel, cornerRadius: 10)
                .opacity(tab == nil ? 0 : 1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // NB: The page view clips itself to its rounded corners. The shadow goes on a shape behind it, as a shadow of
        //     the page view would be clipped with it.
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor))
                .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
        }
    }
}

// Tells when the window becomes the key window, so that what the engine opens goes in the window used last.
private struct WindowActivityObserver: NSViewRepresentable {
    let onBecomeKey: () -> Void

    func makeNSView(context: Context) -> NSView {
        let view = ObservingView()
        view.onBecomeKey = onBecomeKey
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        (view as? ObservingView)?.onBecomeKey = onBecomeKey
    }

    final class ObservingView: NSView {
        var onBecomeKey: (() -> Void)?
        private var observer: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer {
                NotificationCenter.default.removeObserver(observer)
            }
            observer = nil
            guard let window else { return }
            observer = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onBecomeKey?() }
            }
        }
    }
}

private struct SidebarView: View {
    let window: WindowModel
    let heartbeat: Int
    let frameModel: PageFrameModel
    @State private var address = ""
    @FocusState private var addressIsFocused: Bool

    private var tab: TabModel? { window.selectedTab }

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
                .disabled(tab == nil)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.white.opacity(0.85))

            HStack(spacing: 6) {
                if window.isComposingNewTab {
                    Image(systemName: "plus")
                        .foregroundStyle(.white.opacity(0.6))
                        .frame(width: 16, height: 16)
                        .accessibilityHidden(true)
                } else {
                    PageStatusIcon(tab: tab)
                }
                TextField(window.isComposingNewTab ? "New tab: search or enter address" : "Search or enter address", text: $address)
                    .textFieldStyle(.plain)
                    .foregroundStyle(.white)
                    .focused($addressIsFocused)
                    .accessibilityIdentifier("address-field")
                    .onSubmit(submitAddress)
                    .onExitCommand {
                        addressIsFocused = false
                    }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(.white.opacity(window.isComposingNewTab ? 0.2 : 0.12), in: RoundedRectangle(cornerRadius: 8))
            // The field shows the tab's site whenever the user isn't editing it: when the URL changes, when a load ends
            // without changing it (as after Stop), and when the user leaves the field without loading what they typed.
            // Editing starts from the whole URL, or from nothing for a new tab.
            // NB: What the user is typing is not replaced by the page changing under them.
            .onChange(of: tab?.url) { _, _ in showTabSiteUnlessEditing() }
            .onChange(of: tab?.isLoading) { _, _ in showTabSiteUnlessEditing() }
            .onChange(of: window.selectedTabID) { _, _ in
                if !window.isComposingNewTab {
                    addressIsFocused = false
                }
                showTabSiteUnlessEditing()
            }
            .onChange(of: window.addressFieldFocusRequests) { _, _ in
                addressIsFocused = true
                address = window.isComposingNewTab ? "" : (tab?.url?.absoluteString ?? "")
            }
            .onChange(of: addressIsFocused) { _, isFocused in
                if isFocused {
                    if !window.isComposingNewTab {
                        address = tab?.url?.absoluteString ?? ""
                    }
                } else {
                    window.isComposingNewTab = false
                    showTabSiteUnlessEditing()
                }
            }

            TabListView(window: window)

            EngineStatusPanel(tab: tab, heartbeat: heartbeat, frameModel: frameModel)
                .padding(.bottom, 10)
        }
        .padding(.horizontal, 10)
    }

    private func submitAddress() {
        if window.isComposingNewTab {
            if window.openNewTab(userInput: address) {
                addressIsFocused = false
            }
            return
        }
        guard let tab else {
            if window.openNewTab(userInput: address) {
                addressIsFocused = false
            }
            return
        }
        if tab.load(userInput: address) {
            addressIsFocused = false
        }
    }

    private func showTabSiteUnlessEditing() {
        guard !addressIsFocused else { return }
        address = tab?.siteForDisplay ?? ""
    }
}

// The tabs, below a divider with "+ New Tab" and Clear, as in Arc.
private struct TabListView: View {
    let window: WindowModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Rectangle()
                    .fill(.white.opacity(0.15))
                    .frame(height: 1)
                if !window.tabs.isEmpty {
                    Button("Clear") { window.closeUnpinnedTabs() }
                        .buttonStyle(.borderless)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.6))
                        .help("Close all unpinned tabs")
                        .accessibilityIdentifier("clear-tabs-button")
                }
            }
            .frame(height: 18)

            Button {
                window.composeNewTab()
            } label: {
                Label("New Tab", systemImage: "plus")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.white.opacity(0.75))
            .padding(.horizontal, 8)
            .frame(height: 30)
            .accessibilityIdentifier("new-tab-button")

            ScrollViewReader { proxy in
                List {
                    ForEach(window.tabs) { tab in
                        TabRow(tab: tab, isSelected: tab.id == window.selectedTabID, select: { window.select(tab) }, close: { window.close(tab) })
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            .id(tab.id)
                    }
                    .onMove { source, destination in
                        window.moveTabs(fromOffsets: source, toOffset: destination)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .environment(\.defaultMinListRowHeight, 32)
                .accessibilityIdentifier("tab-list")
                // The tab the window shows stays in sight, as when a link opens one at the end of a long list.
                .onChange(of: window.selectedTabID) { _, selectedTabID in
                    guard let selectedTabID else { return }
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo(selectedTabID)
                    }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

private struct TabRow: View {
    let tab: TabModel
    let isSelected: Bool
    let select: () -> Void
    let close: () -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            PageStatusIcon(tab: tab, isAddressFieldIcon: false)
            Text(tab.displayTitle)
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundStyle(.white.opacity(isSelected ? 1 : 0.8))
            Spacer(minLength: 0)
            if isHovered {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.white.opacity(0.7))
                .help("Close Tab")
                .accessibilityLabel("Close Tab")
                .accessibilityIdentifier("tab-close-button")
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 8)
        .frame(height: 32)
        .background(isSelected ? .white.opacity(0.18) : (isHovered ? .white.opacity(0.08) : .clear), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tab.displayTitle)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction(.default, select)
        .accessibilityIdentifier("tab-row")
    }
}

// The page's icon: a spinner while the page loads, its favicon once it has, or a globe.
private struct PageStatusIcon: View {
    let tab: TabModel?
    var isAddressFieldIcon = true

    var body: some View {
        Group {
            if tab?.isLoading ?? false {
                ProgressView()
                    .controlSize(.small)
                    .tint(.white)
                    .accessibilityLabel("Loading")
                    .accessibilityIdentifier(isAddressFieldIcon ? "loading-indicator" : "tab-loading-indicator")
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

// The window whose menu commands run: the key window's.
struct BrowserWindowKey: FocusedValueKey {
    typealias Value = WindowModel
}

extension FocusedValues {
    var browserWindow: WindowModel? {
        get { self[BrowserWindowKey.self] }
        set { self[BrowserWindowKey.self] = newValue }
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

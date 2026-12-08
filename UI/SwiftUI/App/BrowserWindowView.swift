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
        Group {
            if window.isPopup {
                PopupContent(tab: window.selectedTab, frameModel: frameModel)
                    .frame(minWidth: 100, minHeight: 100)
            } else {
                HStack(spacing: 0) {
                    SidebarView(window: window, heartbeat: heartbeat, frameModel: frameModel)
                        .frame(width: 240)

                    PageCard(tab: window.selectedTab, frameModel: frameModel)
                        .padding([.top, .bottom, .trailing], 8)
                }
                .frame(minWidth: 640, minHeight: 400)
            }
        }
        // NB: A private window is purple, so it can't be taken for a normal one.
        .background(window.isPrivate ? Color(red: 0.25, green: 0.15, blue: 0.38) : Color(red: 0.16, green: 0.35, blue: 0.27))
        .ignoresSafeArea()
        // The title bar is hidden, but the Window menu, Mission Control and the Dock still show the window's title.
        .navigationTitle(windowTitle)
        .focusedSceneValue(\.browserWindow, window)
        .background(WindowActivityObserver(window: window))
        .alert(
            "Leave this page?",
            isPresented: Binding(get: { window.beforeUnloadPrompt != nil }, set: { _ in }),
            presenting: window.beforeUnloadPrompt
        ) { _ in
            Button("Leave", role: .destructive) { window.answerBeforeUnloadPrompt(leave: true) }
                .accessibilityIdentifier("leave-page-button")
            Button("Stay", role: .cancel) { window.answerBeforeUnloadPrompt(leave: false) }
                .accessibilityIdentifier("stay-on-page-button")
        } message: { _ in
            Text("Changes you made may not be saved.")
        }
        .onAppear {
            LBEnvironment.startHeartbeat(withInterval: 1) { count in
                heartbeat = count
            }
            BrowserController.shared.openWindow = { openWindow(id: "browser") }
            // NB: A window opened for tabs (⌘N, a popup, a tab moved out) starts with them.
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

    // As the Qt frontend titles its windows, a private one says so.
    private var windowTitle: String {
        let title = window.selectedTab?.displayTitle ?? "Ladybird"
        return window.isPrivate ? "\(title) (Private)" : title
    }

    // The first window opens a tab for each URL the app was launched with, and shows the first, as the Qt frontend
    // does. Until the profile's first run is complete, the Hub puts about:welcome first: it then waits in its own tab,
    // and the first URL the user asked for is shown.
    private func openInitialTabs() {
        struct Once { @MainActor static var done = false }
        guard window.tabs.isEmpty else { return }
        // Every later window starts with the new tab page.
        guard !Once.done else {
            window.openStartPage()
            return
        }
        Once.done = true
        // NB: --new-window --private makes the first window private.
        window.isPrivate = LBHub.initialWindowIsPrivate
        let urls = LBHub.initialURLs

        // The windows the last run left open come back (LAD-17). They replace the start page, so only URLs the launch was
        // given open with them, in the frontmost. A private first window stays as asked, and they open beside it.
        let plan = LBSession.takeLaunchPlan()
        if !plan.isEmpty {
            // NB: The Welcome page the Hub puts first until the first run is complete is among the restored tabs already.
            let givenURLs = !window.isPrivate && LBHub.initialURLsWereGiven ? urls.filter { $0.absoluteString != "about:welcome" } : []
            BrowserController.shared.restore(plan, into: window.isPrivate ? nil : window, urls: givenURLs)
            if !window.isPrivate {
                return
            }
        }
        if !window.isPrivate {
            window.unexpectedlyClosedUnitIDs = LBSession.unexpectedlyClosedUnitIDs().map(\.int64Value)
        }

        let shown = urls.firstIndex { $0.absoluteString != "about:welcome" } ?? 0
        for (index, url) in urls.enumerated() {
            window.openNewTab(url: url, activate: index == shown)
        }
        if urls.isEmpty {
            window.composeNewTab()
        }
    }
}

// A popup's window, as Arc and Chrome show one: its page under a strip with the site, which can't be edited, so the user
// can tell where it comes from.
private struct PopupContent: View {
    let tab: TabModel?
    let frameModel: PageFrameModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                // Leaves room for the window's close, minimize and zoom buttons.
                Spacer().frame(width: 70)
                if tab?.url?.scheme == "https" {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9))
                        .accessibilityLabel("Secure")
                }
                Text(verbatim: tab?.siteForDisplay ?? "")
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityIdentifier("popup-site")
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white.opacity(0.8))
            .frame(height: WindowModel.popupStripHeight)
            PageView(tab: tab, frameModel: frameModel, cornerRadius: 0)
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

// Hands the model its AppKit window, tells when the window becomes the key window, so that what the engine opens goes in
// the window used last, and sends the close button to the model, which asks the pages before the window closes.
private struct WindowActivityObserver: NSViewRepresentable {
    let window: WindowModel

    func makeNSView(context: Context) -> NSView {
        let view = ObservingView()
        view.model = window
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        (view as? ObservingView)?.model = window
    }

    final class ObservingView: NSView {
        weak var model: WindowModel?
        private var observer: NSObjectProtocol?
        private var geometryObservers: [NSObjectProtocol] = []

        @objc func closeButtonPressed(_ sender: Any?) {
            model?.requestWindowClose()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer {
                NotificationCenter.default.removeObserver(observer)
            }
            observer = nil
            for geometryObserver in geometryObservers {
                NotificationCenter.default.removeObserver(geometryObserver)
            }
            geometryObservers = []
            guard let window else { return }
            model?.nsWindow = window
            if let closeButton = window.standardWindowButton(.closeButton) {
                closeButton.target = self
                closeButton.action = #selector(closeButtonPressed(_:))
            }
            observer = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let model = self?.model else { return }
                    BrowserController.shared.windowDidBecomeActive(model)
                }
            }
            // The session store keeps where the window is, for the next launch.
            geometryObservers = [NSWindow.didMoveNotification, NSWindow.didResizeNotification].map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.model?.recordGeometry() }
                }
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
            HStack {
                Spacer()
                if window.isPrivate {
                    Label("Private", systemImage: "eyeglasses")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(.white.opacity(0.15), in: Capsule())
                        .help("Private window: its cookies, storage and history are forgotten when it closes")
                        .accessibilityIdentifier("private-window-badge")
                }
            }
            .frame(height: 28)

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
                address = window.isComposingNewTab ? "" : editableURL
                // ⌘L selects the whole field, even when the keyboard is in it already, so what is typed replaces it.
                // NB: After SwiftUI has put the text in the field editor.
                DispatchQueue.main.async {
                    (window.nsWindow?.firstResponder as? NSTextView)?.selectAll(nil)
                }
            }
            .onChange(of: addressIsFocused) { _, isFocused in
                if isFocused {
                    if !window.isComposingNewTab {
                        address = editableURL
                    }
                } else {
                    window.isComposingNewTab = false
                    showTabSiteUnlessEditing()
                }
            }

            if let tab, tab.hasLeftPinnedSite, let pinnedURL = tab.pinnedURL {
                Button {
                    window.returnToPinnedSite(tab)
                } label: {
                    Label("Back to \(pinnedURL.host() ?? pinnedURL.absoluteString)", systemImage: "arrow.uturn.backward")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.85))
                .help("Go back to the address this tile was pinned at")
                .accessibilityIdentifier("return-to-pinned-site-button")
            }

            PinnedTilesView(window: window)

            if !window.unexpectedlyClosedUnitIDs.isEmpty {
                RestoreOfferView(window: window)
            }

            TabListView(window: window)

            // For development and the tester's checks: launch with -LadybirdShowEngineStatus YES to show it.
            if UserDefaults.standard.bool(forKey: "LadybirdShowEngineStatus") {
                EngineStatusPanel(tab: tab, heartbeat: heartbeat, frameModel: frameModel)
                    .padding(.bottom, 10)
            }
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
        address = isOnNewTabPage ? "" : (tab?.siteForDisplay ?? "")
    }

    // The new tab page's own URL never shows in the field, as in Chrome and Safari: it is empty, to type in.
    private var isOnNewTabPage: Bool {
        tab?.url?.absoluteString == LBHub.newTabPageURL.absoluteString
    }

    // What the field holds to be edited: the tab's whole URL.
    private var editableURL: String {
        isOnNewTabPage ? "" : (tab?.url?.absoluteString ?? "")
    }
}

// After the browser quit unexpectedly more than once in a row, it doesn't bring its tabs back by itself, in case they
// made it quit. This offers to, as the Qt frontend's card does.
private struct RestoreOfferView: View {
    let window: WindowModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Ladybird quit unexpectedly.")
                .font(.system(size: 12, weight: .semibold))
            HStack {
                Button("Restore tabs") { BrowserController.shared.restoreUnexpectedlyClosed(into: window) }
                    .accessibilityIdentifier("restore-tabs-button")
                Button("Not now") { window.unexpectedlyClosedUnitIDs = [] }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("dismiss-restore-tabs-button")
            }
        }
        .foregroundStyle(.white)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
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
                if !window.listTabs.isEmpty {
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
                    ForEach(window.listTabs) { tab in
                        TabRow(tab: tab, isSelected: tab.id == window.selectedTabID, select: { window.select(tab) }, close: { window.closeAskingPage(tab) }, pin: { window.pin(tab) })
                            .itemProvider { TabDragItem.itemProvider(for: tab) }
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            .id(tab.id)
                    }
                    .onMove { source, destination in
                        window.moveListTabs(fromOffsets: source, toOffset: destination)
                    }
                    // A tab from another window moves here; a link or text from elsewhere opens in a new tab.
                    .onInsert(of: [.plainText, .url]) { index, providers in
                        TabDragItem.receive(providers, into: window, at: .list(index))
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
    let pin: () -> Void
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
        // NB: In a List, SwiftUI's own hover and context menu don't see the pointer reliably, so an AppKit view tracks
        //     both. Every click goes through it to the row.
        .overlay(RowMouseView(onHover: { isHovered = $0 }, menuItems: [
            .init(title: "Pin Tab", action: pin),
            .init(title: "Move to New Window") { BrowserController.shared.moveToNewWindow(tab) },
            .separator,
            .init(title: "Close Tab", action: close),
        ]))

        .accessibilityElement(children: .contain)
        .accessibilityLabel(tab.displayTitle)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction(.default, select)
        // NB: The close button shows only while the pointer is over the row, so assistive apps close a tab this way.
        .accessibilityAction(named: "Close Tab", close)
        // NB: The row's menu isn't offered to assistive apps (SwiftUI gives a List row no Show Menu), so its items are
        //     actions of the row.
        .accessibilityAction(named: "Move to New Window") { BrowserController.shared.moveToNewWindow(tab) }
        .accessibilityAction(named: "Pin Tab", pin)
        .accessibilityIdentifier("tab-row")
    }
}

// The pinned tiles, under the address field: sites kept open, as Arc's Essentials. Each is a tab that stays loaded.
// Tabs dragged here are pinned; a tile dragged to the list is unpinned.
private struct PinnedTilesView: View {
    let window: WindowModel
    @State private var isTargeted = false

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 3)

    var body: some View {
        Group {
            if window.pinnedTabs.isEmpty {
                Text("Drag tabs here to pin them")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.45))
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .background(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(isTargeted ? 0.5 : 0.15), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Drag tabs here to pin them")
            } else {
                LazyVGrid(columns: columns, spacing: 6) {
                    ForEach(window.pinnedTabs) { tab in
                        PinnedTile(tab: tab, window: window)
                    }
                }
                .padding(isTargeted ? 2 : 0)
                .background(RoundedRectangle(cornerRadius: 12).fill(.white.opacity(isTargeted ? 0.08 : 0)))
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Pinned tabs")
            }
        }
        .onDrop(of: [.plainText, .url], isTargeted: $isTargeted) { providers in
            TabDragItem.receive(providers, into: window, at: .tiles)
            return true
        }
        .accessibilityIdentifier("pinned-tiles")
    }
}

private struct PinnedTile: View {
    let tab: TabModel
    let window: WindowModel
    @State private var isHovered = false

    private var isSelected: Bool { tab.id == window.selectedTabID }

    var body: some View {
        ZStack {
            if let favicon = tab.favicon {
                Image(nsImage: favicon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 22, height: 22)
            } else {
                Text(String(tab.displayTitle.prefix(1)).uppercased())
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 48)
        .background(.white.opacity(isSelected ? 0.3 : (isHovered ? 0.16 : 0.1)), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            if tab.hasLeftPinnedSite {
                Circle().fill(.white.opacity(0.8)).frame(width: 5, height: 5).padding(5)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { window.select(tab) }
        .onDrag { TabDragItem.itemProvider(for: tab) }
        .help(tab.displayTitle)
        .overlay(RowMouseView(onHover: { isHovered = $0 }, menuItems: [
            .init(title: "Unpin Tab") { window.unpin(tab) },
            .init(title: "Move to New Window") { BrowserController.shared.moveToNewWindow(tab) },
            .separator,
            .init(title: "Close Tab") { window.close(tab) },
        ]))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tab.displayTitle)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction(.default) { window.select(tab) }
        .accessibilityAction(named: "Unpin Tab") { window.unpin(tab) }
        .accessibilityAction(named: "Close Tab") { window.close(tab) }
        .accessibilityAction(named: "Move to New Window") { BrowserController.shared.moveToNewWindow(tab) }
        .accessibilityIdentifier("pinned-tile")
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

// Tells when the pointer enters and leaves its frame, and shows a menu on a right click (or a Control-click) there.
private struct RowMouseView: NSViewRepresentable {
    struct MenuItem {
        var title: String
        var action: (() -> Void)?

        init(title: String, action: @escaping () -> Void) {
            self.title = title
            self.action = action
        }

        private init() {
            title = ""
            action = nil
        }

        static let separator = MenuItem()
    }

    let onHover: (Bool) -> Void
    let menuItems: [MenuItem]

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: TrackingView, context: Context) {
        view.onHover = onHover
        view.menuItems = menuItems
    }

    final class TrackingView: NSView {
        var onHover: ((Bool) -> Void)?
        var menuItems: [MenuItem] = []
        private var trackingArea: NSTrackingArea?
        private var isInside = false

        // NB: The List's table takes right clicks in its rows for itself, before a view in a row sees them, so one
        //     monitor for the app finds the row view under a right click instead.
        private static var views: [WeakView] = []
        private static var monitor: Any?

        private struct WeakView {
            weak var view: TrackingView?
        }

        private static func startMonitoring() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { event in
                let isRightClick = event.type == .rightMouseDown || event.modifierFlags.contains(.control)
                guard isRightClick else { return event }
                // NB: AppKit calls local monitors on the main thread.
                nonisolated(unsafe) let event = event
                let handled = MainActor.assumeIsolated {
                    guard let view = view(under: event) else { return false }
                    view.showMenu(for: event)
                    return true
                }
                return handled ? nil : event
            }
        }

        private static func view(under event: NSEvent) -> TrackingView? {
            views.removeAll { $0.view == nil }
            for entry in views {
                guard let view = entry.view, let window = view.window, window === event.window, !view.isHiddenOrHasHiddenAncestor else { continue }
                let point = view.convert(event.locationInWindow, from: nil)
                if view.visibleRect.contains(point) {
                    return view
                }
            }
            return nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            Self.views.removeAll { $0.view == nil || $0.view === self }
            if window == nil {
                setInside(false)
                return
            }
            Self.views.append(WeakView(view: self))
            Self.startMonitoring()
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea {
                removeTrackingArea(trackingArea)
            }
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
            addTrackingArea(area)
            trackingArea = area
            // NB: A row that scrolls or appears under a still pointer gets no enter event, so it asks where the pointer is.
            if let window {
                let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
                setInside(visibleRect.contains(point))
            }
        }

        override func mouseEntered(with event: NSEvent) {
            setInside(true)
        }

        override func mouseExited(with event: NSEvent) {
            setInside(false)
        }

        private func setInside(_ inside: Bool) {
            guard inside != isInside else { return }
            isInside = inside
            onHover?(inside)
        }

        // Clicks go to the row under it, and so does the accessibility tree.
        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        override func isAccessibilityElement() -> Bool {
            false
        }

        func showMenu(for event: NSEvent) {
            NSMenu.popUpContextMenu(makeMenu(), with: event, for: self)
        }

        private func makeMenu() -> NSMenu {
            let menu = NSMenu()
            for item in menuItems {
                guard let action = item.action else {
                    menu.addItem(.separator())
                    continue
                }
                let menuItem = NSMenuItem(title: item.title, action: #selector(MenuAction.runAction), keyEquivalent: "")
                let target = MenuAction(action)
                menuItem.target = target
                menuItem.representedObject = target
                menu.addItem(menuItem)
            }
            return menu
        }
    }

    final class MenuAction: NSObject {
        let action: () -> Void

        init(_ action: @escaping () -> Void) {
            self.action = action
        }

        @objc func runAction() {
            action()
        }
    }
}

// A tab dragged from the sidebar: its view ID, marked as this app's, so that another window of the app can take the
// tab. Elsewhere it is the page's URL.
@MainActor
enum TabDragItem {
    private static let prefix = "ladybird-tab:\(ProcessInfo.processInfo.processIdentifier):"

    static func itemProvider(for tab: TabModel) -> NSItemProvider {
        let provider = NSItemProvider(object: "\(prefix)\(tab.id)" as NSString)
        if let url = tab.url {
            provider.registerObject(url as NSURL, visibility: .all)
        }
        return provider
    }

    // Where a drop goes: a place in the sidebar's list (after the tiles), or the pinned tiles.
    enum Destination {
        case list(Int)
        case tiles
    }

    static func receive(_ providers: [NSItemProvider], into window: WindowModel, at destination: Destination) {
        for provider in providers {
            if provider.canLoadObject(ofClass: NSString.self) {
                _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                    guard let text = object as? String else { return }
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { receive(text: text, into: window, at: destination) }
                    }
                }
            } else if provider.canLoadObject(ofClass: NSURL.self) {
                _ = provider.loadObject(ofClass: NSURL.self) { object, _ in
                    guard let url = object as? URL else { return }
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { open(url, in: window, at: destination) }
                    }
                }
            }
        }
    }

    private static func receive(text: String, into window: WindowModel, at destination: Destination) {
        if text.hasPrefix(prefix), let viewID = UInt64(text.dropFirst(prefix.count)) {
            guard let tab = BrowserController.shared.tab(withID: viewID) else { return }
            switch destination {
            case .list(let index):
                // A tile dragged onto the list is unpinned.
                if tab.isPinned, let source = BrowserController.shared.window(containingTab: tab) {
                    source.unpin(tab)
                }
                BrowserController.shared.move(tab, to: window, at: index + window.pinnedCount)
            case .tiles:
                // A tab dragged onto the tiles is pinned, from whichever window it was in.
                BrowserController.shared.move(tab, to: window)
                window.pin(tab)
            }
            return
        }
        if let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme != nil {
            open(url, in: window, at: destination)
        }
    }

    private static func open(_ url: URL, in window: WindowModel, at destination: Destination) {
        guard let tab = window.openNewTab(url: url, activate: true) else { return }
        switch destination {
        case .list(let index):
            window.moveTab(tab, toIndex: index + window.pinnedCount)
        case .tiles:
            window.pin(tab)
        }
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
            // NB: The app ends at launch when this happens (LadybirdApp.init), so a window never shows it.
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
            // Where the session store keeps the windows and tabs for the next launch (LAD-17).
            Text(verbatim: "Sessions: \(LBSession.databasePath ?? "in memory only")")
                .help(LBSession.databasePath ?? "in memory only")
                .accessibilityIdentifier("session-store")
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
            Text(tab.pinnedURL.map { "pinned \($0.absoluteString)" } ?? "not pinned")
                .accessibilityIdentifier("tab-pinned")
        }
    }
}

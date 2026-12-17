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


    // The margin around the page: none in full screen; none on the sidebar's side; and with the sidebar on the right, a
    // strip at the top for the window's buttons, which are on the left.
    private var pageCardInsets: EdgeInsets {
        if window.isPageFullscreen { return EdgeInsets() }
        let onRight = SidebarLayout.shared.isOnRight
        if SidebarLayout.shared.isPageEdgeToEdge {
            return EdgeInsets(top: onRight ? WindowModel.topRowHeight : 0, leading: 0, bottom: 0, trailing: 0)
        }
        let compact = window.usesCompactSidebar
        return EdgeInsets(top: onRight ? WindowModel.topRowHeight : 8, leading: onRight || compact ? 8 : 0, bottom: 8, trailing: !onRight || compact ? 8 : 0)
    }

    var body: some View {
        Group {
            if window.isPopup {
                PopupContent(tab: window.selectedTab, frameModel: frameModel)
                    .frame(minWidth: 100, minHeight: 100)
            } else {
                HStack(spacing: 0) {
                    // A page that went full screen fills the screen, without the sidebar. In compact mode, the sidebar
                    // is over the page instead (LAD-49).
                    if !window.isPageFullscreen, !window.usesCompactSidebar, !SidebarLayout.shared.isOnRight {
                        SidebarView(window: window, heartbeat: heartbeat, frameModel: frameModel)
                            .frame(width: SidebarLayout.shared.width)
                            .overlay(alignment: .trailing) { SidebarResizeHandle(onRight: false) }
                            .zIndex(1)
                    }

                    Group {
                        // The tabs of a split side by side (LAD-53); a page full screen fills the screen alone.
                        if let split = window.shownSplit, !window.isPageFullscreen {
                            SplitPages(window: window, split: split) { tab, isCurrent in
                                PageCard(tab: tab, window: window, frameModel: frameModel, onMouseDown: { window.select(tab) })
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .strokeBorder(Color.accentColor.opacity(isCurrent ? 0.8 : 0), lineWidth: 2)
                                            .allowsHitTesting(false)
                                    }
                                    .overlay(alignment: .topTrailing) {
                                        Button { window.removeFromSplit(tab) } label: {
                                            Image(systemName: "rectangle.split.2x1.slash")
                                                .font(.system(size: 11, weight: .medium))
                                                .padding(5)
                                                .background(.regularMaterial, in: Circle())
                                        }
                                        .buttonStyle(.borderless)
                                        .padding(6)
                                        .help("Remove from Split View")
                                        .accessibilityLabel("Remove from Split View")
                                        .accessibilityIdentifier("split-pane-close-button")
                                    }
                                    .accessibilityElement(children: .contain)
                                    .accessibilityLabel(tab.displayTitle)
                                    .accessibilityAddTraits(isCurrent ? .isSelected : [])
                                    .accessibilityIdentifier("split-pane")
                            }
                        } else {
                            PageCard(tab: window.selectedTab, window: window, frameModel: frameModel,
                                cornerRadius: window.isPageFullscreen || SidebarLayout.shared.isPageEdgeToEdge ? 0 : 10)
                        }
                    }
                    .padding(pageCardInsets)
                    // With no tab, the page's place is the window's colour to the window's edges, a little lighter than
                    // the sidebar beside it, as in Zen (LAD-65).
                    .background {
                        if window.selectedTab == nil, window.shownSplit == nil, !window.isPageFullscreen {
                            Color.white.opacity(0.1)
                                .ignoresSafeArea()
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }

                    // Tabs on the right (LAD-52).
                    if !window.isPageFullscreen, !window.usesCompactSidebar, SidebarLayout.shared.isOnRight {
                        SidebarView(window: window, heartbeat: heartbeat, frameModel: frameModel)
                            .frame(width: SidebarLayout.shared.width)
                            .overlay(alignment: .leading) { SidebarResizeHandle(onRight: true) }
                            .zIndex(1)
                    }
                }
                .overlay(alignment: SidebarLayout.shared.isOnRight ? .topTrailing : .topLeading) {
                    if window.usesCompactSidebar {
                        CompactSidebar(window: window, heartbeat: heartbeat, frameModel: frameModel)
                    }
                }
                .frame(minWidth: 640, minHeight: 400)
                .overlay(alignment: .top) {
                    ExclusiveAccessNotice(window: window)
                }
            }
        }
        // NB: A private window is purple, so it can't be taken for a normal one. A Space colours the window with its
        //     theme, and switching Spaces animates from one to the other.
        .background { SwipingThemeBackground(window: window) }
        .animation(.easeInOut(duration: 0.2), value: window.activeSpaceID)
        .ignoresSafeArea()
        // The title bar is hidden, but the Window menu, Mission Control and the Dock still show the window's title.
        .navigationTitle(windowTitle)
        // NB: Code outside SwiftUI, as AppKit menus, opens the app's own windows through this.
        .onAppear {
            AppWindows.opener = openWindow
            LaunchPreview.showOnce(in: window)
        }
        .focusedSceneValue(\.browserWindow, window)
        .background(WindowActivityObserver(window: window))
        // NB: A card too, not a sheet: AppKit won't quit while a window has a sheet, and ⌘Q must still quit.
        .overlay {
            if let request = window.bookmarkEditor {
                ZStack {
                    Color.black.opacity(0.3)
                        .onTapGesture { window.bookmarkEditor = nil }
                    BookmarkEditor(request: request) { window.bookmarkEditor = nil }
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                        .shadow(radius: 20)
                        .onExitCommand { window.bookmarkEditor = nil }
                        .accessibilityAction(.escape) { window.bookmarkEditor = nil }
                }
                .id(request.id)
            }
        }
        // Adding or editing a container (LAD-27): a card too.
        .overlay {
            if let request = window.containerEditor {
                ZStack {
                    Color.black.opacity(0.3)
                        .onTapGesture { window.containerEditor = nil }
                    ContainerEditor(request: request) { window.containerEditor = nil }
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                        .shadow(radius: 20)
                        .onExitCommand { window.containerEditor = nil }
                        .accessibilityAction(.escape) { window.containerEditor = nil }
                }
                .id(request.id)
            }
        }
        // Importing from another browser (LAD-20): a card, as the bookmark editor is.
        .overlay {
            if window.isShowingImporter {
                ZStack {
                    Color.black.opacity(0.3)
                        .accessibilityHidden(true)
                    ImportView(window: window)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                        .shadow(radius: 20)
                }
            }
        }
        // The command bar (LAD-55), over the page and the sidebar both, so it is the same in compact mode.
        .overlay(alignment: .top) {
            if window.commandBarTarget != nil, !WelcomeModel.shared.isShowing(in: window) {
                // Its top at 22% of the way down, 652 wide or 774 on a wide window, as Ardia's (LAD-58). The list hangs
                // below it, so the field never moves. It opens and closes without motion.
                GeometryReader { geometry in
                    ZStack(alignment: .top) {
                        // The window dims a little behind the bar, as in the design (LAD-67); a click outside the bar closes it.
                        // NB: With no tab there is no page to dim, and the bar is alone on the window's colour, as Zen's.
                        Color.black.opacity(window.selectedTab == nil ? 0 : 0.22)
                            .contentShape(Rectangle())
                            .onTapGesture { window.clickedOutsideCommandBar() }
                            .accessibilityHidden(true)
                        // NB: In the middle of the page's place, not of the window: on a narrow window its end lay over the
                        //     sidebar and the selected tab's row. No wider than the room there.
                        let sidebar: CGFloat = window.isPageFullscreen || window.usesCompactSidebar ? 0 : SidebarLayout.shared.width
                        let room = geometry.size.width - sidebar - 32
                        CommandBar(window: window, width: min(geometry.size.width >= 1700 ? 774 : 652, max(room, 360)))
                            .padding(.top, (geometry.size.height * 0.22).rounded())
                            .padding(SidebarLayout.shared.isOnRight ? .trailing : .leading, sidebar)
                    }
                }
                // NB: Measured from the window's top, title bar and all.
                .ignoresSafeArea()
                .transition(.identity)
                .transaction { $0.animation = nil }
            }
        }
        // The welcome on first launch (LAD-59), over everything.
        .overlay {
            if WelcomeModel.shared.isShowing(in: window) {
                WelcomeOverlay(window: window)
                    // NB: The whole window, the title bar's strip too, with only the traffic lights above it.
                    .ignoresSafeArea()
                    // The welcome is Spinne's own, in its own lilac, whatever the first Space's colour.
                    .environment(\.spinneTone, nil)
            }
        }
        // Moving a tab into another container reopens it there (LAD-54), so the user agrees first.
        .alert(
            "Reopen the tab in “\(window.spaces.first { $0.id == window.containerMoveRequest?.spaceID }?.name ?? "")”?",
            isPresented: Binding(get: { window.containerMoveRequest != nil }, set: { if !$0 { window.containerMoveRequest = nil } })
        ) {
            Button("Reopen") {
                if let request = window.containerMoveRequest, let tab = window.tabs.first(where: { $0.id == request.tabID }) {
                    window.reopen(tab, inSpace: request.spaceID)
                }
                window.containerMoveRequest = nil
            }
            .accessibilityIdentifier("container-move-confirm-button")
            Button("Cancel", role: .cancel) { window.containerMoveRequest = nil }
                .accessibilityIdentifier("container-move-cancel-button")
        } message: {
            Text("That Space keeps its sites apart, so the page reloads there, without this tab’s history, and you may need to sign in again.")
        }
        // Removing a container (LAD-27) deletes what it kept, so the user agrees first.
        .alert(
            "Remove “\(ContainerStore.shared.container(window.containerPendingRemoval)?.name ?? "")”?",
            isPresented: Binding(get: { window.containerPendingRemoval != nil }, set: { if !$0 { window.containerPendingRemoval = nil } })
        ) {
            Button("Remove", role: .destructive) {
                if let containerID = window.containerPendingRemoval {
                    ContainerStore.shared.remove(containerID)
                }
                window.containerPendingRemoval = nil
            }
            .accessibilityIdentifier("remove-container-confirm-button")
            Button("Cancel", role: .cancel) { window.containerPendingRemoval = nil }
                .accessibilityIdentifier("remove-container-cancel-button")
        } message: {
            let count = window.containerPendingRemoval.map { ContainerStore.shared.tabCount(in: $0) } ?? 0
            if count == 0 {
                Text("The cookies and site data it kept are deleted, so its sites are signed out. This can’t be undone.")
            } else {
                Text("Its \(count == 1 ? "tab closes" : "\(count) tabs close") for good, and the cookies and site data it kept are deleted, so its sites are signed out. This can’t be undone.")
            }
        }
        .alert(
            "Delete “\(window.spaces.first { $0.id == window.spacePendingDeletion }?.name ?? "")”?",
            isPresented: Binding(get: { window.spacePendingDeletion != nil }, set: { if !$0 { window.spacePendingDeletion = nil } })
        ) {
            Button("Delete", role: .destructive) {
                if let spaceID = window.spacePendingDeletion {
                    window.deleteSpace(spaceID)
                }
            }
            .accessibilityIdentifier("delete-space-confirm-button")
            Button("Cancel", role: .cancel) { window.spacePendingDeletion = nil }
                .accessibilityIdentifier("delete-space-cancel-button")
        } message: {
            let count = window.spacePendingDeletion.map { window.tabCountEverywhere(inSpace: $0) } ?? 0
            let isSeparate = window.spacePendingDeletion.flatMap { id in window.spaces.first { $0.id == id } }?.keepsSitesApart ?? false
            // NB: A separate Space's cookies and site data go with it (LAD-26), so its tabs could come back signed out.
            if isSeparate {
                Text("Its \(count == 1 ? "tab closes" : "\(count) tabs close"), and the cookies and site data it kept apart are deleted. Reopen Closed Tab brings \(count == 1 ? "the tab" : "the tabs") back, signed out.")
            } else {
                Text("Its \(count == 1 ? "tab closes" : "\(count) tabs close"). Reopen Closed Tab brings \(count == 1 ? "it" : "them") back.")
            }
        }
        .onAppear {
            LBEnvironment.startHeartbeat(withInterval: 1) { count in
                heartbeat = count
            }
            BrowserController.shared.openWindow = { openWindow(id: "browser") }
            // NB: A window opened for tabs (⌘N, a popup, a tab moved out) starts with them.
            BrowserController.shared.register(window)
            openInitialTabs()
            // NB: After the window knows whether it is private, which a private launch decides in openInitialTabs().
            WelcomeModel.shared.windowAppeared(window)
            // NB: Sent once the window shows what it starts out with, as the Qt frontend does after opening its windows.
            LBHub.notifyUIDidStart()
        }
        .onDisappear {
            // A closed window's pages must stop running, even if SwiftUI holds on to this view's state.
            window.windowDidClose()
        }
        // Spinne's own pages and panels in the window are toned with its Space's colour, as the frame around them is.
        // NB: Not a private window's, which is Spinne's own purple already.
        .environment(\.spinneTone, window.isPrivate ? nil : SpinneTone(window.shownTheme.shownColors(dark: false)[1]))
    }

    // As the Qt frontend titles its windows, a private one says so.
    private var windowTitle: String {
        let title = window.selectedTab?.displayTitle ?? "Spinne"
        return window.isPrivate ? "\(title) (Private)" : title
    }

    // The first window opens a tab for each URL the app was launched with, and shows the first, as the Qt frontend
    // does. Until the profile's first run is complete, the Hub puts upstream's about:welcome first, or makes it the only
    // URL; Spinne welcomes the user in a flow of its own over the window (LAD-59), so that tab is left out.
    private func openInitialTabs() {
        struct Once { @MainActor static var done = false }
        guard window.tabs.isEmpty else { return }
        // Every later window (⌘N) opens with no tab, as the first does with nothing to bring back.
        guard !Once.done else { return }
        Once.done = true
        // NB: --new-window --private makes the first window private.
        window.isPrivate = LBHub.initialWindowIsPrivate
        var urls = LBHub.initialURLs
        // NB: A launch given only about:welcome asked for it, and gets it.
        if LBHub.initialURLsWereGiven {
            if urls.count > 1, urls.first?.absoluteString == "about:welcome" {
                urls.removeFirst()
            }
        } else {
            urls.removeAll { $0.absoluteString == "about:welcome" }
        }
        BrowserController.log("first window: private \(window.isPrivate), launch URLs \(urls.count), given \(LBHub.initialURLsWereGiven), tabs \(window.tabs.count)")

        // The windows the last run left open come back (LAD-17). They replace the start page, so only URLs the launch was
        // given open with them, in the frontmost. A private first window stays as asked, and they open beside it.
        let plan = LBSession.takeLaunchPlan()
        BrowserController.log("first window: session windows to restore \(plan.count), into this one \(!window.isPrivate)")
        SidebarStore.shared.launchRestores(windowIDs: plan.map(\.sessionWindowID), tabIDs: plan.flatMap { $0.tabs.map(\.sessionTabID) })
        if !plan.isEmpty {
            let givenURLs = !window.isPrivate && LBHub.initialURLsWereGiven ? urls : []
            if window.isPrivate {
                BrowserController.shared.launchFrontWindow = window
            }
            BrowserController.shared.restore(plan, into: window.isPrivate ? nil : window, urls: givenURLs)
            if !window.isPrivate {
                return
            }
        }
        if !window.isPrivate {
            window.unexpectedlyClosedUnitIDs = LBSession.unexpectedlyClosedUnitIDs().map(\.int64Value)
            // NB: No window comes back, as after a quit with no tab open: the user's Spaces do all the same.
            if plan.isEmpty {
                window.startWithSpacesOfLastRun()
            }
        }

        BrowserController.log("first window: opening \(urls.count) launch tabs, private \(window.isPrivate)")
        for (index, url) in urls.enumerated() {
            window.openNewTab(url: url, activate: index == 0)
        }
        BrowserController.log("first window: has \(window.tabs.count) tabs, shows one \(window.selectedTab != nil), has an NSWindow \(window.nsWindow != nil)")
        // NB: A launch with no tab to bring back and no address opens the window as it is with no tab: no new tab, and
        //     no command bar asking for one.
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
    let window: WindowModel
    let frameModel: PageFrameModel
    var cornerRadius: CGFloat = 10
    var onMouseDown: (() -> Void)?

    var body: some View {
        ZStack {
            // NB: Under one of Spinne's own pages the engine's page of the same address is loaded but not shown.
            // NB: Nor does it take keys there, or with no tab: see LBPageView's inert.
            PageView(tab: tab, frameModel: frameModel, cornerRadius: cornerRadius, isInert: tab == nil || tab?.nativePage != nil, onMouseDown: onMouseDown)
                // Back in use, the page has the keyboard again if nothing else wants it.
                .onChange(of: tab == nil || tab?.nativePage != nil) { _, inert in
                    if !inert { window.givePageKeyboardIfUnclaimed() }
                }
                .opacity(tab == nil || tab?.nativePage != nil ? 0 : 1)
                .allowsHitTesting(tab != nil && tab?.nativePage == nil)
                // NB: Nor read by assistive apps, which would find two Settings.
                .accessibilityHidden(tab?.nativePage != nil)
            if tab == nil {
                EmptyPage()
            }
            if let tab, let page = tab.nativePage, !tab.showsCrashScreen {
                NativePageView(page: page, window: window)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("native-page-\(page.rawValue)")
            }
            // What the page asks of the user shows over it, and only while its tab is shown.
            if let tab, tab.showsCrashScreen {
                CrashScreen(tab: tab)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
            if let tab, !tab.showsCrashScreen, let frame = tab.screenshotFrame {
                ScreenshotSelection(tab: tab, frame: frame)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                    .zIndex(3)
            }
            if let tab, !tab.showsCrashScreen {
                if let confirmation = tab.externalURLConfirmation {
                    ExternalURLConfirmationCard(tab: tab, confirmation: confirmation)
                        .id(confirmation.id)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .zIndex(2)
                }
                if let prompt = tab.passkeyPrompt {
                    PasskeyPromptCard(tab: tab, prompt: prompt)
                        .id(prompt.stepID)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .zIndex(1)
                } else if let prompt = tab.permissionPrompt {
                    PermissionPromptCard(tab: tab, prompt: prompt)
                        .id(ObjectIdentifier(prompt))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .zIndex(1)
                }
                // The password manager (LAD-56): the fill menu under the field the user reached, the offer to save at
                // the top.
                if let fill = tab.passwordFill {
                    PasswordFillMenu(tab: tab, fill: fill)
                        .offset(x: max(0, fill.fieldRect.minX), y: max(0, fill.fieldRect.maxY + 4))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .zIndex(4)
                }
                if let message = tab.validationMessage {
                    ValidationBubble(message: message.text)
                        .id(message.id)
                        .offset(x: max(0, message.position.x), y: max(0, message.position.y))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                        .zIndex(4)
                }
                if tab.asksToPaste {
                    PasteRequestCard(tab: tab)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .zIndex(2)
                }
                if let offer = tab.passwordOffer {
                    PasswordSaveCard(tab: tab, offer: offer)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .zIndex(2)
                }
                if tab.isFindBarOpen {
                    FindBar(tab: tab, window: window)
                        .id(tab.id)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                }
                PageOverlay(tab: tab, window: window)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                if let link = tab.hoveredLink, !window.isPageFullscreen {
                    LinkStatus(link: link)
                        .padding(6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                        .allowsHitTesting(false)
                        .zIndex(5)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The Debug menu's tab performance monitor, under the page (LAD-45).
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if DebugModel.shared.showsTabPerformanceMonitor, let tab, let text = tab.performanceStatsText {
                PerformanceMonitor(text: text, note: tab.performanceStatsNote)
                    .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: cornerRadius, bottomTrailingRadius: cornerRadius, style: .continuous))
            }
        }
        // The bars at the top of the page take room from it, rather than covering it.
        .safeAreaInset(edge: .top, spacing: 0) {
            NotificationBars()
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: cornerRadius, topTrailingRadius: cornerRadius, style: .continuous))
        }
        // NB: The page view clips itself to its rounded corners. The shadow goes on a shape behind it, as a shadow of
        //     the page view would be clipped with it.
        .background {
            // NB: No card without a tab: the window's colour is in the page's place (LAD-65).
            if tab != nil {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color(nsColor: .windowBackgroundColor))
                    .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
            }
        }
    }
}

// What the page's place shows while the window has no tab: nothing, as in Zen. The window's colour is there, a little
// lighter than the sidebar's (see BrowserWindowView), and assistive apps are told how to start.
private struct EmptyPage: View {
    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement()
            .accessibilityLabel("Press ⌘T to open a new tab")
            .accessibilityIdentifier("no-tab-hint")
    }
}

// Why a form wasn't sent ("Please fill out this field."), by the field to fix, as the system's tooltip shows it in the
// Qt frontend.
private struct ValidationBubble: View {
    let message: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            // NB: As wide as the message needs, wrapping past 260 points.
            WidthLimit(maxWidth: 260) {
                Text(verbatim: message)
                    .font(.system(size: 12))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("validation-message")
    }
}

// Its content as wide as it needs, but no wider than maxWidth, wrapping as text does; unlike .frame(maxWidth:), which
// takes all the width it is offered up to its limit.
private struct WidthLimit: Layout {
    let maxWidth: CGFloat

    private func proposal(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: min(proposal.width ?? maxWidth, maxWidth), height: nil)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(self.proposal(proposal)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: self.proposal(proposal))
    }
}

// Where the link under the pointer goes, at the foot of the page, as every browser shows it.
private struct LinkStatus: View {
    let link: String

    var body: some View {
        GeometryReader { proxy in
            // NB: On a ground of its own, not a material: over a page's text, the material left the address unreadable.
            Text(link)
                .font(.system(size: 11.5))
                .foregroundStyle(Spinne.ink2)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Spinne.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Spinne.rule))
                .shadow(color: .black.opacity(0.14), radius: 4, y: 1)
                .frame(maxWidth: proxy.size.width * 0.6, alignment: .leading)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("link-status")
    }
}

// Says what the site has as it goes full screen or takes the pointer, and how to get it back, as the Qt frontend's
// ExclusiveAccessToast, for a few seconds.
private struct ExclusiveAccessNotice: View {
    let window: WindowModel
    @State private var isShown = false
    @State private var hideTask: Task<Void, Never>?

    private var host: String? {
        if let host = window.selectedTab?.pointerLockHost { return host }
        guard window.isPageFullscreen else { return nil }
        return window.selectedTab?.url?.host()
    }

    private var hasPointer: Bool { window.selectedTab?.pointerLockHost != nil }

    private var message: String {
        switch (window.isPageFullscreen, hasPointer) {
        case (true, true): host.map { "\($0) is full screen and has control of your pointer" } ?? "This page is full screen and has control of your pointer"
        case (false, true): host.map { "\($0) has control of your pointer" } ?? "This page has control of your pointer"
        default: host.map { "\($0) is now full screen" } ?? "Full screen"
        }
    }

    var body: some View {
        Group {
            if isShown && (window.isPageFullscreen || hasPointer) {
                HStack(spacing: 10) {
                    Text(verbatim: message)
                    Divider().frame(height: 14)
                    Text(hasPointer && !window.isPageFullscreen ? "Press Esc to show your cursor" : "Press Esc to exit")
                        .foregroundStyle(.secondary)
                }
                .font(.system(size: 13))
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .shadow(radius: 8)
                .padding(.top, 24)
                .transition(.move(edge: .top).combined(with: .opacity))
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("exclusive-access-notice")
            }
        }
        .animation(.easeInOut(duration: 0.25), value: isShown)
        .onChange(of: window.accessNoticeCount) {
            isShown = true
            hideTask?.cancel()
            hideTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(4))
                if !Task.isCancelled { isShown = false }
            }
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
        private var fullScreenObservers: [NSObjectProtocol] = []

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
            model?.updateWindowButtons()
            // NB: The window's first layout comes after this, as does any AppKit makes later, for whatever reason: the
            //     buttons and their title bar say when their frames change, and are put back on the top row's middle.
            DispatchQueue.main.async { [weak self] in self?.model?.positionWindowButtons() }
            // Each button, and every view it's in up to the title bar's container: zoom's may not be close's.
            var titlebarViews: [NSView] = []
            for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                var view: NSView? = window.standardWindowButton(kind)
                for _ in 0..<3 {
                    guard let shown = view, shown !== window.contentView else { break }
                    if !titlebarViews.contains(where: { $0 === shown }) { titlebarViews.append(shown) }
                    view = shown.superview
                }
            }
            for view in titlebarViews {
                view.postsFrameChangedNotifications = true
                geometryObservers.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: view, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.model?.positionWindowButtons()
                        // NB: AppKit may lay out the last of the buttons after the change it said, so once more a turn on.
                        DispatchQueue.main.async { self?.model?.positionWindowButtons() }
                    }
                })
            }
            if let closeButton = window.standardWindowButton(.closeButton) {
                closeButton.target = self
                closeButton.action = #selector(closeButtonPressed(_:))
            }
            fullScreenObservers = [
                NotificationCenter.default.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.model?.windowDidEnterFullScreen() }
                },
                NotificationCenter.default.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.model?.windowDidExitFullScreen() }
                },
            ]
            observer = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let model = self?.model else { return }
                    BrowserController.shared.windowDidBecomeActive(model)
                }
            }
            // The session store keeps where the window is, for the next launch.
            geometryObservers += [NSWindow.didMoveNotification, NSWindow.didResizeNotification].map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.model?.recordGeometry()
                        self?.model?.positionWindowButtons()
                    }
                }
            }
            // AppKit lays the title bar out again on these too, putting the window's buttons back at its top.
            geometryObservers += [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.didExitFullScreenNotification,
                NSWindow.didEndLiveResizeNotification, NSWindow.didDeminiaturizeNotification, NSWindow.didChangeScreenNotification,
                NSWindow.didChangeBackingPropertiesNotification].map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.model?.positionWindowButtons()
                        // NB: And once more after AppKit's own layout of the change, which can come a turn later.
                        DispatchQueue.main.async { self?.model?.positionWindowButtons() }
                    }
                }
            }
        }
    }
}

// The sidebar in compact mode (LAD-49): out of sight to the left of the window until the pointer reaches the window's left
// edge, or its top left corner where the window's buttons are, or the keyboard goes to the address field; then over the
// page, until nothing keeps it out. It stays in the window while out of sight, so that ⌘L and ⌘T find its address field.
private struct CompactSidebar: View {
    let window: WindowModel
    let heartbeat: Int
    let frameModel: PageFrameModel

    private var onRight: Bool { SidebarLayout.shared.isOnRight }

    var body: some View {
        ZStack(alignment: onRight ? .topTrailing : .topLeading) {
            // The edges that bring the sidebar out: the window's edge on the sidebar's side, and the top of that corner.
            Color.clear
                .frame(width: 8)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .onHover { window.edgeIsHovered = $0 }
                .accessibilityHidden(true)
            Color.clear
                .frame(width: 100, height: 8)
                .contentShape(Rectangle())
                .onHover { window.edgeIsHovered = $0 }
                .accessibilityHidden(true)
            SidebarView(window: window, heartbeat: heartbeat, frameModel: frameModel)
                .frame(width: SidebarLayout.shared.width)
                .frame(maxHeight: .infinity)
                .background { SwipingThemeBackground(window: window) }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .shadow(color: .black.opacity(0.3), radius: 12, x: onRight ? -2 : 2)
                .padding(6)
                .onHover { window.sidebarIsHovered = $0 }
                .offset(x: window.isSidebarPeeking ? 0 : (onRight ? 1 : -1) * (SidebarLayout.shared.width + 30))
                .allowsHitTesting(window.isSidebarPeeking)
                .accessibilityHidden(!window.isSidebarPeeking)
                .accessibilityIdentifier("compact-sidebar")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: onRight ? .topTrailing : .topLeading)
        .animation(.easeOut(duration: 0.18), value: window.isSidebarPeeking)
        // NB: The rows slide in under a still pointer, and each one the pointer was over on the way stayed lit.
        .onChange(of: window.isSidebarPeeking) { _, _ in
            for delay in [0.1, 0.3] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { RowMouseView.TrackingView.checkAllStillInside() }
            }
        }
    }
}

// The sidebar's inner edge, which drags to make it wider or narrower: a thin strip in the sidebar's own margin.
private struct SidebarResizeHandle: View {
    let onRight: Bool
    @State private var widthAtStart: CGFloat?
    @State private var isHovered = false

    var body: some View {
        Capsule()
            .fill(.white.opacity(isHovered || widthAtStart != nil ? 0.35 : 0))
            .frame(width: 3)
            .padding(.vertical, 60)
            .frame(width: 8)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { hovering in
                isHovered = hovering
                if hovering { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { drag in
                    let start = widthAtStart ?? SidebarLayout.shared.width
                    widthAtStart = start
                    let wanted = start + (onRight ? -1 : 1) * drag.translation.width
                    SidebarLayout.shared.width = min(max(wanted, SidebarLayout.widthRange.lowerBound), SidebarLayout.widthRange.upperBound)
                }
                .onEnded { _ in
                    widthAtStart = nil
                    SidebarLayout.shared.keepWidth()
                })
            .animation(.easeOut(duration: 0.12), value: isHovered)
            .accessibilityHidden(true)
    }
}

private struct SidebarView: View {
    let window: WindowModel
    let heartbeat: Int
    let frameModel: PageFrameModel
    @State private var address = ""
    @FocusState private var addressIsFocused: Bool
    @State private var suggestions = AddressSuggestions()
    // The text the app put in the field, rather than the user: no edit, so the omnibox isn't told of it.
    @State private var addressSetByApp = ""
    // The field took the keyboard without SwiftUI's focus following, as when an assistive app focuses it, and the user's
    // first edit tells of it: editing starts from what they typed, not from the tab's address.
    @State private var addressFocusFollowsEdit = false

    private var tab: TabModel? { window.selectedTab }
    @State private var fieldIsHovered = false
    // A new tab is being typed in this field. While the command bar has it instead, the field goes on showing the page
    // behind the bar: its lock and its site, not a plus beside them.
    private var composesHere: Bool { window.isComposingNewTab && window.commandBarTarget == nil }

    private var isCreatingSpace: Bool { window.creatingSpaceID != nil && window.creatingSpaceID == window.activeSpaceID || editedSpace != nil }
    // The Space being edited, in the sidebar in place of its tabs (LAD-68), as New Space's setup is.
    private var editedSpace: Space? {
        guard let id = window.editingSpaceID, id == window.activeSpaceID else { return nil }
        return window.spaces.first { $0.id == id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // The sidebar's button at the left, after the window's close, minimize and zoom buttons when they're over the
            // sidebar; the page's controls at the right, evenly apart, as in Zen and Ardia.
            HStack(spacing: 4) {
                if window.windowButtonsOverSidebar {
                    Color.clear.frame(width: 60, height: 1).accessibilityHidden(true)
                }
                Button { SidebarLayout.shared.toggle() } label: {
                    Image(systemName: "sidebar.left")
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(.white.opacity(0.75))
                .help(SidebarLayout.shared.isCompact ? "Keep the Sidebar Open (⌘S)" : "Hide the Sidebar (⌘S)")
                .accessibilityLabel("Compact Mode")
                .accessibilityValue(SidebarLayout.shared.isCompact ? "on" : "off")
                .accessibilityIdentifier("compact-mode-button")
                Spacer(minLength: 4)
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
                // The page's controls, 30 pt from one to the next, the last at the address field's right edge.
                Button { tab?.goBack() } label: { Image(systemName: "arrow.left").frame(width: 26, height: 26).contentShape(Rectangle()) }
                    .disabled(!(tab?.canGoBack ?? false))
                    .foregroundStyle(.white.opacity((tab?.canGoBack ?? false) ? 0.85 : 0.35))
                    .accessibilityLabel("Back")
                    .help("Back")
                    .accessibilityIdentifier("tab-back")
                Button { tab?.goForward() } label: { Image(systemName: "arrow.right").frame(width: 26, height: 26).contentShape(Rectangle()) }
                    .disabled(!(tab?.canGoForward ?? false))
                    .foregroundStyle(.white.opacity((tab?.canGoForward ?? false) ? 0.85 : 0.35))
                    .accessibilityLabel("Forward")
                    .help("Forward")
                    .accessibilityIdentifier("tab-forward")
                Button {
                    if tab?.isLoading ?? false { tab?.stopLoading() } else { tab?.reload() }
                } label: {
                    Image(systemName: (tab?.isLoading ?? false) ? "xmark" : "arrow.clockwise")
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(.white.opacity(0.85))
                // NB: Without a label, VoiceOver reads the symbol's name ("Close" for the stop symbol).
                .accessibilityLabel((tab?.isLoading ?? false) ? "Stop" : "Reload")
                .help((tab?.isLoading ?? false) ? "Stop" : "Reload")
                .accessibilityIdentifier("tab-reload")
                .disabled(tab == nil)
            }
            .buttonStyle(SidebarButtonStyle())
            // Thin, as Zen's (the user's choice).
            .font(.system(size: 14, weight: .regular))
            // NB: Room above and below, in full screen too: the window's buttons are on its middle (positionWindowButtons).
            .frame(height: WindowModel.topRowHeight)
            .contentShape(Rectangle())
            .contextMenu { SidebarMenu(window: window) }
            // NB: The context menu's Edit Theme, for VoiceOver and other assistive apps, which don't see SwiftUI's context
            //     menus.
            .accessibilityElement(children: .contain)
            .accessibilityAction(named: "Edit Theme") { window.startEditingTheme() }
            .accessibilityIdentifier("sidebar-top-row")
            // The sidebar's Edit Theme: the same theme picker as a new Space's, beside the sidebar. The window shows the
            // theme as it changes; a click outside keeps it, and Escape puts the old one back.
            // NB: It opens from where the right click was whose menu asked for it, as Zen's does, and from this row's end
            //     when it was asked for another way. A point of the window, so its anchor is a view put there.
            .overlay {
                GeometryReader { geometry in
                    let frame = geometry.frame(in: .global)
                    let onRight = SidebarLayout.shared.isOnRight
                    let point = window.themePickerAnchor.map { CGPoint(x: $0.x - frame.minX, y: $0.y - frame.minY) }
                        ?? CGPoint(x: onRight ? 1 : frame.width - 1, y: frame.height / 2)
                    Color.clear
                        .frame(width: 2, height: 2)
                        .position(point)
                        .popover(isPresented: Binding(get: { window.editingThemeSpaceID != nil }, set: { if !$0 { window.finishEditingTheme() } }),
                            arrowEdge: onRight ? .leading : .trailing) {
                            ThemePicker(theme: Binding(get: { window.previewTheme ?? window.activeSpace.theme }, set: { window.previewTheme = $0 }))
                        }
                }
            }

            HStack(spacing: 6) {
                if composesHere, let container = window.composingContainer {
                    // A new tab for a container (LAD-27): the container's badge, where the plus is.
                    ContainerBadge(color: container.color, icon: container.icon, size: 16)
                        .help(container.name)
                } else if composesHere || tab == nil {
                    // NB: With no tab the field is where a search starts, as Zen's: a glass, and no page's star.
                    Image(systemName: composesHere ? "plus" : "magnifyingglass")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.6))
                        .frame(width: 16, height: 16)
                        .accessibilityHidden(true)
                } else {
                    SiteSettingsButton(tab: tab)
                }
                TextField("Search or enter address", text: $address, prompt: Text("Search or enter address").foregroundStyle(.white.opacity(0.55)))
                    .textFieldStyle(.plain)
                    .foregroundStyle(.white)
                    .focused($addressIsFocused)
                    .accessibilityIdentifier("address-field")
                    // NB: Return from the keyboard goes to the omnibox before this (see AddressSuggestions); this is
                    //     for an assistive app's confirm.
                    .onSubmit {
                        if suggestions.isAvailable {
                            suggestions.returnPressed()
                        } else {
                            submit(address)
                        }
                    }
                    .onExitCommand {
                        addressIsFocused = false
                    }
                    .accessibilityAction(.escape) {
                        addressIsFocused = false
                    }
                    .onChange(of: address) { _, text in
                        // NB: Not while an input method composes, as after a dead key: the text isn't the user's yet.
                        guard text != addressSetByApp, !addressIsComposing else { return }
                        guard addressIsFocused else {
                            if addressEditorIsActive {
                                AddressSuggestions.log("sidebar field edited before its focus followed")
                                addressFocusFollowsEdit = true
                                addressIsFocused = true
                            }
                            return
                        }
                        suggestions.textEdited(text, cursorAtEnd: addressCursorIsAtEnd)
                    }
                if !composesHere, !addressIsFocused {
                    // The container the tab is in (LAD-27), as the label in Zen's address field: its badge here, as
                    // the field is narrow, and its name for the pointer and for assistive apps.
                    if let container = ContainerStore.shared.container(tab?.containerID) {
                        ContainerBadge(color: container.color, icon: container.icon, size: 18)
                            .help("Container: \(container.name)")
                            .accessibilityHidden(false)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Container: \(container.name)")
                            .accessibilityIdentifier("address-container-badge")
                    }
                    if let tab, tab.contentBlockingState != .unavailable {
                        ContentBlockingButton(tab: tab)
                    }
                    if let tab, tab.translationOffered {
                        TranslateButton(tab: tab)
                    }
                    // NB: Not on one of Spinne's own pages, which aren't for bookmarking.
                    if let tab, tab.nativePage == nil {
                        BookmarkStar(window: window, tab: tab)
                    }
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(.white.opacity(composesHere || addressIsFocused ? 0.2 : (fieldIsHovered ? 0.16 : 0.12)), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .onHover { fieldIsHovered = $0 }
            .animation(.easeOut(duration: 0.12), value: fieldIsHovered)
            // The suggestions show over what is under the field.
            .overlay(alignment: .topLeading) {
                if suggestions.isVisible, addressIsFocused {
                    AddressSuggestionList(suggestions: suggestions)
                        .offset(y: 38)
                }
            }
            .zIndex(1)
            .onAppear {
                suggestions.onShowText = { text, selectionStart in
                    // NB: Setting the text would end a composition the user is in the middle of.
                    guard !addressIsComposing else { return }
                    guard let editor = window.nsWindow?.firstResponder as? NSTextView, addressIsFocused || addressEditorIsActive else {
                        AddressSuggestions.log("sidebar sets its text: editor \(window.nsWindow?.firstResponder is NSTextView), focused \(addressIsFocused)")
                        setAddress(text)
                        return
                    }
                    // NB: What the editor then tells the binding is the app's, not the user's.
                    if let shownText = AddressSuggestions.show(text, selectionStart: selectionStart, in: editor) {
                        addressSetByApp = shownText
                    }
                }
                suggestions.onCommit = { text, url in
                    submit(url?.absoluteString ?? text)
                }
            }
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
            .onChange(of: addressIsFocused) { _, focused in window.addressIsFocused = focused }
            .onChange(of: addressIsFocused) { _, isFocused in
                if isFocused {
                    // The sidebar's field takes over from the command bar, composing the same new tab if it was.
                    window.closeCommandBar(focusingPage: false, keepsComposing: true)
                    let followsEdit = addressFocusFollowsEdit
                    addressFocusFollowsEdit = false
                    if !window.isComposingNewTab, !followsEdit {
                        setAddress(editableURL)
                    }
                    suggestions.beginEditing(address, isPrivate: window.isPrivate, window: window.nsWindow)
                    if followsEdit {
                        suggestions.textEdited(address, cursorAtEnd: addressCursorIsAtEnd)
                    }
                } else {
                    suggestions.endEditing()
                    // NB: Not while the command bar is open for a new tab, as the keyboard leaving here for it does.
                    if window.commandBarTarget == nil {
                        window.isComposingNewTab = false
                    }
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

            if !window.isPrivate {
                SpaceSwitcher(window: window)
            } else {
                // NB: A private window has no Spaces, but its bookmarks and downloads.
                HStack(spacing: 4) {
                    Spacer(minLength: 0)
                    BookmarksButton(window: window)
                    DownloadsButton(window: window)
                }
                .frame(height: 30)
            }

            // For development and the tester's checks: launch with -LadybirdShowEngineStatus YES to show it.
            if UserDefaults.standard.bool(forKey: "LadybirdShowEngineStatus") {
                // NB: It scrolls, in what room the tab list leaves it: in a short window, the list and the Space buttons
                //     overlapped it, and rows the list couldn't show had nothing behind them for assistive apps.
                ScrollView {
                    EngineStatusPanel(tab: tab, window: window, heartbeat: heartbeat, frameModel: frameModel)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 40, maxHeight: 220)
                .layoutPriority(-1)
                .padding(.bottom, 10)
            }
        }
        .padding(.horizontal, 10)
        // A new Space is set up in the sidebar itself (LAD-63), over its usual content.
        .opacity(isCreatingSpace ? 0 : 1)
        .allowsHitTesting(!isCreatingSpace)
        .accessibilityHidden(isCreatingSpace)
        .overlay {
            if isCreatingSpace {
                // Only the form, below the window's buttons, with the Space thread at the foot, where the new Space is the
                // white bead (LAD-68): the pins, the address field and the tabs belong to Spaces that exist.
                VStack(spacing: 10) {
                    if let editedSpace {
                        SpaceEditor(window: window, space: editedSpace)
                            .id("\(editedSpace.id)-\(window.spaceEditorSession)")
                    } else {
                        CreateSpaceForm(window: window)
                            .id(window.creatingSpaceID)
                    }
                    SpaceSwitcher(window: window)
                }
                .padding(.top, 38)
                .padding(.horizontal, 10)
                .transition(.opacity)
            }
        }
        .animation(.spring(duration: 0.25, bounce: 0), value: isCreatingSpace)
        .background(SidebarSwipeView(window: window))
    }

    private func setAddress(_ text: String) {
        addressSetByApp = text
        address = text
    }

    // Whether an input method is composing in the field, as after a dead key.
    private var addressIsComposing: Bool {
        (window.nsWindow?.firstResponder as? NSTextView)?.hasMarkedText() ?? false
    }

    // Whether the keyboard is in this field, whatever SwiftUI's focus says: an assistive app can focus it without that.
    private var addressEditorIsActive: Bool {
        guard let editor = window.nsWindow?.firstResponder as? NSTextView, let field = editor.delegate as? NSTextField else { return false }
        return field.accessibilityIdentifier() == "address-field"
    }

    // Whether the caret is at the end of the field, or what is selected reaches it, as an inline completion does.
    private var addressCursorIsAtEnd: Bool {
        guard let editor = window.nsWindow?.firstResponder as? NSTextView else { return true }
        return NSMaxRange(editor.selectedRange()) == (editor.string as NSString).length
    }

    private func submit(_ input: String) {
        // NB: An assistive app can submit the field without its having the keyboard, as while the command bar is open.
        defer { window.closeCommandBar(focusingPage: false) }
        if window.isComposingNewTab {
            if window.openNewTab(userInput: input) {
                addressIsFocused = false
            }
            return
        }
        guard let tab else {
            if window.openNewTab(userInput: input) {
                addressIsFocused = false
            }
            return
        }
        if tab.load(userInput: input) {
            addressIsFocused = false
        }
    }

    private func showTabSiteUnlessEditing() {
        guard !addressIsFocused else { return }
        setAddress(isOnNewTabPage ? "" : (tab?.siteForDisplay ?? ""))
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
            Text("Spinne quit unexpectedly.")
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

    // New Tab's menu, as Zen's: a plain tab, a tab in each container, then adding a container and managing them.
    // NB: A private window has no containers: nothing of it is kept.
    private var newTabMenuItems: [RowMouseView.MenuItem] {
        var items: [RowMouseView.MenuItem] = [.init(title: "New Tab") { window.composeNewTab() }]
        guard !window.isPrivate else { return items }
        items.append(.separator)
        let containers = ContainerStore.shared.containers
        for container in containers {
            items.append(.init(title: container.name, image: container.menuImage) { window.composeNewTab(inContainer: container.id) })
        }
        if !containers.isEmpty {
            items.append(.separator)
        }
        items.append(.init(title: "Add New Container…") { window.containerEditor = ContainerEditorRequest() })
        items.append(.init(title: "Manage Containers") { ContainerStore.showSettings(in: window) })
        return items
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button {
                window.composeNewTab()
            } label: {
                // NB: Its plus is where a tab's icon is, and its name where a tab's title is.
                HStack(spacing: 6) {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 16, height: 16)
                    Text("New Tab")
                    Spacer(minLength: 0)
                }
                .font(.system(size: 13))
                .padding(.leading, 14)
                .padding(.trailing, 8)
                .frame(height: SidebarTabList.rowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(SidebarButtonStyle(cornerRadius: 9))
            .foregroundStyle(.white.opacity(window.isComposingNewTab ? 1 : 0.75))
            // NB: Lit while a new tab is being typed, in the field or in the command bar, as Zen's is.
            .background(.white.opacity(window.isComposingNewTab ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            // Its menu opens a tab in a container, and adds and manages them (LAD-27), as Zen's.
            .overlay(RowMouseView(onHover: { _ in }, menuItems: newTabMenuItems))
            .accessibilityLabel("New Tab")
            // NB: The menu's items are the button's actions too, for assistive apps (see SidebarRow).
            .accessibilityActions {
                if !window.isPrivate {
                    ForEach(ContainerStore.shared.containers) { container in
                        Button("New Tab in \(container.name)") { window.composeNewTab(inContainer: container.id) }
                    }
                    Button("Add New Container") { window.containerEditor = ContainerEditorRequest() }
                    Button("Manage Containers") { ContainerStore.showSettings(in: window) }
                }
            }
            .accessibilityIdentifier("new-tab-button")

            SwipingTabList(window: window)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

// The sidebar's list of the active Space's tabs and folders: every row a view of its own, in a stack that scrolls.
// NB: Not a List: its table shares a few row views among the rows out of sight, and assistive apps then got dead
//     elements, without a label or actions, for all but one of those rows.
private struct SidebarTabList: View {
    let window: WindowModel
    // Another Space's list, shown beside the shown one while the user swipes to it (LAD-62): not for use.
    var spaceID: String? = nil
    // The place a drag over the list would drop at, as a row index, while one is over it.
    @State private var dropIndex: Int?

    static let rowHeight: CGFloat = 32
    static let indent: CGFloat = 16

    var body: some View {
        let items = window.sidebarItems(space: spaceID)
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    // NB: SwiftUI gives assistive apps a row added after the list first appeared ahead of the others,
                    //     so each row says where it goes: first the highest.
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        SidebarRow(window: window, item: item)
                            .accessibilitySortPriority(Double(items.count - index))
                            .padding(.leading, CGFloat(item.depth) * Self.indent)
                            .frame(height: Self.rowHeight)
                            .onDrag { item.tab.map { TabDragItem.itemProvider(for: $0) } ?? NSItemProvider() }
                            .id(item.id)
                    }
                    // NB: The room below a short list, where a drop lands at its end, is a view of its own: stretched by
                    //     the frame below instead, the list gave a row's accessibility frame its height.
                    Color.clear
                        .frame(height: max(0, 96 - CGFloat(items.count) * Self.rowHeight))
                        .accessibilityHidden(true)
                }
                // The threads folders' tabs hang on, a layer behind the rows: drawn beside a row, a thread took the
                // row's frame, which assistive apps and VoiceOver's highlight use, 9 pt out of where its content is.
                .background(alignment: .topLeading) {
                    ZStack(alignment: .topLeading) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            if item.depth > 0 {
                                FolderThread(isLast: index + 1 >= items.count || items[index + 1].depth < item.depth)
                                    .frame(width: 8, height: Self.rowHeight)
                                    .offset(x: CGFloat(item.depth) * Self.indent - 11, y: CGFloat(index) * Self.rowHeight)
                            }
                        }
                    }
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
                }
                .overlay(alignment: .topLeading) {
                    // Where a drag would put the tab.
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(height: 2)
                        .offset(y: CGFloat(dropIndex ?? 0) * Self.rowHeight - 1)
                        .opacity(dropIndex == nil ? 0 : 1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                // NB: The whole height, so that a drop below the last row lands at the end.
                .frame(maxWidth: .infinity, minHeight: max(CGFloat(items.count) * Self.rowHeight, 96), alignment: .top)
                .contentShape(Rectangle())
                // A tab dragged between rows goes there, in the folder of the row below it; a tab from another window
                // moves here; a link or text from elsewhere opens in a new tab.
                .onDrop(of: [.plainText, .url], delegate: ListDropDelegate(window: window, rowCount: items.count, dropIndex: $dropIndex))
            }
            .scrollIndicators(.automatic)
            // The sidebar's menu, where no row is (a row has its own).
            .contextMenu { SidebarMenu(window: window) }
            .accessibilityIdentifier("tab-list")
            .frame(minHeight: 96)
            // The tab the window shows stays in sight, as when a link opens one at the end of a long list.
            .onChange(of: window.selectedTabID) { _, selectedTabID in
                guard let selectedTabID else { return }
                withAnimation(.easeOut(duration: 0.15)) {
                    proxy.scrollTo(SidebarListItem.id(ofTab: selectedTabID))
                }
            }
        }
    }

    private struct ListDropDelegate: DropDelegate {
        let window: WindowModel
        let rowCount: Int
        @Binding var dropIndex: Int?

        // Between the rows nearest the pointer.
        private func index(at location: CGPoint) -> Int {
            min(max(Int((location.y / SidebarTabList.rowHeight).rounded()), 0), rowCount)
        }

        func dropEntered(info: DropInfo) { dropIndex = index(at: info.location) }
        func dropUpdated(info: DropInfo) -> DropProposal? {
            dropIndex = index(at: info.location)
            return DropProposal(operation: .move)
        }
        func dropExited(info: DropInfo) { dropIndex = nil }
        func performDrop(info: DropInfo) -> Bool {
            let index = index(at: info.location)
            dropIndex = nil
            BrowserController.log("drop on the tab list at row \(index) of \(rowCount), items \(info.itemProviders(for: [.plainText, .url]).count)")
            TabDragItem.receive(info.itemProviders(for: [.plainText, .url]), into: window, at: .list(index))
            return true
        }
    }
}

// A row of the sidebar's list: a tab, or a folder (LAD-51). Both are this one view, with nothing that one has and the
// other hasn't, only what each shows and does: rows of different kinds left assistive apps dead elements for the rows
// scrolled out of sight. A folder's click hides or shows what it holds, and its name is edited in place. The tabs of a
// split view (LAD-53) have a bar at their left.
private struct SidebarRow: View {
    let window: WindowModel
    let item: SidebarListItem
    @State private var isHovered = false
    @State private var name = ""
    @FocusState private var nameIsFocused: Bool

    // A named action of the row, in its menu and for assistive apps.
    private struct Action: Identifiable {
        var title: String
        var perform: () -> Void
        var id: String { title }
    }

    private var tab: TabModel? { item.tab }
    private var folder: TabFolder? { item.folder }
    private var isFolder: Bool { folder != nil }
    private var isSelected: Bool { tab.map { $0.id == window.selectedTabID } ?? false }
    private var isRenaming: Bool { folder.map { window.renamingFolderID == $0.id } ?? false }
    private var isInSplit: Bool { tab.map { window.split(containing: $0.id) != nil } ?? false }

    private var title: String { tab?.displayTitle ?? folder?.name ?? "" }
    // The container of the user's the tab is in (LAD-27), if any.
    private var tabContainer: TabContainer? { ContainerStore.shared.container(tab?.containerID) }

    private var value: String {
        if let folder { return folder.isCollapsed ? "collapsed" : "expanded" }
        return [isInSplit ? "split view" : nil, tabContainer.map { "container \($0.name)" }].compactMap { $0 }.joined(separator: ", ")
    }

    private var symbol: String {
        guard let folder else { return "folder" }
        return folder.isCollapsed ? "folder" : "folder.fill"
    }

    private func primary() {
        if let tab {
            window.select(tab)
            BrowserController.log("row clicked: tab \(tab.id), window key \(window.nsWindow?.isKeyWindow ?? false), selected after \(window.selectedTabID.map(String.init) ?? "none")")
        } else if let folder, !isRenaming {
            withAnimation(.easeOut(duration: 0.15)) { window.toggleFolder(folder.id) }
        }
    }

    private func close() {
        if let tab { window.closeAskingPage(tab) }
    }

    // What the row's menu and assistive apps offer, in the menu's order; nil is a separator in the menu.
    private var actions: [Action?] {
        if let folder {
            return [
                Action(title: "Rename Folder") { window.renamingFolderID = folder.id },
                Action(title: "New Folder Inside") { window.newFolder(inside: folder.id) },
                nil,
                Action(title: "Delete Folder") { window.deleteFolder(folder.id) },
            ]
        }
        guard let tab else { return [] }
        var actions: [Action?] = [
            Action(title: tab.isMuted ? "Unmute Tab" : "Mute Tab") { tab.toggleMute() },
            Action(title: "Duplicate Tab") { window.duplicate(tab) },
            Action(title: "Copy Link") { window.copyLink(of: tab) },
            nil,
            Action(title: "Pin Tab") { window.pin(tab) },
            Action(title: "Move to New Window") { BrowserController.shared.moveToNewWindow(tab) },
        ]
        if isInSplit {
            actions.append(Action(title: "Remove from Split View") { window.removeFromSplit(tab) })
            if let split = window.split(containing: tab.id) {
                actions.append(Action(title: "Close Split View") { window.closeSplitView(split.id) })
            }
        } else if window.canSplit(tab) {
            actions.append(Action(title: "Open in Split View") { window.openInSplitView(tab) })
        }
        actions.append(nil)
        actions.append(Action(title: "New Folder with Tab") { window.newFolder(with: tab) })
        let otherFolders = window.folders.filter { $0.spaceID == tab.spaceID && $0.id != tab.folderID }
            .map { (id: $0.id, title: window.folderTitle($0.id)) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        for other in otherFolders {
            actions.append(Action(title: "Move to Folder “\(other.title)”") { window.move(tab, toFolder: other.id) })
        }
        if tab.folderID != nil {
            actions.append(Action(title: "Remove from Folder") { window.move(tab, toFolder: nil) })
        }
        // NB: To a Space of another container, the tab is reopened, after the user agrees (LAD-54), as its pages can't
        //     leave their own: the item asks, so it says so.
        let otherSpaces = window.spaces.filter { $0.id != tab.spaceID && window.canRequestMove(tab, toSpace: $0.id) }
        if !otherSpaces.isEmpty {
            actions.append(nil)
            for space in otherSpaces {
                let asks = !window.canMove(tab, toSpace: space.id)
                actions.append(Action(title: "Move to \(space.name)\(asks ? "…" : "")") { window.requestMove(tab, toSpace: space.id) })
            }
        }
        // "Always open this site in…" (LAD-27), for the Space the tab is in.
        if !window.isPrivate, let url = tab.url, let site = SiteRules.site(of: url),
            let space = window.spaces.first(where: { $0.id == tab.spaceID }) {
            actions.append(nil)
            if let rule = SiteRules.shared.rule(for: site), rule.site == site, SiteRules.rule(rule, names: space) {
                actions.append(Action(title: "Stop Always Opening \(site) in \(space.name)") { SiteRules.shared.remove(site: site) })
            } else {
                actions.append(Action(title: "Always Open \(site) in \(space.name)") { SiteRules.shared.setSpace(space, for: site) })
            }
        }
        actions.append(nil)
        actions.append(Action(title: "Close Tab") { window.closeAskingPage(tab) })
        actions.append(Action(title: "Close Other Tabs") { window.closeOtherTabs(than: tab) })
        return actions
    }

    private var menuItems: [RowMouseView.MenuItem] {
        var items: [RowMouseView.MenuItem] = actions.map { action in
            guard let action else { return .separator }
            // NB: Renaming asks for the name, so its menu item says so.
            return .init(title: action.title == "Rename Folder" ? "Rename Folder…" : action.title, action: action.perform)
        }
        // "Reopen in Container" (LAD-27), after Copy Link: the page opens again in another container, or in none.
        if let tab, !window.isPrivate, tab.url != nil, tab.nativePage == nil, !ContainerStore.shared.containers.isEmpty,
            let place = items.firstIndex(where: { $0.title == "Copy Link" }) {
            var children: [RowMouseView.MenuItem] = []
            if tabContainer != nil {
                children.append(.init(title: "No Container") { window.reopen(tab, inContainer: nil) })
                children.append(.separator)
            }
            for container in ContainerStore.shared.containers where container.id != tab.containerID {
                children.append(.init(title: container.name, image: container.menuImage) { window.reopen(tab, inContainer: container.id) })
            }
            if !children.isEmpty {
                items.insert(.init(title: "Reopen in Container", children: children), at: place + 1)
            }
        }
        return items
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .bold))
                .rotationEffect(.degrees(folder?.isCollapsed ?? true ? 0 : 90))
                .frame(width: isFolder ? 10 : 0)
                .opacity(isFolder ? 1 : 0)
            ZStack {
                PageStatusIcon(tab: tab, isAddressFieldIcon: false, isOnLight: isSelected)
                    .opacity(isFolder ? 0 : 1)
                Image(systemName: symbol)
                    .font(.system(size: 12))
                    .opacity(isFolder ? 1 : 0)
                    .accessibilityHidden(true)
            }
            Text(title)
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundStyle(isSelected ? AnyShapeStyle(Spinne.inkOnChip) : AnyShapeStyle(.white.opacity(isFolder ? 1 : 0.88)))
                .opacity(isRenaming ? 0 : 1)
            Spacer(minLength: 0)
            if let tab, !isFolder {
                // NB: The camera and microphone are shown while in use, as in Arc and Safari; neither is a control.
                if tab.usesCamera || tab.usesMicrophone {
                    Image(systemName: tab.usesCamera ? "video.fill" : "mic.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.red.opacity(0.9))
                        .help(tab.usesCamera ? "Using your camera" : "Using your microphone")
                        .accessibilityLabel(tab.usesCamera ? "Using your camera" : "Using your microphone")
                        .accessibilityIdentifier("tab-capture-indicator")
                }
                // The tab's sound, while it plays or is muted: a muted tab keeps it, as the way to unmute it.
                if tab.isPlayingAudio || tab.isMuted {
                    Button { tab.toggleMute() } label: {
                        Image(systemName: tab.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(isSelected ? AnyShapeStyle(Spinne.inkOnChip.opacity(tab.isMuted ? 0.5 : 0.75)) : AnyShapeStyle(.white.opacity(tab.isMuted ? 0.55 : 0.8)))
                    .help(tab.isMuted ? "Unmute Tab" : "Mute Tab")
                    .accessibilityLabel(tab.isMuted ? "Unmute Tab" : "Mute Tab")
                    .accessibilityIdentifier("tab-audio-button")
                }
            }
            if (isHovered || isSelected) && !isFolder {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .foregroundStyle(isSelected ? AnyShapeStyle(Spinne.inkOnChip.opacity(0.55)) : AnyShapeStyle(.white.opacity(0.7)))
                .help("Close Tab")
                .accessibilityLabel("Close Tab")
                .accessibilityIdentifier("tab-close-button")
            }
        }
        .font(.system(size: 13, weight: isFolder ? .semibold : (isSelected ? .medium : .regular)))
        .foregroundStyle(isSelected ? AnyShapeStyle(Spinne.inkOnChip) : AnyShapeStyle(.white.opacity(0.85)))
        .padding(.horizontal, 8)
        .frame(height: 32)
        .overlay(alignment: .leading) {
            if isRenaming {
                renameField
                    .padding(.leading, 44)
                    .padding(.trailing, 8)
            }
        }
        .background {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isSelected ? AnyShapeStyle(Spinne.sidebarChip) : AnyShapeStyle(.white.opacity(isHovered ? 0.08 : 0)))
                .shadow(color: .black.opacity(isSelected ? 0.12 : 0), radius: 1.5, y: 1)
        }
        // A tab in a container: a line of the container's colour down its leading edge, as Zen's.
        .overlay(alignment: .leading) {
            if let tabContainer {
                Capsule()
                    .fill(tabContainer.color.color)
                    .frame(width: 3)
                    .padding(.vertical, 7)
                    .padding(.leading, 2)
                    .accessibilityHidden(true)
            }
        }
        // The tabs of a split view: a bar at their left, which joins them.
        .overlay(alignment: .leading) {
            Capsule()
                .fill(Color.accentColor.opacity(isInSplit ? 0.9 : 0))
                .frame(width: 3)
                .padding(.vertical, 3)
                .padding(.leading, tabContainer == nil ? 0 : 6)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: primary)
        // NB: In a List, SwiftUI's own hover and context menu don't see the pointer reliably, so an AppKit view tracks
        //     both. Every click goes through it to the row. Not while a folder's name is edited, which takes the clicks.
        .overlay(RowMouseView(onHover: { isHovered = $0 }, menuItems: menuItems, dragTab: tab, onPress: primary).allowsHitTesting(!isRenaming))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .modifier(DialogWaitingHint(isWaiting: (tab?.hasWaitingDialog ?? false) && !isSelected))
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction(.default, primary)
        // NB: The row's menu isn't offered to assistive apps (SwiftUI gives a List row no Show Menu), so its items are
        //     actions of the row, as is Close Tab, whose button shows only while the pointer is over the row.
        .accessibilityActions {
            ForEach(actions.compactMap { $0 }) { action in
                Button(action.title) {
                    BrowserController.log("row action: \(action.title) on tab \(tab.map { String($0.id) } ?? "none"), rows \(window.listTabs.count)")
                    action.perform()
                    BrowserController.log("row action done: \(action.title), rows \(window.listTabs.count)")
                }
            }
        }
        .accessibilityIdentifier(isFolder ? "tab-folder" : "tab-row")
    }

    private var renameField: some View {
        TextField("Folder Name", text: $name, prompt: Text("Folder Name").foregroundStyle(.white.opacity(0.5)))
            .textFieldStyle(.plain)
            .focused($nameIsFocused)
            .onSubmit(finishRenaming)
            .onExitCommand { window.renamingFolderID = nil }
            .accessibilityAction(.escape) { window.renamingFolderID = nil }
            .onChange(of: nameIsFocused) { _, focused in
                if !focused, isRenaming { finishRenaming() }
            }
            .onAppear {
                name = folder?.name ?? ""
                // NB: As in the Space editor: AppKit lets go of the keyboard first, then the name is selected.
                DispatchQueue.main.async {
                    window.nsWindow?.makeFirstResponder(nil)
                    nameIsFocused = true
                    DispatchQueue.main.async {
                        (window.nsWindow?.firstResponder as? NSTextView)?.selectAll(nil)
                    }
                }
            }
            .accessibilityIdentifier("folder-name-field")
    }

    private func finishRenaming() {
        if let folder {
            window.renameFolder(folder.id, to: name)
        }
        window.renamingFolderID = nil
    }
}

// Tells assistive apps that a page the user isn't looking at waits for them to answer its dialog, in the element's help.
// NB: Without a branch: an if here made each row a different view for SwiftUI, and assistive apps then got dead elements
//     for the rows that weren't selected while the app was active.
private struct DialogWaitingHint: ViewModifier {
    let isWaiting: Bool

    func body(content: Content) -> some View {
        content.accessibilityHint(isWaiting ? Text("dialog waiting") : Text(verbatim: ""))
    }
}

// The Spaces of the window, at the bottom of the sidebar: one button each, and + for a new one. A tab dropped on a
// Space's button moves there.
private struct SpaceSwitcher: View {
    let window: WindowModel

    var body: some View {
        HStack(spacing: 4) {
            DownloadsButton(window: window, showsWhenEmpty: true)
                .frame(width: 26)
            Spacer(minLength: 0)
            // The thread: a bead for each Space, the one shown as a white bead with its icon, evenly apart.
            HStack(spacing: 10) {
                ForEach(window.spaces) { space in
                    SpaceButton(window: window, space: space)
                }
                Button {
                    window.addSpace()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 8, weight: .bold))
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(.white.opacity(0.12)))
                        .overlay(Circle().strokeBorder(.white.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [2, 2])))
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.white.opacity(0.8))
                .help("New Space")
                .accessibilityLabel("New Space")
                .accessibilityIdentifier("new-space-button")
            }
            .padding(.horizontal, 8)
            .background {
                Rectangle()
                    .fill(.white.opacity(0.4))
                    .frame(height: 1)
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 0)
            // NB: Balances Downloads, so that the thread is in the middle.
            Color.clear.frame(width: 26, height: 26).accessibilityHidden(true)
        }
        .frame(height: 30)
        .padding(.bottom, 10)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Spaces")
        .accessibilityIdentifier("space-switcher")
    }
}

private struct SpaceButton: View {
    let window: WindowModel
    let space: Space
    @State private var isHovered = false
    @State private var isTargeted = false

    private var isActive: Bool { space.id == window.activeSpaceID }
    // A page of the Space that isn't shown waits for the user to answer it.
    private var hasWaitingDialog: Bool {
        window.tabs.contains { !$0.isPinned && $0.spaceID == space.id && $0.hasWaitingDialog && $0.id != window.selectedTabID }
    }

    var body: some View {
        ZStack {
            if isActive {
                Circle().fill(.white).frame(width: 22, height: 22)
                SpaceIconView(icon: space.badgeSymbol.map { Space.symbolPrefix + $0 } ?? space.badge, size: 10)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Spinne.fixedInk)
            } else {
                // NB: A bead in the Space's colour, ringed in white so that it shows on any sidebar.
                Circle()
                    .fill(space.theme.color)
                    .overlay(Circle().strokeBorder(.white.opacity(0.85), lineWidth: 2))
                    .frame(width: isHovered || isTargeted ? 14 : 12, height: isHovered || isTargeted ? 14 : 12)
            }
            // A Space that keeps its sites separate has a second, finer ring: its sign-ins aren't the other Spaces'.
            if space.keepsSitesApart {
                Circle()
                    .strokeBorder(.white.opacity(0.6), lineWidth: 1)
                    .frame(width: isActive ? 26 : 18, height: isActive ? 26 : 18)
                    .accessibilityHidden(true)
            }
        }
            .frame(width: 26, height: 26)
            .animation(.easeOut(duration: 0.15), value: isHovered || isTargeted)
            .contentShape(Circle())
            .onTapGesture { window.switchToSpace(space.id) }
            .onDrop(of: [.plainText], isTargeted: $isTargeted) { providers in
                TabDragItem.receive(providers, into: window, at: .space(space.id))
                return true
            }
            .help(space.keepsSitesApart ? "\(space.name) (sites kept separate)" : space.name)
            .overlay(RowMouseView(onHover: { isHovered = $0 }, menuItems: menuItems))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(space.name)
            .accessibilityValue(space.keepsSitesApart ? "separate" : "")
            .modifier(DialogWaitingHint(isWaiting: hasWaitingDialog))
            .accessibilityAddTraits(isActive ? [.isSelected, .isButton] : .isButton)
            .accessibilityAction(.default) { window.switchToSpace(space.id) }
            .accessibilityAction(named: "Edit Space") { window.editingSpaceID = space.id }
            .accessibilityActions {
                // NB: What the shown Space's menu offers is also an action of its bead, for assistive apps.
                if isActive {
                    Button("Clear") { window.closeUnpinnedTabs() }
                    Button("Show All Bookmarks") { NativePage.open(.bookmarks, in: window) }
                }
                if window.spaces.count > 1 {
                    Button("Delete Space") { window.requestDeleteSpace(space.id) }
                }
            }
            .accessibilityIdentifier("space-button")
    }

    private var menuItems: [RowMouseView.MenuItem] {
        var items: [RowMouseView.MenuItem] = [.init(title: "Edit Space…") { window.editingSpaceID = space.id }]
        // The shown Space's bead has what the Space's header had (LAD-66): its theme, Clear and the bookmarks.
        if isActive {
            items.append(.init(title: "Edit Theme…") { window.startEditingTheme(atRightClick: true) })
            items.append(.separator)
            items.append(.init(title: "Clear Unpinned Tabs") { window.closeUnpinnedTabs() })
            items.append(.init(title: "Show All Bookmarks") { NativePage.open(.bookmarks, in: window) })
            items.append(.separator)
        }
        if window.spaces.count > 1 {
            items.append(.init(title: "Delete Space") { window.requestDeleteSpace(space.id) })
        }
        return items
    }
}

// The mark of a Space that keeps its sites separate, with sign-ins, cookies and storage of its own.
struct SeparateSitesMark: View {
    let size: CGFloat

    var body: some View {
        Image(systemName: "shield.lefthalf.filled")
            .font(.system(size: size * 0.62, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Circle().fill(Color.accentColor))
            .overlay(Circle().strokeBorder(.black.opacity(0.25), lineWidth: 0.5))
            .help("Sites in this Space are kept separate")
            .accessibilityLabel("Sites kept separate")
    }
}

// A Space's name, icon and theme. Done is off while the name is empty or another Space's.
private struct SpaceEditor: View {
    let window: WindowModel
    let space: Space
    @State private var name: String
    @State private var icon: String
    @State private var theme: SpaceTheme
    @State private var keepsSitesApart: Bool
    // The sites that always open in this Space (LAD-27), as edited: they change on Done.
    @State private var sites: [String]
    @State private var newSite = ""
    @State private var showsIconPicker = false
    @State private var showsThemePicker = false
    @FocusState private var nameIsFocused: Bool

    init(window: WindowModel, space: Space) {
        self.window = window
        self.space = space
        _sites = State(initialValue: SiteRules.shared.rules(for: space).map(\.site))
        _name = State(initialValue: space.name)
        _icon = State(initialValue: space.icon)
        _theme = State(initialValue: space.theme)
        _keepsSitesApart = State(initialValue: space.keepsSitesApart)
    }

    // NB: A tab's pages can't change containers, so a Space only changes while it has none.
    private var canChangeKeepsSitesApart: Bool { window.tabs(inSpace: space.id).isEmpty }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white.opacity(0.8))
    }

    // The sites that always open here, from another app or typed into a new tab (LAD-27).
    private var siteRulesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            label("Sites that always open here")
            ForEach(sites, id: \.self) { site in
                HStack {
                    Text(verbatim: site)
                        .font(.system(size: 13))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button {
                        sites.removeAll { $0 == site }
                    } label: {
                        Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).frame(width: 18, height: 18)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.white.opacity(0.7))
                    .accessibilityLabel("Remove \(site)")
                    .accessibilityIdentifier("space-site-rule-remove-button")
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                // NB: A group, so that its Remove button is its own element, and the site is read once.
                .accessibilityElement(children: .contain)
                .accessibilityLabel(Text(verbatim: site))
                .accessibilityIdentifier("space-site-rule")
            }
            HStack(spacing: 6) {
                TextField("Add a site", text: $newSite, prompt: Text("Add a site").foregroundStyle(.white.opacity(0.5)))
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .onSubmit(addSite)
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityIdentifier("space-site-rule-field")
                Button(action: addSite) {
                    Text("Add").font(.system(size: 12, weight: .semibold)).padding(.horizontal, 10).frame(height: 30)
                        .background(.white.opacity(siteToAdd == nil ? 0.08 : 0.2), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.borderless)
                .disabled(siteToAdd == nil)
                .accessibilityLabel("Add")
                .accessibilityIdentifier("space-site-rule-add-button")
            }
            Text("Links to these sites from other apps, and addresses typed into a new tab, open in this Space.")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.65))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var siteToAdd: String? {
        SiteRules.site(ofUserInput: newSite).flatMap { sites.contains($0) ? nil : $0 }
    }

    private func addSite() {
        guard let site = siteToAdd else { return }
        sites.append(site)
        newSite = ""
    }

    // The rules as edited, for the Space as it is now: with its new name, or its new container.
    private func saveSiteRules(before: [String]) {
        guard let updated = window.spaces.first(where: { $0.id == space.id }) else { return }
        for site in before where !sites.contains(site) {
            SiteRules.shared.remove(site: site)
        }
        for site in sites {
            SiteRules.shared.setSpace(updated, for: site)
        }
    }

    // In the sidebar, in the design of New Space's setup (LAD-68): the name with its icon, the colours, the sign-ins and
    // the sites that open here, then Done in white and Cancel.
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 8) {
                    Text("Edit Space").font(.system(size: 19, weight: .bold))
                    if keepsSitesApart {
                        SeparateSitesMark(size: 16)
                            .accessibilityIdentifier("space-editor-separate-mark")
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    label("Name")
                    HStack(spacing: 8) {
                        Button { showsIconPicker.toggle() } label: {
                            SpaceIconView(icon: icon, fallback: String(name.prefix(1)).uppercased(), size: 13)
                                .frame(width: 24, height: 24)
                                .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .help("Choose an Icon")
                        .accessibilityLabel("Icon")
                        .accessibilityIdentifier("space-icon-field")
                        .popover(isPresented: $showsIconPicker, arrowEdge: .trailing) {
                            IconPicker(icon: $icon) { showsIconPicker = false }
                        }
                        TextField("Name", text: $name, prompt: Text("Name").foregroundStyle(.white.opacity(0.5)))
                            .textFieldStyle(.plain)
                            .font(.system(size: 14, weight: .medium))
                            .focused($nameIsFocused)
                            .onSubmit(done)
                            .onAppear {
                                // NB: The page view or the address field may have the keyboard, and keep it from SwiftUI's
                                //     focus unless AppKit lets go of it first. Then the whole name is selected, so typing
                                //     replaces it.
                                DispatchQueue.main.async {
                                    window.nsWindow?.makeFirstResponder(nil)
                                    nameIsFocused = true
                                    DispatchQueue.main.async {
                                        (window.nsWindow?.firstResponder as? NSTextView)?.selectAll(nil)
                                    }
                                }
                            }
                            .accessibilityIdentifier("space-name-field")
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 38)
                    .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 6) {
                    label("Colour")
                    // NB: Six across: the eleven presets and "more" make two even rows.
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 24), spacing: 4), count: 6), alignment: .leading, spacing: 8) {
                        ForEach(SpaceTheme.presets) { option in
                            let isOn = option.name == theme.name
                            Circle()
                                .fill(option.color)
                                .overlay(Circle().strokeBorder(.white.opacity(isOn ? 1 : 0.7), lineWidth: isOn ? 2.5 : 1.5))
                                .frame(width: 24, height: 24)
                                .contentShape(Circle())
                                .onTapGesture { theme = option }
                                .help(option.name)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(option.name)
                                .accessibilityAddTraits(isOn ? [.isSelected, .isButton] : .isButton)
                                .accessibilityAction(.default) { theme = option }
                                .accessibilityIdentifier("space-theme-button")
                        }
                        Button { showsThemePicker.toggle() } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 10, weight: .bold))
                                .frame(width: 24, height: 24)
                                .overlay(Circle().strokeBorder(.white.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [2, 2])))
                                .contentShape(Circle())
                        }
                        .buttonStyle(.borderless)
                        .help("More colours")
                        .accessibilityLabel("Theme")
                        .accessibilityIdentifier("space-theme-picker-button")
                        .popover(isPresented: $showsThemePicker, arrowEdge: .trailing) {
                            ThemePicker(theme: $theme)
                        }
                    }
                }
                if !window.isPrivate {
                    VStack(alignment: .leading, spacing: 6) {
                        label("Sign-ins")
                        Toggle("Keep this Space’s sites separate", isOn: $keepsSitesApart)
                            .toggleStyle(.switch)
                            .font(.system(size: 13))
                            .disabled(!canChangeKeepsSitesApart)
                            // NB: Plainly unavailable, where the system's disabled switch on the sidebar read as neither
                            //     on nor off.
                            .opacity(canChangeKeepsSitesApart ? 1 : 0.5)
                            .accessibilityIdentifier("space-keeps-sites-apart-toggle")
                        Text(keepsSitesApartExplanation)
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.65))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    siteRulesSection
                }
                VStack(spacing: 8) {
                    Button(action: done) {
                        Text("Done")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Spinne.fixedInk.opacity(canFinish ? 1 : 0.45))
                            .frame(maxWidth: .infinity)
                            .frame(height: 38)
                            .background(.white.opacity(canFinish ? 1 : 0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canFinish)
                    .accessibilityLabel("Done")
                    .accessibilityIdentifier("space-editor-done-button")
                    Button { window.finishEditingSpace() } label: {
                        Text("Cancel")
                            .font(.system(size: 13))
                            .frame(maxWidth: .infinity)
                            .frame(height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Cancel")
                    .accessibilityIdentifier("space-editor-cancel-button")
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.top, 14)
            .padding(.bottom, 8)
        }
        .scrollIndicators(.never)
        .tint(.white)
        // The window shows the theme as it's edited. NB: The draft is the Space as saved each time the editor opens: the
        //     name, icon, theme, sign-ins and sites change only on Done, and Cancel leaves them all as they were.
        .onAppear {
            name = space.name
            icon = space.icon
            theme = space.theme
            keepsSitesApart = space.keepsSitesApart
            sites = SiteRules.shared.rules(for: space).map(\.site)
            window.previewTheme = space.theme
        }
        .onChange(of: theme) { _, new in window.previewTheme = new }
        .onExitCommand { window.finishEditingSpace() }
        .accessibilityAction(.escape) { window.finishEditingSpace() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("space-editor")
    }

    private var canFinish: Bool { window.isSpaceNameAvailable(name, for: space.id) }

    private func done() {
        guard canFinish else { return }
        let before = SiteRules.shared.rules(for: space).map(\.site)
        window.updateSpace(space.id, name: name, icon: icon, theme: theme)
        window.setKeepsSitesApart(keepsSitesApart, forSpace: space.id)
        saveSiteRules(before: before)
        window.finishEditingSpace()
    }

    private var keepsSitesApartExplanation: String {
        if !canChangeKeepsSitesApart {
            return "Close this Space’s tabs to change this."
        }
        if space.keepsSitesApart && !keepsSitesApart {
            return "The sign-ins, cookies and site data this Space kept will be deleted."
        }
        return "Sites in this Space get their own sign-ins, cookies and storage, apart from your other Spaces. Sign in to a second account here."
    }
}

// A sideways two-finger swipe over the sidebar moves between Spaces as Zen's does (LAD-62): the lists follow the
// fingers, the next Space's comes in beside the shown one, and letting go goes on to it or back. Past the last Space,
// the swipe offers to add one.
private struct SidebarSwipeView: NSViewRepresentable {
    let window: WindowModel

    func makeNSView(context: Context) -> SwipeView {
        let view = SwipeView()
        view.window_ = window
        return view
    }

    func updateNSView(_ view: SwipeView, context: Context) {
        view.window_ = window
    }

    final class SwipeView: NSView {
        weak var window_: WindowModel?
        private var monitor: Any?
        // The swipe as the fingers go: whether it is a sideways one (decided as they first move), where it is, and the
        // recent steps, for its speed.
        private var direction: Direction = .undecided
        private var travel: CGFloat = 0
        private var steps: [(time: TimeInterval, delta: CGFloat)] = []
        private var wasReadyToAdd = false

        private enum Direction {
            case undecided, sideways, other
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            // NB: -LadybirdSpaceSwipe NO leaves every scroll alone, for the tester's checks.
            guard window != nil, UserDefaults.standard.object(forKey: "LadybirdSpaceSwipe") as? Bool ?? true else { return }
            let logs = UserDefaults.standard.bool(forKey: "LadybirdLogScroll")
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                nonisolated(unsafe) let event = event
                let taken = MainActor.assumeIsolated { self?.handle(event) ?? false }
                if logs {
                    FileHandle.standardError.write(Data("Scroll: \(taken ? "kept for a Space swipe" : "passed") dx \(event.scrollingDeltaX) dy \(event.scrollingDeltaY) phase \(event.phase.rawValue) momentum \(event.momentumPhase.rawValue) precise \(event.hasPreciseScrollingDeltas)\n".utf8))
                }
                return taken ? nil : event
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        // True when the sidebar takes the event for the swipe.
        private func handle(_ event: NSEvent) -> Bool {
            guard let model = window_, !model.isPrivate, event.window === window, event.hasPreciseScrollingDeltas,
                event.momentumPhase.isEmpty else { return false }
            let width = max(bounds.width, 1)
            switch event.phase {
            case .began:
                let point = convert(event.locationInWindow, from: nil)
                direction = bounds.contains(point) ? .undecided : .other
                travel = 0
                steps = []
                wasReadyToAdd = false
                return false
            case .changed:
                if direction == .undecided {
                    let dx = abs(event.scrollingDeltaX), dy = abs(event.scrollingDeltaY)
                    guard dx + dy >= 3 else { return false }
                    direction = dx > dy ? .sideways : .other
                    if direction == .sideways {
                        model.beginSpaceSwipe()
                    }
                }
                guard direction == .sideways else { return false }
                travel += event.scrollingDeltaX
                steps.append((event.timestamp, event.scrollingDeltaX))
                steps.removeAll { event.timestamp - $0.time > 0.1 }
                model.spaceSwipeAmount = Double(travel / width)
                let ready = model.spaceAddSwipeProgress >= 1
                if ready != wasReadyToAdd {
                    wasReadyToAdd = ready
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                }
                return true
            case .ended, .cancelled:
                guard direction == .sideways else {
                    direction = .undecided
                    return false
                }
                direction = .undecided
                let span = max((steps.last?.time ?? 0) - (steps.first?.time ?? 0), 0.016)
                let velocity = Double(steps.reduce(0) { $0 + $1.delta } / width) / span
                model.endSpaceSwipe(velocity: event.phase == .cancelled ? 0 : velocity)
                return true
            default:
                return direction == .sideways
            }
        }
    }
}

// The shown Space's theme, and while the user swipes, the next one's over it, more of it the further the swipe goes,
// as Zen's crossfade (LAD-62).
private struct SwipingThemeBackground: View {
    let window: WindowModel

    var body: some View {
        ThemeBackground(theme: window.shownTheme)
            .overlay {
                if window.spaceSwipeAmount != 0, let neighbour = window.spaceSwipeNeighbour {
                    ThemeBackground(theme: neighbour.theme)
                        .opacity(min(abs(window.spaceSwipeAmount) / 2, 1))
                }
            }
    }
}

// The shown Space's list, and while the user swipes, the next one's beside it (LAD-62).
private struct SwipingTabList: View {
    let window: WindowModel

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let amount = window.spaceSwipeAmount
            let addProgress = window.spaceAddSwipeProgress
            ZStack(alignment: .top) {
                SidebarTabList(window: window)
                    .offset(x: window.spaceSwipeAddsSpace ? -addProgress * 0.125 * width : amount * 0.5 * width)
                if amount != 0, let neighbour = window.spaceSwipeNeighbour {
                    SidebarTabList(window: window, spaceID: neighbour.id)
                        .offset(x: amount * 0.5 * width + (amount < 0 ? width : -width))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: width, height: proxy.size.height, alignment: .top)
            .clipped()
            .overlay(alignment: .trailing) {
                if window.spaceSwipeAddsSpace, addProgress > 0 {
                    AddSpaceSwipeBadge(progress: addProgress, theme: window.shownTheme)
                        .allowsHitTesting(false)
                }
            }
        }
    }
}

// Past the last Space, a glow grows at the sidebar's edge with a round "+", whose ring fills as the swipe goes on;
// full, it is ready to add a Space (as Zen's, LAD-62).
private struct AddSpaceSwipeBadge: View {
    let progress: Double
    let theme: SpaceTheme

    private var entry: Double { min(progress / 0.75, 1) }
    private var isReady: Bool { progress >= 1 }
    // easeInOutSine
    private var ring: Double { -(cos(.pi * min(progress, 1)) - 1) / 2 }

    var body: some View {
        ZStack(alignment: .trailing) {
            // NB: The glow, anchored past the edge and stretched along it.
            RadialGradient(colors: [theme.color.opacity(0.7), theme.color.opacity(0)], center: .center, startRadius: 0, endRadius: 30)
                .frame(width: 200, height: 200)
                .scaleEffect(x: entry, y: 3, anchor: .trailing)
                .offset(x: 50)
                .opacity(entry)
            ZStack {
                Circle()
                    .fill(theme.color)
                    .overlay(Circle().fill(.white.opacity(0.15)))
                    .shadow(color: .black.opacity(0.2), radius: 4, y: 1)
                Circle()
                    .trim(from: 0, to: ring)
                    .stroke(.white, style: StrokeStyle(lineWidth: isReady ? 15 : 2.4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(isReady ? 7.5 : 1.2)
                    .clipShape(Circle())
                Image(systemName: "plus")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(isReady ? theme.color : .white)
            }
            .frame(width: 30, height: 30)
            .scaleEffect(isReady ? 1.15 : 1)
            .animation(.easeInOut(duration: 0.2), value: isReady)
            .padding(.trailing, 10)
            .offset(x: (1 - entry) * 55)
            .opacity(entry)
        }
        .frame(width: 100)
        .accessibilityHidden(true)
    }
}

// The pinned tiles, under the address field: sites kept open, as Arc's Essentials. Each is a tab that stays loaded.
// Tabs dragged here are pinned; a tile dragged to the list is unpinned.
private struct PinnedTilesView: View {
    let window: WindowModel
    @State private var isTargeted = false

    // Wide tiles, as Zen's and Ardia's: as many across as there are pins, up to three.
    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 6), count: min(max(window.pinnedTabs.count, 1), 3))
    }

    var body: some View {
        Group {
            if window.pinnedTabs.isEmpty {
                // NB: Nothing shows until there are pins, as in Zen and Ardia; a tab dragged here opens a place for it.
                // NB: Until a tab is dragged over it, it lies in the gap between the field and the tabs and adds nothing to it.
                Color.clear
                    .frame(maxWidth: .infinity)
                    .frame(height: isTargeted ? 40 : 10)
                    .background(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(isTargeted ? 0.5 : 0), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                    .contentShape(Rectangle())
                    .padding(.vertical, isTargeted ? 0 : -10)
                    .animation(.easeOut(duration: 0.15), value: isTargeted)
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
                    .frame(width: 18, height: 18)
            } else {
                Text(String(tab.displayTitle.prefix(1)).uppercased())
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 44)
        .background(.white.opacity(isSelected ? 0.26 : (isHovered ? 0.18 : 0.12)), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            if tab.hasLeftPinnedSite {
                Circle().fill(.white.opacity(0.8)).frame(width: 5, height: 5).padding(5)
            }
        }
        // A tile in a container: a short line of the container's colour at its top (LAD-27).
        .overlay(alignment: .top) {
            if let container = ContainerStore.shared.container(tab.containerID) {
                Capsule().fill(container.color.color).frame(width: 14, height: 3).padding(.top, 4).accessibilityHidden(true)
            }
        }
        // A pinned site that plays sound has a dot under its icon.
        .overlay(alignment: .bottom) {
            if tab.isPlayingAudio && !tab.isMuted {
                Circle().fill(.white).frame(width: 4, height: 4).padding(.bottom, 4).accessibilityHidden(true)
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
        .modifier(DialogWaitingHint(isWaiting: tab.hasWaitingDialog && !isSelected))
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction(.default) { window.select(tab) }
        .accessibilityAction(named: "Unpin Tab") { window.unpin(tab) }
        .accessibilityAction(named: "Close Tab") { window.close(tab) }
        .accessibilityAction(named: "Move to New Window") { BrowserController.shared.moveToNewWindow(tab) }
        .accessibilityIdentifier("pinned-tile")
    }
}

// The page's icon: a spinner while the page loads, its favicon once it has, or a globe.
// The page's icon in the address field, which opens its site settings.
private struct SiteSettingsButton: View {
    let tab: TabModel?
    @State private var isShowingSettings = false

    var body: some View {
        // NB: The button lies over the icon rather than holding it, so the icon's own elements (loading-indicator) stay.
        PageStatusIcon(tab: tab)
            .overlay {
                button
            }
    }

    private var button: some View {
        Button {
            isShowingSettings.toggle()
        } label: {
            Color.clear
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(tab == nil)
        .help("Site Settings")
        .accessibilityLabel("Site Settings")
        .accessibilityIdentifier("site-settings-button")
        .popover(isPresented: $isShowingSettings, arrowEdge: .bottom) {
            if let tab {
                SiteSettingsView(tab: tab)
            }
        }
    }
}

private struct PageStatusIcon: View {
    let tab: TabModel?
    var isAddressFieldIcon = true
    // On the selected tab's white chip (LAD-66), what would be white is ink.
    var isOnLight = false

    var body: some View {
        Group {
            if tab?.isLoading ?? false {
                ProgressView()
                    .controlSize(.small)
                    .tint(isOnLight ? Spinne.inkOnChip : .white)
                    .accessibilityLabel("Loading")
                    .accessibilityIdentifier(isAddressFieldIcon ? "loading-indicator" : "tab-loading-indicator")
            } else if isAddressFieldIcon, let scheme = tab?.url?.scheme, scheme == "https" || scheme == "http" {
                // In the address field, as in the design (LAD-66): a lock for a secure page, an open one for a page that
                // isn't. The site's settings open from it.
                Image(systemName: scheme == "https" ? "lock.fill" : "lock.open")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(scheme == "https" ? 0.75 : 0.55))
                    .accessibilityLabel(scheme == "https" ? "Secure" : "Not secure")
                    .accessibilityIdentifier("address-lock")
            } else if let favicon = tab?.favicon {
                Image(nsImage: favicon)
                    .resizable()
                    .interpolation(.high)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: "globe")
                    .foregroundStyle(isOnLight ? Spinne.inkOnChip.opacity(0.6) : .white.opacity(0.6))
                    .accessibilityHidden(true)
            }
        }
        .frame(width: 16, height: 16)
    }
}

// Tells when the pointer enters and leaves its frame, and shows a menu on a right click (or a Control-click) there.
// What the last right click found, and the last item of a row's menu that ran, for the tester's checks: the status
// panel shows it (-LadybirdShowEngineStatus YES), and -LadybirdLogRightClicks YES logs it too.
@Observable
@MainActor
final class RightClickDiagnostics {
    static let shared = RightClickDiagnostics()
    private(set) var last = "none"

    static func record(_ text: String) {
        shared.last = text
        if UserDefaults.standard.bool(forKey: "LadybirdLogRightClicks") {
            NSLog("Ladybird right click: %@", text)
            FileHandle.standardError.write(Data("Ladybird right click: \(text)\n".utf8))
        }
    }
}

private struct RowMouseView: NSViewRepresentable {
    struct MenuItem {
        var title: String
        var action: (() -> Void)?
        // An icon before the title, as a container's (LAD-27).
        var image: NSImage?
        // The items of a submenu, which the item opens instead of doing something itself.
        var children: [MenuItem] = []

        init(title: String, image: NSImage? = nil, action: @escaping () -> Void) {
            self.title = title
            self.image = image
            self.action = action
        }

        init(title: String, children: [MenuItem]) {
            self.title = title
            self.action = {}
            self.children = children
        }

        private init() {
            title = ""
            action = nil
        }

        static let separator = MenuItem()
    }

    let onHover: (Bool) -> Void
    let menuItems: [MenuItem]
    // A tab's row: the tab it drags, and what a click on it does, for a window that isn't key (see TrackingView).
    var dragTab: TabModel? = nil
    var onPress: (() -> Void)? = nil

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: TrackingView, context: Context) {
        view.onHover = onHover
        view.menuItems = menuItems
        view.dragTab = dragTab
        view.onPress = onPress
    }

    final class TrackingView: NSView, NSDraggingSource {
        var onHover: ((Bool) -> Void)?
        var menuItems: [MenuItem] = []
        weak var dragTab: TabModel?
        var onPress: (() -> Void)?
        private var pressLocation: NSPoint?
        private var isDragging = false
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
            RightClickDiagnostics.record("monitor installed")
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { event in
                let isRightClick = event.type == .rightMouseDown || event.modifierFlags.contains(.control)
                // NB: A press on a row of a window that isn't key goes to the row's own view (see hitTest), which brings
                //     the window forward itself; this only says what was pressed.
                if !isRightClick, let window = event.window {
                    nonisolated(unsafe) let event = event
                    MainActor.assumeIsolated {
                        BrowserController.log("left press: on a sidebar row \(view(under: event) != nil), outside the page \(isOutsidePage(event)), window key \(window.isKeyWindow), app active \(NSApp.isActive)")
                    }
                    return event
                }
                guard isRightClick else { return event }
                // NB: AppKit calls local monitors on the main thread.
                nonisolated(unsafe) let event = event
                let handled = MainActor.assumeIsolated {
                    SecondaryClick.note(event)
                    guard let view = view(under: event) else { return false }
                    view.showMenu(for: event)
                    return true
                }
                return handled ? nil : event
            }
        }

        // Whether a press is on the window but not its page.
        private static func isOutsidePage(_ event: NSEvent) -> Bool {
            guard let window = event.window, let contentView = window.contentView else { return false }
            let point = contentView.superview.map { $0.convert(event.locationInWindow, from: nil) } ?? event.locationInWindow
            var view = contentView.hitTest(point)
            guard view != nil else { return false }
            while let current = view {
                if current is LBPageView { return false }
                view = current.superview
            }
            return true
        }

        // NB: Only a view the user sees under the pointer. What the window hit-tests there must be the view's own: one
        //     that holds it (as a List row's cell holds its row's), or one beside it in what holds it (as SwiftUI's own
        //     views of a tile are). A click on the page, or on what SwiftUI keeps alive unseen, doesn't count. Of those
        //     left, the smallest is the one most in front.
        private static func view(under event: NSEvent) -> TrackingView? {
            views.removeAll { $0.view == nil }
            guard let window = event.window, let contentView = window.contentView else {
                RightClickDiagnostics.record("no window")
                return nil
            }
            let pointInSuperview = contentView.superview.map { $0.convert(event.locationInWindow, from: nil) } ?? event.locationInWindow
            guard let hit = contentView.hitTest(pointInSuperview) else {
                RightClickDiagnostics.record("nothing hit at \(event.locationInWindow)")
                return nil
            }
            var chain: [String] = []
            var ancestor: NSView? = hit
            while let current = ancestor {
                chain.append(String(describing: type(of: current)))
                if current is LBPageView {
                    RightClickDiagnostics.record("the page at \(event.locationInWindow), hit \(chain.joined(separator: " < "))")
                    return nil
                }
                ancestor = current.superview
            }
            // NB: Each view's place in the window, exactly: its bounds where they are visible, in window coordinates.
            var best: TrackingView?
            var bestArea = CGFloat.infinity
            var described: [String] = []
            for entry in views {
                guard let view = entry.view, view.window === window, !view.isHiddenOrHasHiddenAncestor, let superview = view.superview else { continue }
                let rectInWindow = view.convert(view.visibleRect.intersection(view.bounds), to: nil)
                guard !rectInWindow.isEmpty, rectInWindow.contains(event.locationInWindow) else { continue }
                let titles = view.menuItems.compactMap { $0.action == nil ? nil : $0.title }.prefix(1).joined()
                described.append("\(titles) \(Int(rectInWindow.minX)),\(Int(rectInWindow.minY)) \(Int(rectInWindow.width))x\(Int(rectInWindow.height))")
                guard view.isDescendant(of: hit) || hit.isDescendant(of: superview) else { continue }
                let area = rectInWindow.width * rectInWindow.height
                if area < bestArea {
                    best = view
                    bestArea = area
                }
            }
            RightClickDiagnostics.record("at \(event.locationInWindow): hit \(chain.prefix(6).joined(separator: " < ")); under the point: \(described.joined(separator: "; ")); menu \(best.map { $0.menuItems.compactMap { $0.action == nil ? nil : $0.title }.joined(separator: ", ") } ?? "none")")
            return best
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
            setInside(isUnderPointer)
            // NB: And one that is then laid out elsewhere gets no exit event: eight tabs opened at once each appeared
            //     under the pointer and all stayed lit. So it asks again once the list has settled.
            if isInside {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.checkStillInside() }
            }
        }

        // Whether the user sees the pointer over this row.
        // NB: Not when another window covers this one there: the pointer's place in a window says nothing of what is
        //     above it, and a background window's rows lit under a pointer that was over another app.
        private var isPointerOverWindow: Bool {
            guard let window, window.isVisible else { return false }
            return NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == window.windowNumber
        }

        private var isUnderPointer: Bool {
            guard let window, isPointerOverWindow else { return false }
            return visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
        }

        private func checkStillInside() {
            if isInside, !isUnderPointer {
                setInside(false)
            }
        }

        // Every lit row asks again whether the pointer is over it, after the rows moved together under a still pointer,
        // as when compact mode's sidebar slides in.
        static func checkAllStillInside() {
            for other in views {
                other.view?.checkStillInside()
            }
        }

        // NB: A row is first given more room than it ends with, and no exit event comes when it shrinks.
        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            checkStillInside()
        }

        override func setFrameOrigin(_ newOrigin: NSPoint) {
            super.setFrameOrigin(newOrigin)
            checkStillInside()
        }

        override func mouseEntered(with event: NSEvent) {
            setInside(isPointerOverWindow)
            // Only one row is under the pointer: any other that still believes it is asks again.
            for other in Self.views where other.view !== self {
                other.view?.checkStillInside()
            }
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
        // NB: SwiftUI's view of a window that isn't key takes a press only to bring the window forward, so a tab couldn't
        //     be clicked or dragged out of it in one go. There this view takes the press over a tab's row itself: it brings
        //     the window forward, and a drag starts the tab's drag as SwiftUI's would, or a click shows the tab. In the key
        //     window it lets every press through to SwiftUI.
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let window, !window.isKeyWindow, dragTab != nil, frame.contains(point) else { return nil }
            return self
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
            true
        }

        override func mouseDown(with event: NSEvent) {
            pressLocation = event.locationInWindow
            isDragging = false
            BrowserController.log("press on a row of a window not in front: tab \(dragTab.map { String($0.id) } ?? "none")")
            window?.makeKeyAndOrderFront(nil)
        }

        override func mouseDragged(with event: NSEvent) {
            guard !isDragging, let start = pressLocation, let tab = dragTab else { return }
            let moved = hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y)
            guard moved >= 4 else { return }
            isDragging = true
            let item = NSDraggingItem(pasteboardWriter: TabDragItem.pasteboardItem(for: tab))
            item.setDraggingFrame(bounds, contents: nil)
            BrowserController.log("tab drag starts from a window not in front: tab \(tab.id)")
            beginDraggingSession(with: [item], event: event, source: self)
        }

        override func mouseUp(with event: NSEvent) {
            defer { pressLocation = nil }
            guard !isDragging, pressLocation != nil else { return }
            onPress?()
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .withinApplication ? .move : .copy
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            isDragging = false
        }

        override func isAccessibilityElement() -> Bool {
            false
        }

        // NB: Opened on the next turn, at the pointer, as the page's menu is: opened inside the app's mouse monitor, the
        //     menu ran where assistive apps didn't see it.
        func showMenu(for event: NSEvent) {
            let menu = makeMenu()
            let location = convert(event.locationInWindow, from: nil)
            BrowserController.log("row menu opens: \(menu.items.filter { !$0.isSeparatorItem }.map(\.title).joined(separator: "|"))")
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil else { return }
                menu.popUp(positioning: nil, at: location, in: self)
            }
        }

        private func makeMenu(_ items: [MenuItem]? = nil) -> NSMenu {
            let menu = NSMenu()
            for item in items ?? menuItems {
                guard let action = item.action else {
                    menu.addItem(.separator())
                    continue
                }
                if !item.children.isEmpty {
                    let parent = NSMenuItem(title: item.title, action: nil, keyEquivalent: "")
                    parent.submenu = makeMenu(item.children)
                    menu.addItem(parent)
                    continue
                }
                let menuItem = NSMenuItem(title: item.title, action: #selector(MenuAction.runAction), keyEquivalent: "")
                menuItem.image = item.image
                let title = item.title
                let target = MenuAction {
                    RightClickDiagnostics.record("ran \(title)")
                    BrowserController.log("row menu item picked: \(title)")
                    action()
                }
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

    // Every browser window, for the drag's log: number, frame (AppKit's, from the bottom left), Spaces, shown or not,
    // and whether it holds the tab.
    static func logWindows(holding tab: TabModel?) {
        for model in BrowserController.shared.allWindows {
            let frame = model.nsWindow?.frame ?? .zero
            let holds = tab.map { model.contains(viewID: $0.id) } ?? false
            BrowserController.log("  window \(model.nsWindow?.windowNumber ?? 0): frame \(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))×\(Int(frame.height)), visible \(model.nsWindow?.isVisible ?? false), key \(model.nsWindow?.isKeyWindow ?? false), popup \(model.isPopup), private \(model.isPrivate), Spaces \(model.spaces.map(\.name).joined(separator: "/")), active \(model.activeSpace.name), tabs \(model.tabs.count), holds the tab \(holds)")
        }
    }

    // The same as the item provider's, for a drag AppKit starts: the tab's mark as text, and its page's address.
    static func pasteboardItem(for tab: TabModel) -> NSPasteboardItem {
        BrowserController.log("tab drag starts: tab \(tab.id), pinned \(tab.isPinned), from AppKit")
        let item = NSPasteboardItem()
        item.setString("\(prefix)\(tab.id)", forType: .string)
        if let url = tab.url {
            item.setString(url.absoluteString, forType: .URL)
        }
        return item
    }

    static func itemProvider(for tab: TabModel) -> NSItemProvider {
        BrowserController.log("tab drag starts: tab \(tab.id), pinned \(tab.isPinned), pointer at \(Int(NSEvent.mouseLocation.x)),\(Int(NSEvent.mouseLocation.y)); windows:")
        logWindows(holding: tab)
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
        case space(String)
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
            let tab = BrowserController.shared.tab(withID: viewID)
            // NB: The window the tab is in, other than the one it was dropped in, if any: a tab a window still listed
            //     after it left must not make a drop from another window look like one from this window.
            let source = tab.flatMap { tab in
                BrowserController.shared.allWindows.first { $0 !== window && $0.contains(viewID: tab.id) }
                    ?? BrowserController.shared.window(containingTab: tab)
            }
            let fromThisWindow = source === window
            BrowserController.log("tab dropped: \(destination), tab found \(tab != nil), from this window \(fromThisWindow), windows holding it \(tab.map { tab in BrowserController.shared.allWindows.filter { $0.contains(viewID: tab.id) }.count } ?? 0)")
            let describe = { (model: WindowModel?) -> String in
                guard let model else { return "none" }
                let frame = model.nsWindow?.frame ?? .zero
                return "window \(model.nsWindow?.windowNumber ?? 0) at \(Int(frame.minX)),\(Int(frame.minY)) with Spaces \(model.spaces.map(\.name).joined(separator: "/")), active \(model.activeSpace.name)"
            }
            BrowserController.log("tab dropped in \(describe(window)); the tab is in \(describe(source)); the pointer at \(Int(NSEvent.mouseLocation.x)),\(Int(NSEvent.mouseLocation.y)); windows:")
            logWindows(holding: tab)
            guard let tab else { return }
            switch destination {
            case .list(let index):
                // A tile dragged onto the list is unpinned.
                if tab.isPinned, let source {
                    source.unpin(tab)
                }
                BrowserController.shared.move(tab, to: window, at: index)
            case .tiles:
                // A tab dragged onto the tiles is pinned, from whichever window it was in.
                BrowserController.shared.move(tab, to: window)
                window.pin(tab)
            case .space(let spaceID):
                // A tab dragged onto a Space's button goes in that Space. Into another container, a tab of this window's
                // list is reopened there once the user agrees (LAD-54). A tab from another window comes to this one
                // all the same: into that Space if its pages can go there, or else into a Space of their container.
                if tab.isPinned, let source {
                    source.unpin(tab)
                }
                if !fromThisWindow {
                    BrowserController.shared.move(tab, to: window)
                    if window.canMove(tab, toSpace: spaceID) {
                        window.move(tab, toSpace: spaceID)
                    }
                    window.select(tab)
                    return
                }
                guard window.canMove(tab, toSpace: spaceID) else {
                    window.requestMove(tab, toSpace: spaceID)
                    return
                }
                window.move(tab, toSpace: spaceID)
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
            window.moveTab(tab, toListIndex: index)
        case .tiles:
            window.pin(tab)
        case .space(let spaceID):
            window.move(tab, toSpace: spaceID)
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
                    .help(LBHub.unhandledMessageNames.joined(separator: ", "))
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
            return "Hub: ended with status \(LBHub.exitStatus). Is another Spinne using this profile?"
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
    let window: WindowModel
    let heartbeat: Int
    let frameModel: PageFrameModel

    private var spaceState: String {
        let index = (window.spaces.firstIndex { $0.id == window.activeSpaceID } ?? 0) + 1
        let count = window.listTabs.count
        return "space \(index) of \(window.spaces.count): \(window.activeSpace.name) · \(count) \(count == 1 ? "tab" : "tabs")"
    }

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
            // NB: Read again on every tick, like the heartbeat.
            Text(verbatim: "picker requests: \(LBHub.pickerRequestLog)")
                .accessibilityIdentifier("picker-requests")
            Text(verbatim: "spelling: \(LBHub.spellCheckSummary)")
                .accessibilityIdentifier("spell-state")
            Text(verbatim: "keys: \(LBPageView.keyLog)")
                .accessibilityIdentifier("key-log")
            // Whether the app started the Hub and connected to it (LAD-9). Read again on every tick.
            HubStatusView(tick: heartbeat)
            // Where the session store keeps the windows and tabs for the next launch (LAD-17).
            Text(verbatim: "Sessions: \(LBSession.databasePath ?? "in memory only")")
                .help(LBSession.databasePath ?? "in memory only")
                .accessibilityIdentifier("session-store")
            // The Space the window shows (LAD-47), and how many tabs its list has.
            Text(verbatim: spaceState)
                .accessibilityIdentifier("space-state")
            // What the last right click in the sidebar found (LAD-48).
            Text(verbatim: "right click: \(RightClickDiagnostics.shared.last)")
                .accessibilityIdentifier("right-click-state")
            if let tab {
                TabStatusView(tab: tab, window: window)
            }
            // What the page view shows (LAD-11), in device pixels.
            // NB: verbatim, so that the sizes don't get thousands separators.
            Text(verbatim: "\(frameModel.hasPresentedFrame ? "frame shown" : "no frame yet") · viewport \(Int(frameModel.viewportSize.width))×\(Int(frameModel.viewportSize.height))")
                .accessibilityIdentifier("page-frame")
        }
        .font(.system(size: 9).monospacedDigit())
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.white.opacity(0.6))
        .lineLimit(1)
        .truncationMode(.middle)
    }
}

// What the tab reports.
private struct TabStatusView: View {
    let tab: TabModel
    let window: WindowModel

    // "none", or what waits: "alert pending", "confirm pending", "prompt pending" or "beforeunload pending", then the
    // pickers that are open.
    private var pageDialogState: String {
        var parts: [String] = []
        if let prompt = window.beforeUnloadPrompt, prompt.tabID == tab.id {
            parts.append("beforeunload pending")
        }
        switch tab.pageDialog?.kind {
        case .alert: parts.append("alert pending")
        case .confirm: parts.append("confirm pending")
        case .prompt: parts.append("prompt pending")
        default: break
        }
        if let dropdown = tab.selectDropdown { parts.append("dropdown \(dropdown.items.count) items") }
        if let picker = tab.datePicker { parts.append("date picker \(picker.inputType)") }
        if tab.isFilePickerOpen { parts.append("file picker") }
        if tab.isColorPickerOpen { parts.append("color picker") }
        return parts.isEmpty ? "none" : parts.joined(separator: " · ")
    }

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
            // What the page waits on the user for (LAD-34).
            Text(verbatim: pageDialogState)
                .accessibilityIdentifier("page-dialog-state")
            Text(verbatim: "dropdowns: \(tab.dropdownLog) · showing view \(window.selectedTabID ?? 0)")
                .accessibilityIdentifier("dropdown-log")
            // The last right-click menu's items (LAD-30). Read each heartbeat.
            Text(verbatim: "context-menu: \(tab.contextMenuLog)")
                .accessibilityIdentifier("context-menu-log")
        }
    }
}


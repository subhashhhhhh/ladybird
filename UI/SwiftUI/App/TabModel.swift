/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import AppKit
import LadybirdBridge
import Observation

// One tab, as SwiftUI views see it. Mirrors an LBTab's properties, and is refreshed whenever the engine changes them.
@Observable
@MainActor
final class TabModel: Identifiable {
    private(set) var title = ""
    private(set) var url: URL?
    private(set) var siteForDisplay = ""
    private(set) var isLoading = false
    // The page plays sound, or is muted; uses the camera or the microphone.
    private(set) var isPlayingAudio = false
    // The items of the context menu shown last, for the tester's checks.
    private(set) var contextMenuLog = ""
    private(set) var isMuted = false
    private(set) var usesCamera = false
    private(set) var usesMicrophone = false
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var zoomLevel = 1.0
    private(set) var favicon: NSImage?
    // When the tab was last the one shown, before another was: the command bar lists recent tabs by it (LAD-58).
    @ObservationIgnored var lastShownAt = Date.distantPast

    // How many times the engine told this tab about a change. For tests and the debug card.
    private(set) var changeCount = 0

    let viewID: UInt64
    // A private tab's cookies, storage and history stay apart, and go when the private session ends.
    let isPrivate: Bool
    private let tab: LBTab
    // For the page view, which shows this tab's page.
    var bridgeTab: LBTab? { tab.isClosed ? nil : tab }
    // For the session store (LBSession), which keeps the tab by its LBTab.
    var sessionTab: LBTab { tab }
    // The window the session store has the tab in, 0 if it doesn't keep the tab (as a private one).
    var sessionWindowID: Int64 = 0

    // The Space of the window the tab is listed in. Nil for a tile, which every Space shows.
    var spaceID: String?
    // The folder of its Space's list the tab is in, if any (LAD-51).
    var folderID: String?
    // A pinned tile's address: the URL it had when it was pinned, which it can go back to. Nil for a tab in the list.
    var pinnedURL: URL?
    var isPinned: Bool { pinnedURL != nil }
    // The tile's page is on another site than the one it was pinned at, so the sidebar offers to go back.
    var hasLeftPinnedSite: Bool {
        guard let pinnedURL, let url else { return false }
        return !LBEnvironment.isURL(url, sameSiteAs: pinnedURL)
    }

    nonisolated var id: UInt64 { viewID }

    // What the page asks of its tab's window: to show the tab, or to close it (window.close()).
    var onActivateRequest: (() -> Void)?
    // The page asks to go full screen, or to leave it (LAD-39).
    var onFullscreenRequest: (() -> Void)?

    // The password manager (LAD-56). A sign-in waits until the page shows whether it worked; then the tab offers to
    // save it. The fill menu shows when the user reaches a sign-in field of an origin with saved accounts.
    struct PasswordOffer: Equatable {
        let origin: String
        let username: String
        fileprivate(set) var password: String
        let isUpdate: Bool
        var site: String { PasswordStore.site(ofOrigin: origin) }
    }
    struct PasswordFill: Equatable {
        let origin: String
        let fieldRect: CGRect
        let accounts: [PasswordStore.Account]
    }
    private(set) var passwordOffer: PasswordOffer?
    private(set) var passwordFill: PasswordFill?
    private struct PendingSignIn {
        let id = UUID()
        let origin: String
        let username: String
        let password: String
        var hasLoaded = false
    }
    private var pendingSignIn: PendingSignIn?
    var onExitFullscreenRequest: (() -> Void)?
    // The site holding the pointer, while it does.
    private(set) var pointerLockHost: String?
    // A screenshot being taken (LAD-43): the page's frame, frozen for the user to select part of.
    private(set) var screenshotFrame: NSImage?
    private(set) var isTakingScreenshot = false
    // The area being dragged out on the page view, in fractions of the page's size.
    private(set) var screenshotSelection: CGRect?
    var onPointerLockChange: (() -> Void)?
    var onCloseRequest: (() -> Void)?
    // The page asks whether to leave it (beforeunload). The window asks the user and answers once: true to leave.
    var onBeforeUnloadRequest: ((@escaping (Bool) -> Void) -> Void)?

    // A dialog the page shows (alert(), confirm() or prompt()), which waits for the user. It shows over the tab's page
    // whenever the tab is shown; a tab in the background keeps it until the user comes to it.
    struct PageDialog: Identifiable {
        let id = UUID()
        let kind: LBPageDialogKind
        // Who asks: "example.com says".
        let title: String
        let message: String
        // What a prompt holds, which starts as the page's default.
        var text: String
        // After the first dialog of a page, the user can stop it from showing more.
        let offersToBlockFurtherDialogs: Bool
        var blocksFurtherDialogs = false
        // Bumped when WebDriver changes the text, so the field selects it again.
        var textRevision = 0
    }
    var pageDialog: PageDialog?
    // A dialog waits in a tab the user isn't looking at.
    var hasWaitingDialog: Bool { pageDialog != nil || datePicker != nil }
    private var dialogsShownByDocument = 0
    private var dialogsAreBlockedForDocument = false
    private var dialogsAreSuppressedUntilNavigation = false
    private var documentURL: URL?

    // A <select>'s dropdown, which opens at a point of the page view, in points from its top-left.
    struct SelectDropdown: Identifiable {
        var id = UUID()
        let position: CGPoint
        let minimumWidth: CGFloat
        let items: [LBSelectItem]
    }
    var selectDropdown: SelectDropdown?
    // For the tester's checks: how many dropdowns opened and closed, and how the last closed.
    private(set) var dropdownLog = "opened 0, closed 0"
    private var dropdownsOpened = 0
    private var dropdownsClosed = 0

    // An <input> that picks a date, month, week, time or both, as text in the form HTML gives for its type.
    struct DatePicker: Identifiable {
        let id = UUID()
        let inputType: String
        var value: String
        let minimum: String
        let maximum: String
    }
    var datePicker: DatePicker?

    // Find in page (LAD-33): the bar over the page, what it looks for, and what the page found, as "2 of 5" or
    // "No matches" (nil while there is no query, or the page hasn't answered).
    // The site's permission prompt shown over the page, if any (LAD-35).
    private(set) var permissionPrompt: LBPermissionPrompt?
    // The step of a passkey ceremony to show (LAD-36), or nil.
    private(set) var passkeyPrompt: LBPasskeyPrompt?
    // A page asks to open a link in another app (LAD-42). One at a time: another while one shows is turned down.
    struct ExternalURLConfirmation: Identifiable {
        let id = UUID()
        let title: String
        let message: String
        let url: String
        let openTitle: String
        let answer: (Bool) -> Void
    }
    private(set) var externalURLConfirmation: ExternalURLConfirmation?
    // The page's site, and its permissions, for the site settings popover.
    private(set) var permissionSite: String?
    private(set) var sitePermissions: [LBSitePermission] = []
    // The page's process crashed: the tab shows a crash screen with Reload instead of the page (LAD-40).
    // Translation (LAD-43): the address field offers it while the Hub does, for the page's language.
    // The Debug menu's tab performance monitor (LAD-45), while the Hub sends it.
    private(set) var performanceStatsText: String?
    private(set) var performanceStatsNote: String?
    // The content blocker on the page (LAD-24).
    private(set) var contentBlockingState: LBContentBlockingState = .unavailable
    private(set) var contentBlockingSite: String?
    private(set) var blockedResources: [LBBlockedResource] = []
    private(set) var canToggleContentBlocking = false
    @ObservationIgnored private var contentBlockingUpdateIsScheduled = false
    private(set) var translationOffered = false
    private(set) var isTranslated = false
    private(set) var isDownloadingTranslationLanguages = false
    private(set) var showsCrashScreen = false
    private(set) var crashWasForMemoryLimit = false
    private(set) var crashedURL = ""

    private(set) var isFindBarOpen = false
    private(set) var findQuery = ""
    private(set) var findIsCaseSensitive = false
    private(set) var findResult: String?
    // The link the pointer is over, shown at the foot of the page.
    private(set) var hoveredLink: String?
    // The page waits on the user to let it read the clipboard.
    private(set) var asksToPaste = false
    // Why a form wasn't sent, by the field to fix, for a few seconds.
    struct ValidationMessage: Equatable {
        let id = UUID()
        let text: String
        let position: CGPoint
    }
    private(set) var validationMessage: ValidationMessage?
    @ObservationIgnored private var validationMessageTask: Task<Void, Never>?
    // Counts up for each ⌘F, so that the bar's field takes the keyboard again, with its text selected.
    private(set) var findFocusRequests = 0

    // The pickers that are windows of their own (files and colors), which the window opens for the tab.
    var onFilePickerRequest: ((_ allowsMultipleFiles: Bool, _ acceptedTypeIdentifiers: [String]) -> Void)?
    var onColorPickerRequest: ((NSColor) -> Void)?
    private(set) var isFilePickerOpen = false
    private(set) var isColorPickerOpen = false

    // A new, blank tab. Nil if the Hub isn't connected.
    // In a container, if one is named (LAD-26).
    convenience init?(isPrivate: Bool = false, container: String? = nil) {
        guard let tab = LBTab.openPrivateTab(isPrivate, container: container) else { return nil }
        self.init(tab: tab)
    }

    // The container the tab's pages keep their cookies, storage and caches in, or nil for the ordinary session's.
    var containerID: String? { tab.containerID }

    // A tab the engine opened, as for a link opened in a new tab.
    init(tab: LBTab) {
        self.tab = tab
        self.viewID = tab.viewID
        self.isPrivate = tab.isPrivate
        refresh()
        // NB: LBTab calls these on the main thread, from the engine's event loop inside the main run loop.
        tab.onChange = { [weak self] in
            MainActor.assumeIsolated { self?.refresh() }
        }
        tab.onActivateRequest = { [weak self] in
            MainActor.assumeIsolated { self?.onActivateRequest?() }
        }
        tab.onCloseRequest = { [weak self] in
            MainActor.assumeIsolated { self?.onCloseRequest?() }
        }
        tab.onDialogRequest = { [weak self] kind, message, defaultText in
            MainActor.assumeIsolated { self?.showDialog(kind, message: message, defaultText: defaultText) }
        }
        tab.onDialogTextChange = { [weak self] text in
            MainActor.assumeIsolated {
                guard let self, self.pageDialog?.kind == .prompt else { return }
                self.pageDialog?.text = text
                self.pageDialog?.textRevision += 1
            }
        }
        tab.onDialogAcceptRequest = { [weak self] in
            MainActor.assumeIsolated { self?.answerDialog(accepted: true) }
        }
        tab.onDialogDismissRequest = { [weak self] in
            MainActor.assumeIsolated { self?.answerDialog(accepted: false) }
        }
        tab.onBrowserInitiatedNavigation = { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                // NB: The page is going, and dialogs its unload handlers show would only be in the way, as in the Qt
                //     frontend.
                self.dialogsAreSuppressedUntilNavigation = true
                self.answerDialog(accepted: false)
                self.closeSelectDropdown(itemID: nil, reason: "navigation")
                self.closeDatePicker(value: nil)
            }
        }
        tab.onSelectDropdownRequest = { [weak self] position, minimumWidth, items in
            MainActor.assumeIsolated {
                guard let self else { return }
                var dropdown = SelectDropdown(position: position, minimumWidth: minimumWidth, items: items)
                if let open = self.selectDropdown {
                    // NB: The page can send new items for the dropdown that is open. It stays the same menu: a new one
                    //     in its place would have the old one close on its way out, with nothing picked.
                    dropdown.id = open.id
                } else {
                    self.dropdownsOpened += 1
                    self.dropdownLog = "opened \(self.dropdownsOpened), closed \(self.dropdownsClosed)"
                }
                self.selectDropdown = dropdown
            }
        }
        tab.onSelectDropdownClosedByPage = { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.selectDropdown != nil else { return }
                // NB: Nothing is answered: the page closed it, and the bridge has already forgotten it.
                self.selectDropdown = nil
                self.dropdownsClosed += 1
                self.dropdownLog = "opened \(self.dropdownsOpened), closed \(self.dropdownsClosed) (last: closed by the page)"
            }
        }
        tab.onFullscreenRequest = { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let request = self.onFullscreenRequest {
                    request()
                } else {
                    self.tab.denyFullscreen()
                }
            }
        }
        tab.onExitFullscreenRequest = { [weak self] in
            MainActor.assumeIsolated { self?.onExitFullscreenRequest?() }
        }
        tab.onPerformanceStatsChange = { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.performanceStatsText = self.tab.performanceStatsText
                self.performanceStatsNote = self.tab.performanceStatsNote
            }
        }
        // NB: A page can block many requests in a burst while it loads, so the shield catches up with them at most ten
        //     times a second, as the Qt frontend's popover does.
        tab.onContentBlockingChange = { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.contentBlockingUpdateIsScheduled else { return }
                self.contentBlockingUpdateIsScheduled = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.contentBlockingUpdateIsScheduled = false
                        self.contentBlockingState = self.tab.contentBlockingState
                        self.contentBlockingSite = self.tab.contentBlockingSite
                        self.blockedResources = self.tab.blockedResources
                        self.canToggleContentBlocking = self.tab.canToggleContentBlocking
                    }
                }
            }
        }
        tab.onScreenshotSelection = { [weak self] rect, ended in
            MainActor.assumeIsolated { self?.dragScreenshotArea(rect, ended: ended) }
        }
        tab.onScreenshotRequest = { [weak self] in
            MainActor.assumeIsolated { self?.startScreenshot() }
        }
        tab.onPointerLockChange = { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pointerLockHost = self.tab.pointerLockHost
                self.onPointerLockChange?()
            }
        }
        tab.onExternalURLConfirmationRequest = { [weak self] title, message, url, openTitle, answer in
            MainActor.assumeIsolated {
                guard let self, self.externalURLConfirmation == nil else {
                    answer(false)
                    return
                }
                self.externalURLConfirmation = ExternalURLConfirmation(title: title, message: message, url: url, openTitle: openTitle, answer: answer)
            }
        }
        tab.onPasskeyPromptChange = { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.passkeyPrompt = self.tab.passkeyPrompt
            }
        }
        tab.onPermissionPromptChange = { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.permissionPrompt = self.tab.permissionPrompt
            }
        }
        tab.onSubmitSignInForm = { [weak self] url, username, password in
            MainActor.assumeIsolated { self?.signInFormWasSubmitted(url: url, username: username, password: password) }
        }
        tab.onShowValidationMessage = { [weak self] text, position in
            MainActor.assumeIsolated { self?.showValidationMessage(text, at: position) }
        }
        tab.onPasteRequestChange = { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.asksToPaste = self.tab.asksToPaste
            }
        }
        tab.onLinkHover = { [weak self] url in
            MainActor.assumeIsolated { self?.hoveredLink = url }
        }
        tab.onCheckForSignInForm = { [weak self] showsSignInForm in
            MainActor.assumeIsolated { self?.signInCheckFinished(showsSignInForm: showsSignInForm) }
        }
        tab.onInteractWithSignInField = { [weak self] url, rect in
            MainActor.assumeIsolated { self?.userReachedSignInField(url: url, rect: rect) }
        }
        tab.onFindResult = { [weak self] current, total in
            MainActor.assumeIsolated {
                guard let self, self.isFindBarOpen, !self.findQuery.isEmpty else { return }
                if total < 0 {
                    self.findResult = nil
                } else if total == 0 {
                    self.findResult = "No matches"
                } else {
                    self.findResult = "\(current + 1) of \(total)"
                }
            }
        }
        tab.onDatePickerRequest = { [weak self] inputType, value, minimum, maximum in
            MainActor.assumeIsolated {
                self?.datePicker = DatePicker(inputType: inputType, value: value, minimum: minimum, maximum: maximum)
            }
        }
        tab.onFilePickerRequest = { [weak self] allowsMultipleFiles, types in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isFilePickerOpen = true
                guard let handler = self.onFilePickerRequest else {
                    self.closeFilePicker(paths: [])
                    return
                }
                handler(allowsMultipleFiles, types)
            }
        }
        tab.onColorPickerRequest = { [weak self] color in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isColorPickerOpen = true
                guard let handler = self.onColorPickerRequest else {
                    self.updateColorPicker(nil, closed: true)
                    return
                }
                handler(color)
            }
        }
        tab.onBeforeUnloadRequest = { [weak self] answer in
            MainActor.assumeIsolated {
                guard let handler = self?.onBeforeUnloadRequest else {
                    answer(true)
                    return
                }
                handler(answer)
            }
        }
    }

    // Whether closing the page may need the user's word, as it listens for beforeunload.
    var needsBeforeUnloadCheck: Bool { tab.needsBeforeUnloadCheck }

    // Asks the page (and through it, maybe the user) whether it may close. Calls back once.
    func requestClosePreflight(_ completion: @escaping (Bool) -> Void) {
        tab.requestClosePreflight { mayClose in
            MainActor.assumeIsolated { completion(mayClose) }
        }
    }

    // MARK: Dialogs and pickers

    private func showDialog(_ kind: LBPageDialogKind, message: String, defaultText: String?) {
        if dialogsAreSuppressedUntilNavigation || dialogsAreBlockedForDocument {
            tab.answerDialogAccepted(false, text: nil)
            return
        }
        dialogsShownByDocument += 1
        pageDialog = PageDialog(
            kind: kind,
            title: Self.dialogTitle(for: url),
            message: message,
            text: defaultText ?? "",
            offersToBlockFurtherDialogs: dialogsShownByDocument > 1)
    }

    // A dialog says which site it comes from, as other browsers' do, so that a page can't pass one off as the browser's.
    private static func dialogTitle(for url: URL?) -> String {
        // NB: A page with no host (as a data: URL), whose origin is opaque, can't be named.
        guard let url, let host = url.host(percentEncoded: false), !host.isEmpty else { return "This page says" }
        let name = url.port.map { "\(host):\($0)" } ?? host
        return "\(name) says"
    }

    // Answers the page's dialog: OK, or Cancel (or the dialog going away). A prompt answers with its text.
    func answerDialog(accepted: Bool) {
        guard let dialog = pageDialog else { return }
        if UserDefaults.standard.bool(forKey: "LadybirdLogDialogs") {
            NSLog("Ladybird answers a dialog (accepted: %d) from:\n%@", accepted, Thread.callStackSymbols.prefix(12).joined(separator: "\n"))
        }
        pageDialog = nil
        if dialog.blocksFurtherDialogs {
            dialogsAreBlockedForDocument = true
        }
        tab.answerDialogAccepted(accepted, text: dialog.kind == .prompt ? dialog.text : nil)
    }

    func closeSelectDropdown(itemID: UInt32?, reason: String = "picked") {
        guard selectDropdown != nil else { return }
        selectDropdown = nil
        dropdownsClosed += 1
        dropdownLog = "opened \(dropdownsOpened), closed \(dropdownsClosed) (last: \(itemID.map { "\(reason) \($0)" } ?? "\(reason) nothing"))"
        tab.closeSelectDropdown(withItemID: itemID.map { Int64($0) } ?? -1)
    }

    func closeDatePicker(value: String?) {
        guard datePicker != nil else { return }
        datePicker = nil
        tab.closeDatePicker(withValue: value)
    }

    func closeFilePicker(paths: [String]) {
        guard isFilePickerOpen else { return }
        isFilePickerOpen = false
        tab.closeFilePicker(withPaths: paths)
    }

    func updateColorPicker(_ color: NSColor?, closed: Bool) {
        guard isColorPickerOpen else { return }
        if closed {
            isColorPickerOpen = false
        }
        tab.updateColorPicker(color, closed: closed)
    }

    // Spinne's own page for the tab's address (Settings, Bookmarks, History, Downloads), shown in the page's place.
    var nativePage: NativePage? { showsEnginePage ? nil : NativePage(url: url) }
    // Asked for from Settings' "Every setting": the engine's page at that address, not Spinne's.
    var showsEnginePage = false

    // The name the tab goes by in the sidebar and the window's title.
    var displayTitle: String {
        if let nativePage, title.isEmpty { return nativePage.rawValue.capitalized }
        if !title.isEmpty { return title }
        if !siteForDisplay.isEmpty { return siteForDisplay }
        return "New Tab"
    }

    func matchViewport(of other: TabModel) {
        guard let otherTab = other.bridgeTab else { return }
        tab.matchViewport(of: otherTab)
    }

    // Loads what was typed into the address field. False if it isn't a URL or something to make one of.
    @discardableResult
    func load(userInput: String) -> Bool {
        leavePage()
        return tab.loadUserInput(userInput)
    }

    // Closes the page now, so it stops running. The window calls this when it closes: SwiftUI may keep the window's
    // state, and with it this model, for a while after.
    func close() {
        answerExternalURLConfirmation(false)
        endScreenshot()
        tab.close()
        refresh()
    }

    var isClosed: Bool { tab.isClosed }

    func load(_ url: URL) {
        leavePage()
        tab.load(url)
    }
    func goBack() {
        leavePage()
        tab.goBack()
    }
    func goForward() {
        leavePage()
        tab.goForward()
    }
    func reload() {
        leavePage()
        tab.reload()
    }

    // ⌘F: opens the bar, or takes the keyboard to it. On opening, a text selection in the page is what it looks for, as
    // in the Qt frontend.
    func openFindBar() {
        // NB: Spinne's own pages have their own search; Find would search the engine's page hidden under them.
        guard nativePage == nil else { return }
        findFocusRequests += 1
        guard !isFindBarOpen else { return }
        isFindBarOpen = true
        tab.requestSelectedText { [weak self] text in
            MainActor.assumeIsolated {
                guard let self, self.isFindBarOpen, let text, !text.contains("\n") else { return }
                self.find(text)
                self.findFocusRequests += 1
            }
        }
        if !findQuery.isEmpty {
            find(findQuery)
        }
    }

    func find(_ query: String) {
        findQuery = query
        if query.isEmpty {
            findResult = nil
        }
        tab.find(inPage: query, caseSensitive: findIsCaseSensitive)
    }

    func setFindCaseSensitive(_ isCaseSensitive: Bool) {
        findIsCaseSensitive = isCaseSensitive
        find(findQuery)
    }

    // ⌘G and ⇧⌘G, and Return and ⇧Return in the bar. With the bar closed, they open it.
    func findNext() {
        guard isFindBarOpen, !findQuery.isEmpty else { return openFindBar() }
        tab.findNextMatch()
    }

    func findPrevious() {
        guard isFindBarOpen, !findQuery.isEmpty else { return openFindBar() }
        tab.findPreviousMatch()
    }

    func startScreenshot() {
        guard !isTakingScreenshot, !showsCrashScreen else { return }
        isTakingScreenshot = true
        tab.beginScreenshot { [weak self] frame in
            MainActor.assumeIsolated {
                guard let self, self.isTakingScreenshot else { return }
                // Without a frame, there is nothing to select from, so the visible page is saved as it is.
                guard let frame else {
                    self.tab.saveVisibleScreenshot()
                    self.endScreenshot()
                    return
                }
                self.screenshotFrame = frame
            }
        }
    }

    // The area dragged out so far, in fractions of the page's size; it is saved when the drag ends.
    func dragScreenshotArea(_ rect: CGRect, ended: Bool) {
        guard isTakingScreenshot else { return }
        if ended {
            screenshotSelection = nil
            if rect.width * 1000 >= 4, rect.height * 1000 >= 4 {
                saveScreenshot(of: rect)
            }
        } else {
            screenshotSelection = rect
        }
    }

    // The selection, in fractions of the frame's size.
    func saveScreenshot(of unitRect: CGRect) {
        tab.saveScreenshot(ofFrameRect: unitRect)
        endScreenshot()
    }

    func saveVisibleScreenshot() {
        tab.saveVisibleScreenshot()
        endScreenshot()
    }

    func saveFullPageScreenshot() {
        tab.saveFullPageScreenshot()
        endScreenshot()
    }

    func endScreenshot() {
        guard isTakingScreenshot else { return }
        isTakingScreenshot = false
        screenshotFrame = nil
        screenshotSelection = nil
        tab.endScreenshot()
    }

    func answerExternalURLConfirmation(_ accepted: Bool) {
        guard let confirmation = externalURLConfirmation else { return }
        externalURLConfirmation = nil
        confirmation.answer(accepted)
    }

    func setIsFullscreen(_ isFullscreen: Bool) {
        tab.setIsFullscreen(isFullscreen)
    }

    func denyFullscreen() {
        tab.denyFullscreen()
    }

    func exitFullscreen() {
        tab.exitFullscreen()
    }

    private func showValidationMessage(_ text: String, at position: CGPoint) {
        validationMessageTask?.cancel()
        let message = ValidationMessage(text: text, position: position)
        validationMessage = message
        validationMessageTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, self?.validationMessage?.id == message.id else { return }
            self?.validationMessage = nil
        }
    }

    func hideValidationMessage() {
        validationMessageTask?.cancel()
        validationMessage = nil
    }

    // Escape closes the card over the page that waits on the user (a passkey, a permission, a paste), if one does.
    func closePromptForEscape() -> Bool {
        tab.closePromptForEscape()
    }

    func toggleMute() {
        tab.toggleMute()
    }

    func answerPaste(_ allowed: Bool) {
        tab.answerPaste(allowed)
    }

    func answerPermissionPrompt(_ outcome: LBPermissionOutcome, deviceIndex: Int) {
        tab.answerPermissionPrompt(outcome, deviceIndex: deviceIndex)
    }

    func choosePasskeyOption(_ index: Int) {
        tab.choosePasskeyOption(index)
    }

    func submitPasskeyPin(_ pin: String) {
        tab.submitPasskeyPin(pin)
    }

    func leavePasskeyPrompt() {
        tab.leavePasskeyPrompt()
    }

    func usePhoneForPasskey() {
        tab.usePhoneForPasskey()
    }

    func permissionPromptWasShown() {
        tab.permissionPromptWasShown()
    }

    func openSystemSettingsForPermissionPrompt() {
        tab.openSystemSettingsForPermissionPrompt()
    }

    func closeFindBar() {
        guard isFindBarOpen else { return }
        isFindBarOpen = false
        findResult = nil
        tab.endFindInPage()
    }

    func reloadBypassingCache() {
        leavePage()
        tab.reloadBypassingCache()
    }

    func viewSource() { tab.viewSource() }
    var canViewSource: Bool { tab.canViewSource }

    // The user navigates the page themselves, which answers what it asked as cancelled first, so that the page has its
    // answer before it goes. (The Hub tells of the navigation too, through onBrowserInitiatedNavigation, but only once
    // it has started.)
    private func leavePage() {
        // A link for another app is the page's: the user leaving it turns the request down (LAD-42).
        answerExternalURLConfirmation(false)
        endScreenshot()
        guard pageDialog != nil || selectDropdown != nil || datePicker != nil else { return }
        dialogsAreSuppressedUntilNavigation = true
        answerDialog(accepted: false)
        closeSelectDropdown(itemID: nil, reason: "user navigation")
        closeDatePicker(value: nil)
    }
    func stopLoading() { tab.stopLoading() }
    func zoomIn() { tab.zoomIn() }
    func zoomOut() { tab.zoomOut() }
    func resetZoom() { tab.resetZoom() }

    deinit {
        // NB: Freeing the LBTab would close it too. This only makes the order plain.
        tab.close()
    }

    private static func withoutFragment(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        components.fragment = nil
        return components.url ?? url
    }

    // The user chose to stay on a page that asked before it was left, so the page may show dialogs again.
    func pageWasNotLeft() {
        dialogsAreSuppressedUntilNavigation = false
    }

    // MARK: Passwords

    private func signInFormWasSubmitted(url: URL, username: String, password: String) {
        // NB: A private window never keeps what is typed in it.
        guard !isPrivate, let origin = PasswordStore.origin(of: url) else { return }
        let store = PasswordStore.shared
        guard !store.exceptions.contains(origin) else { return }
        let saved = store.accounts(forOrigin: origin).first { $0.username == username }
        if let saved, store.password(for: saved) == password {
            return
        }
        let pending = PendingSignIn(origin: origin, username: username, password: password)
        pendingSignIn = pending
        passwordOffer = nil
        // NB: A page that signs in without loading another (with a fetch) shows whether it worked by itself.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, self.pendingSignIn?.id == pending.id, !self.isLoading else { return }
            self.tab.checkForSignInForm()
        }
    }

    // After a sign-in, the next page loaded, or the same one after five seconds: a page that still shows a password
    // field of the same origin turned the sign-in down.
    private func signInCheckFinished(showsSignInForm: Bool) {
        guard let pending = pendingSignIn else { return }
        pendingSignIn = nil
        if showsSignInForm, let url, PasswordStore.origin(of: url) == pending.origin {
            return
        }
        let isUpdate = PasswordStore.shared.accounts(forOrigin: pending.origin).contains { $0.username == pending.username }
        passwordOffer = PasswordOffer(origin: pending.origin, username: pending.username, password: pending.password, isUpdate: isUpdate)
    }

    func savePasswordOffer() {
        guard let offer = passwordOffer else { return }
        PasswordStore.shared.save(origin: offer.origin, username: offer.username, password: offer.password)
        passwordOffer = nil
    }

    func neverSavePasswords() {
        guard let offer = passwordOffer else { return }
        PasswordStore.shared.addException(offer.origin)
        passwordOffer = nil
    }

    func dismissPasswordOffer() {
        passwordOffer = nil
    }

    private func userReachedSignInField(url: URL, rect: CGRect) {
        guard let origin = PasswordStore.origin(of: url) else { return }
        let accounts = PasswordStore.shared.accounts(forOrigin: origin)
        passwordFill = accounts.isEmpty ? nil : PasswordFill(origin: origin, fieldRect: rect, accounts: accounts)
    }

    func fill(with account: PasswordStore.Account) {
        defer { passwordFill = nil }
        guard let fill = passwordFill, fill.origin == account.origin, let originURL = URL(string: account.origin),
            let password = PasswordStore.shared.password(for: account) else { return }
        tab.fillSignInForm(for: originURL, username: account.username, password: password)
    }

    func dismissPasswordFill() {
        passwordFill = nil
    }

    private func refresh() {
        let wasLoading = isLoading
        title = tab.title
        // NB: A page that goes elsewhere under the pointer may not say it left the link.
        if tab.url != url {
            hoveredLink = nil
            hideValidationMessage()
        }
        url = tab.url
        siteForDisplay = tab.siteForDisplay ?? ""
        isLoading = tab.isLoading
        isPlayingAudio = tab.isPlayingAudio
        contextMenuLog = tab.contextMenuLog
        isMuted = tab.isMuted
        usesCamera = tab.usesCamera
        usesMicrophone = tab.usesMicrophone
        canGoBack = tab.canGoBack
        canGoForward = tab.canGoForward
        zoomLevel = tab.zoomLevel
        favicon = tab.favicon
        translationOffered = tab.translationOffered
        isTranslated = tab.isTranslated
        isDownloadingTranslationLanguages = tab.isDownloadingTranslationLanguages
        showsCrashScreen = tab.showsCrashScreen
        crashWasForMemoryLimit = tab.crashWasForMemoryLimit
        crashedURL = tab.crashedURL
        permissionSite = tab.permissionSite
        sitePermissions = tab.sitePermissions
        // NB: A navigation within the document (to a fragment) keeps its dialog count, as the document stays.
        if url.map(Self.withoutFragment) != documentURL.map(Self.withoutFragment) {
            // NB: As when the page navigates by itself.
            answerExternalURLConfirmation(false)
            documentURL = url
            // NB: The fill menu was for the fields of the document that has gone, and the offer for the page after it.
            passwordFill = nil
            if pendingSignIn == nil {
                passwordOffer = nil
            }
            dialogsShownByDocument = 0
            dialogsAreBlockedForDocument = false
            dialogsAreSuppressedUntilNavigation = false
        } else if wasLoading && !isLoading {
            // A navigation the browser started that stayed on the document (a reload, or one the page stopped).
            dialogsAreSuppressedUntilNavigation = false
        }
        if wasLoading && !isLoading, var pending = pendingSignIn, !pending.hasLoaded {
            pending.hasLoaded = true
            pendingSignIn = pending
            tab.checkForSignInForm()
        }
        changeCount += 1
    }
}

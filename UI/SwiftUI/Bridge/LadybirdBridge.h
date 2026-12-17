/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#pragma once

// The only header Swift imports from the engine side. It must stay plain Objective-C: no C++ types, no AK, no Ladybird
// headers, so that Swift never has to understand the engine's own C++.

#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Where the browser finds its helper processes and resources, for this app bundle.
@interface LBEnvironment : NSObject

// Whether two URLs are on the same site: the same registrable domain (mail.example.com and accounts.example.com), or
// the same host where there is none (an IP address, localhost).
+ (BOOL)isURL:(NSURL*)url sameSiteAs:(NSURL*)other;

// Sets up the engine's paths for this process, and runs its event loop inside the main run loop, which AppKit and
// SwiftUI drive. Call once, on the main thread, before anything else in the bridge.
+ (void)initializePlatform;

// Calls the handler on the main thread every `interval` seconds, from a timer of the engine's own event loop, with the
// number of times it has fired. Shows that the engine's event loop runs inside SwiftUI's. A check for M1, not an API to
// build on.
+ (void)startHeartbeatWithInterval:(NSTimeInterval)interval handler:(void (^)(NSInteger count))handler;

// The full path of a helper process (for example "ladybird-hub") that the engine would launch, or nil if it is missing,
// is not an executable regular file, or the name is empty or contains a slash.
+ (nullable NSString*)pathForHelperProcess:(NSString*)name;

// The directory the engine loads its resources (fonts, themes, internal pages) from.
@property (class, readonly, copy) NSString* resourceRoot;

@end

typedef NS_ENUM(NSInteger, LBHubState) {
    // launch: has not been called.
    LBHubStateNotLaunched,
    // The Hub answered, and the browser runs.
    LBHubStateConnected,
    // The Hub found nothing for this launch to do and ended, as when another Ladybird with this profile took its URLs.
    LBHubStateEnded,
    // The Hub could not be started or connected to.
    LBHubStateFailed,
};

@class LBTab;

// What the app does when the engine asks for tabs: for a link opened in a new tab, a page's window.open(), or URLs
// opened from elsewhere.
// Where a page asked for its popup window to go, in points from the top-left of the main screen, and the size it asked
// for its page (not the window). Each is nil where the page didn't say.
@interface LBWindowPlacement : NSObject
@property (nonatomic, copy, nullable) NSNumber* x;
@property (nonatomic, copy, nullable) NSNumber* y;
@property (nonatomic, copy, nullable) NSNumber* width;
@property (nonatomic, copy, nullable) NSNumber* height;
@end

@protocol LBTabOpener <NSObject>
// A tab the engine has opened, already loading. It goes in the window of the tab with the source view ID (0 for none),
// or the frontmost window, and is shown there only if `activate`.
- (void)openTab:(LBTab*)tab activate:(BOOL)activate sourceViewID:(uint64_t)sourceViewID;
// A new tab in front for each URL, or, with none, a blank new tab: the address field to type into.
- (void)openNewTabWithURLs:(NSArray<NSURL*>*)urls;
// Shows a tab that shows the URL, or opens one for it.
- (void)activateOrOpenTabWithURL:(NSURL*)url;
// A new window with these tabs, already loading, the first in front; with none, the new tab page. A private window's
// tabs are all private. A popup's window goes where `placement` says, if it isn't nil.
- (void)openWindowWithTabs:(NSArray<LBTab*>*)tabs isPrivate:(BOOL)isPrivate placement:(nullable LBWindowPlacement*)placement;
// A click on a page's notification: shows the tab of that view, and its window in front.
- (void)showTabWithViewID:(uint64_t)viewID;
// A click on a notification that opens its site: a new tab in front, in a window of the notification's session,
// preferring that of the view (0 for none).
- (void)openURLFromNotification:(NSURL*)url viewID:(uint64_t)viewID isPrivate:(BOOL)isPrivate;
@end

// What a site asks to use (LAD-35), as the Qt frontend's PermissionPromptPopover words it.
typedef NS_ENUM(NSInteger, LBPermissionOutcome) {
    LBPermissionOutcomeAllowAlways,
    LBPermissionOutcomeAllowOnce,
    LBPermissionOutcomeBlock,
    LBPermissionOutcomeDismissed,
};

@interface LBPermissionPrompt : NSObject
// "camera", "microphone", "location" or "notifications".
@property (readonly, copy) NSString* feature;
// "example.com wants to use your camera", or for a notice "Ladybird can't use your camera".
@property (readonly, copy) NSString* title;
// What follows: that the system will ask next, or that its settings keep the feature from the browser. Or nil.
@property (readonly, copy, nullable) NSString* detail;
// The notice only tells: its buttons are Open Settings and Not now.
@property (readonly) BOOL isSystemNotice;
// Notifications have no one-time grant, so Allow and Never allow only.
@property (readonly) BOOL offersOneTimeGrant;
// The devices to choose from, when the site leaves it to the user (more than one), and the default's index.
@property (readonly, copy) NSArray<NSString*>* deviceNames;
@property (readonly) NSInteger defaultDeviceIndex;
@end

// A step of a passkey ceremony (LAD-36), as the Qt frontend's PasskeyPopover words it.
typedef NS_ENUM(NSInteger, LBPasskeyStep) {
    // Options to choose from: accounts, or where to keep a new passkey. With none, the site has no passkey here.
    LBPasskeyStepChoice,
    // Touch a security key, or scan the QR code with a phone.
    LBPasskeyStepSecurityKey,
    LBPasskeyStepPin,
    // Why the ceremony can't go on.
    LBPasskeyStepMessage,
};

typedef NS_ENUM(NSInteger, LBPasskeyOptionKind) {
    LBPasskeyOptionKindAccount,
    LBPasskeyOptionKindPasskey,
    LBPasskeyOptionKindSecurityKey,
};

@interface LBPasskeyPrompt : NSObject
@property (readonly) LBPasskeyStep step;
// A new one for each step: the prompt shows a step anew when it changes.
@property (readonly) uint64_t stepID;
@property (readonly, copy) NSString* title;
@property (readonly, copy, nullable) NSString* body;
// A choice's options, and each one's kind (an LBPasskeyOptionKind).
@property (readonly, copy) NSArray<NSString*>* options;
@property (readonly, copy) NSArray<NSNumber*>* optionKinds;
// The index of the option that a line sets apart from those above it (a security key, below the accounts), or -1.
@property (readonly) NSInteger separatedOptionIndex;
// The user is in a form control of the page and can go on typing there: the prompt doesn't take the keyboard.
@property (readonly) BOOL leavesKeyboardToPage;
// A security key step's QR code for a phone: one byte a module, row by row, non-zero for dark; its side. Or nil.
@property (readonly, copy, nullable) NSData* qrCode;
@property (readonly) NSInteger qrCodeSize;
// How far it is with a phone, shown instead of the QR code once a phone has it. Or nil.
@property (readonly, copy, nullable) NSString* phoneStatus;
// A PIN step: the field's name for assistive apps, the fewest characters, whether it's a new PIN (typed twice), and
// that the PIN given before was wrong.
@property (readonly, copy, nullable) NSString* pinFieldName;
@property (readonly) NSInteger shortestPin;
@property (readonly) BOOL asksForNewPin;
@property (readonly, copy, nullable) NSString* pinError;
// The user answered, and the next step is on its way.
@property (readonly) BOOL isWaiting;
@end

// What the content blocker does on the page (LAD-24), as WebView::ContentBlockingState.
typedef NS_ENUM(NSInteger, LBContentBlockingState) {
    LBContentBlockingStateUnavailable,
    LBContentBlockingStateDisabled,
    LBContentBlockingStateSiteDisabled,
    LBContentBlockingStateEnabled,
    LBContentBlockingStateNoRules,
};

// A resource the content blocker kept the page from loading: its host, and what kind of resource it was.
@interface LBBlockedResource : NSObject
@property (readonly, copy) NSString* host;
@property (readonly, copy) NSString* kind;
@end

// A compositor layer, as the Qt frontend's CompositorLayersWindow shows one (LAD-45).
@interface LBCompositorLayer : NSObject
@property (readonly) uint64_t layerID;
// Where in the stack, from the base layer up.
@property (readonly) NSInteger position;
// "L3", as the names of the layers above it and the dump call it.
@property (readonly, copy) NSString* number;
@property (readonly, copy) NSString* name;
@property (readonly, copy) NSString* rasterSpace;
@property (readonly, copy) NSString* elements;
// Each node the layer's name or raster space mentions, a line each.
@property (readonly, copy) NSString* nodes;
@property (readonly, copy) NSString* holds;
// "Yes", or "No: " and why not.
@property (readonly, copy) NSString* shownByWindowServer;
@property (readonly) uint64_t tilesRasteredSinceReset;
@property (readonly, copy) NSString* rasterCausesSinceReset;
// The color of its outline on the page, as 0xRRGGBB.
@property (readonly) uint32_t outlineRGB;
@property (readonly) BOOL hidden;
@property (readonly, copy) NSString* placement;
// The compositor's notes that mention the layer's nodes.
@property (readonly, copy) NSArray<NSString*>* notes;
@end

@interface LBCompositorTileHighlight : NSObject
@property (readonly, copy) NSString* rasterCause;
@property (readonly) uint32_t rgb;
@end

@interface LBCompositorLayers : NSObject
@property (readonly, copy) NSArray<LBCompositorLayer*>* layers;
@property (readonly, copy) NSArray<NSString*>* notes;
@property (readonly, copy) NSString* summaryOfLastFrame;
@property (readonly, copy) NSString* summarySinceReset;
@property (readonly, copy) NSArray<LBCompositorTileHighlight*>* tileHighlights;
@end

// A language the page can be translated to (LAD-43), as the Qt frontend's translation menu words it.
@interface LBTranslationTarget : NSObject
// "Translate to English", shown when no download is needed. Checked while the page is in that language.
@property (readonly, copy) NSString* translateTitle;
@property (readonly) BOOL canTranslate;
@property (readonly) BOOL isCurrent;
// "Download Dutch to Translate to English…", or "…for Faster Translation…", or nil when there's nothing to download.
@property (readonly, copy, nullable) NSString* downloadTitle;
@property (readonly) BOOL isDownloading;
@end

// A site's choice for one permission, as its site settings show it.
typedef NS_ENUM(NSInteger, LBSitePermissionDecision) {
    LBSitePermissionDecisionAsk,
    LBSitePermissionDecisionAllow,
    LBSitePermissionDecisionAllowOnce,
    LBSitePermissionDecisionBlock,
};

@interface LBSitePermission : NSObject
// "camera", "microphone", "location" or "notifications".
@property (readonly, copy) NSString* feature;
@property (readonly) LBSitePermissionDecision decision;
// A one-time grant can be kept while it lasts, but not given from the site settings.
@property (readonly) BOOL oneTimeGrantIsLive;
@end

// A bookmark, or a folder of them (LAD-31), as the browser's bookmark store keeps them: a snapshot, which the store's
// changes replace.
@interface LBBookmarkItem : NSObject
@property (readonly, copy) NSString* identifier;
@property (readonly) BOOL isFolder;
// The title, or nil for none (a bookmark then shows its URL, a folder "Untitled").
@property (readonly, copy, nullable) NSString* title;
@property (readonly, copy, nullable) NSURL* url;
@property (readonly, copy) NSArray<LBBookmarkItem*>* children;
@property (readonly, nullable) NSImage* favicon;
// The title, or for a bookmark without one its URL.
@property (readonly, copy) NSString* displayTitle;
@end

// What about:bookmarks asks of the app, which shows it: a menu for an item, or for a folder's empty space.
@protocol LBBookmarksPageDelegate
// The item is nil for the empty space of the folder shown, whose ID is nil for the top level.
- (void)bookmarksPageShowMenuForItem:(nullable LBBookmarkItem*)item folderID:(nullable NSString*)folderID parentFolderID:(nullable NSString*)parentFolderID;
- (void)bookmarksPageNewFolderIn:(nullable NSString*)folderID;
@end

// The browser's bookmarks. Folder IDs of nil mean the top level.
// A cookie read from another browser's files (LAD-22). Its domain has no leading dot; hostOnly says whether it was set
// for that host alone. An expiry of nil is a session cookie. sameSite: 0 unset, 1 None, 2 Lax, 3 Strict.
@interface LBImportedCookie : NSObject
@property (nonatomic, copy) NSString* name;
@property (nonatomic, copy) NSString* value;
@property (nonatomic, copy) NSString* domain;
@property (nonatomic, copy) NSString* path;
@property (nonatomic, copy, nullable) NSDate* expiry;
@property (nonatomic, copy, nullable) NSDate* creation;
@property (nonatomic) BOOL secure;
@property (nonatomic) BOOL httpOnly;
@property (nonatomic) BOOL hostOnly;
@property (nonatomic) NSInteger sameSite;
@end

// Importing from other browsers (LAD-20): what the app read from their files goes into our own bookmarks and history.
@interface LBImport : NSObject
// Cookies, into the jar of every Space that shares its sign-ins, or the container's. Returns how many the Hub took.
+ (NSInteger)importCookies:(NSArray<LBImportedCookie*>*)cookies container:(nullable NSString*)containerID NS_SWIFT_NAME(importCookies(_:container:));
// Items in Bookmarks.json's own form ({id, type, title, url, dateAdded, children}), into one folder at the end, with
// this title. NO if there was nothing to import.
+ (BOOL)importBookmarksJSON:(NSString*)json folderTitle:(NSString*)folderTitle;
// Visits, one for each URL, at its date; an empty title is none. Returns how many were taken.
+ (NSInteger)importVisitsWithURLs:(NSArray<NSString*>*)urls titles:(NSArray<NSString*>*)titles dates:(NSArray<NSDate*>*)dates;
@end

@interface LBBookmarks : NSObject
@property (class, readonly, copy) NSArray<LBBookmarkItem*>* rootItems;
+ (nullable LBBookmarkItem*)itemWithID:(NSString*)identifier;
+ (nullable LBBookmarkItem*)bookmarkForURL:(NSURL*)url;
+ (BOOL)isBookmarked:(NSURL*)url;
// A bookmark of the tab's page, with its title and favicon.
+ (void)addBookmarkForTab:(LBTab*)tab title:(nullable NSString*)title inFolder:(nullable NSString*)folderID;
+ (void)addBookmarkWithURL:(NSURL*)url title:(nullable NSString*)title inFolder:(nullable NSString*)folderID;
+ (NSString*)addFolderWithTitle:(nullable NSString*)title inFolder:(nullable NSString*)folderID;
+ (void)editBookmark:(NSString*)identifier url:(NSURL*)url title:(nullable NSString*)title;
+ (void)editFolder:(NSString*)identifier title:(nullable NSString*)title;
+ (void)moveItem:(NSString*)identifier toFolder:(nullable NSString*)folderID atIndex:(NSInteger)index;
+ (void)removeItem:(NSString*)identifier;
// The folder an item is in, or nil for the top level.
+ (nullable NSString*)parentFolderIDOfItem:(NSString*)identifier;
// Called on each change to the bookmarks.
@property (class, copy, nullable) void (^onChange)(void);
@property (class, weak, nullable) id<LBBookmarksPageDelegate> pageDelegate;
@end

// The downloads of the normal or the private session, for the sidebar's downloads button.
@interface LBDownloadsSummary : NSObject
@property (readonly) BOOL hasDownloads;
@property (readonly) NSInteger activeCount;
// From 0 to 1 over the downloads in progress whose size is known, or -1 for none.
@property (readonly) double progress;
@property (readonly, copy) NSString* tooltip;
@end

// One download, for the sidebar's downloads panel (LAD-70).
typedef NS_ENUM(NSInteger, LBDownloadStatus) {
    LBDownloadStatusInProgress,
    LBDownloadStatusPaused,
    LBDownloadStatusCompleted,
    LBDownloadStatusCanceled,
    LBDownloadStatusFailed,
};

@interface LBDownloadItem : NSObject
@property (readonly) uint64_t identifier;
@property (readonly, copy) NSString* fileName;
@property (readonly, copy) NSString* path;
// The site it came from, as "drive.google.com".
@property (readonly, copy) NSString* host;
@property (readonly) LBDownloadStatus status;
@property (readonly) int64_t downloadedSize;
// -1 when the size isn't known.
@property (readonly) int64_t totalSize;
// -1 when not known.
@property (readonly) double secondsRemaining;
@property (readonly) BOOL canResume;
@property (readonly, copy, nullable) NSString* error;
@property (readonly, copy) NSDate* createdTime;
@end

// The browser's Hub process, which the app starts and talks to over IPC.
// A row of the Task Manager (LAD-45): one of the browser's processes, a site its pages' processes are listed under, a
// heading, or a tab or frame a process shows.
typedef NS_ENUM(NSInteger, LBTaskRowKind) {
    LBTaskRowKindProcess,
    LBTaskRowKindSite,
    LBTaskRowKindGroup,
    LBTaskRowKindPage,
};

@interface LBTaskRow : NSObject
@property (readonly, copy) NSString* identifier;
@property (readonly) LBTaskRowKind kind;
@property (readonly, copy) NSString* name;
// Such as "2 tabs" or "Sandboxed", or nil.
@property (readonly, copy, nullable) NSString* note;
@property (readonly) BOOL hasUsage;
@property (readonly) double cpuPercent;
@property (readonly) uint64_t memoryBytes;
// Zero for a row that isn't a process.
@property (readonly) int pid;
@property (readonly) uint64_t childID;
// The browser's own processes, the app and the Hub, can't be ended from the Task Manager: the browser would go with them.
@property (readonly) BOOL canEnd;
@property (readonly, copy, nullable) NSArray<LBTaskRow*>* children;
@end

@interface LBTaskManagerSnapshot : NSObject
@property (readonly, copy) NSArray<LBTaskRow*>* rows;
@property (readonly) double totalCPUPercent;
@property (readonly) uint64_t totalMemoryBytes;
@property (readonly) NSInteger siteCount;
@property (readonly) NSInteger processCount;
@end

@interface LBHub : NSObject


// Starts ladybird-hub with the app's command-line arguments (without AppKit's own -NS/-Apple options), and waits for
// it to answer. Call once, on the main thread, after +[LBEnvironment initializePlatform]. Blocks until the Hub answers.
+ (LBHubState)launch;

// Tells the Hub that the UI has asked for what its windows start out showing.
+ (void)notifyUIDidStart;
// The app became active: the user may have changed the camera's or microphone's authorization in System Settings.
+ (void)applicationDidBecomeActive;

// Ends the private browsing session: the next private tab starts a new one, without the cookies and storage of the
// last. Call once no private window is left.
+ (void)resetPrivateBrowsingSession;
// For the tester's checks: the last picker requests the engine sent, and what spell checking found.
@property (class, nonatomic, readonly) NSString* pickerRequestLog;
@property (class, nonatomic, readonly) NSString* spellCheckSummary;

@property (class, readonly) LBHubState state;
// When the state is LBHubStateEnded, how the Hub ended. Otherwise 0.
@property (class, readonly) int exitStatus;
// When the state is LBHubStateFailed, why. Otherwise nil.
@property (class, readonly, copy, nullable) NSString* failureReason;
// The Hub's process ID, or 0 when not connected.
@property (class, readonly) pid_t processIdentifier;
// Where the Hub keeps this profile's settings, or nil when not connected.
@property (class, readonly, copy, nullable) NSString* configDirectory;
// The URLs this launch was asked to open (from the command line or a launch Apple event), as the Hub resolved them.
@property (class, readonly, copy) NSArray<NSURL*>* initialURLs;
// Whether the launch was given URLs, rather than opening the start page. A restored session then opens only these.
@property (class, readonly) BOOL initialURLsWereGiven;
// Whether the launch asked for a private window (--new-window --private).
@property (class, readonly) BOOL initialWindowIsPrivate;
// The page a new window starts with, from the user's settings.
@property (class, readonly, copy) NSURL* newTabPageURL;
// The Hub's messages that arrived with no handler yet, in the order they first arrived.
@property (class, readonly, copy) NSArray<NSString*>* unhandledMessageNames;
// Opens the tabs the engine asks for. Without one, they close at once.
@property (class, weak, nullable) id<LBTabOpener> tabOpener;
// Spinne's own Light or Dark was chosen: the pages and the Hub take the app's appearance (LAD-69).
+ (void)appAppearanceDidChange;
+ (LBDownloadsSummary*)downloadsSummaryForPrivate:(BOOL)isPrivate;
// The session's downloads, the newest first, and what can be done with one (LAD-70).
+ (NSArray<LBDownloadItem*>*)downloadsForPrivate:(BOOL)isPrivate;
+ (void)pauseDownload:(uint64_t)identifier;
+ (void)resumeDownload:(uint64_t)identifier;
+ (void)cancelDownload:(uint64_t)identifier;
+ (void)openDownload:(uint64_t)identifier;
+ (void)showDownloadInFinder:(uint64_t)identifier;
// Takes the finished, canceled and failed downloads off the list.
+ (void)clearInactiveDownloadsForPrivate:(BOOL)isPrivate;
// Called on each change to a download.
@property (class, copy, nullable) void (^onDownloadsChange)(void);

// The bars over the page (LAD-40): the sandbox is off; pages are painted on the CPU, until dismissed for this run; and
// DevTools listens on a port, until disabled. Changes to DevTools call onDevToolsChange.
@property (class, readonly) BOOL sandboxIsDisabled;
@property (class, readonly) BOOL showsCPUPaintingBar;
+ (void)dismissCPUPaintingBar;
@property (class, readonly, nullable) NSNumber* devToolsPort;
@property (class, copy, nullable) void (^onDevToolsChange)(void);
+ (void)disableDevTools;
+ (void)launchDevToolsClient;

@end

// The Debug menu (LAD-45), as the Qt frontend's, in Bridge/DebugMenu.mm. It shows only while the advanced debug menu
// setting is on, as there.
@interface LBDebugMenu : NSObject
@property (class, readonly) BOOL isShown;
// Called when the settings change, such as from about:settings, which the menu's state follows.
@property (class, copy, nullable) void (^onSettingsChange)(void);
@property (class) BOOL showsTabPerformanceMonitor;
+ (void)setShowsLineBoxBorders:(BOOL)shows;
+ (void)setShowsCaretHitTestOverlay:(BOOL)shows;
+ (void)setShowsCompositorLayers:(BOOL)shows;
+ (void)dumpCookies;
+ (void)crashCompositorProcess;
// The user agents the browser can pretend to be, by name, in order.
@property (class, readonly, copy) NSArray<NSString*>* userAgentNames;
// Nil for the browser's own.
+ (void)setUserAgentNamed:(nullable NSString*)name;
// 0: Chrome, 1: Gecko, 2: WebKit.
+ (void)setNavigatorCompatibilityMode:(NSInteger)mode;
+ (void)setScriptingEnabled:(BOOL)enabled;
+ (void)setBlocksPopUps:(BOOL)blocks;
@end

// The Task Manager and DevTools (LAD-45), in Bridge/TaskManager.mm.
@interface LBHub (TaskManager)
// The Task Manager's processes, as the Hub knows them now, grouped as the Qt frontend's ProcessManagerWindow groups them:
// the browser's own, then each site's, then the spare ones. Nil without the Hub.
+ (nullable LBTaskManagerSnapshot*)taskManagerSnapshot;
// Ends one of the browser's processes. NO when it couldn't.
+ (BOOL)endProcessWithChildID:(uint64_t)childID;
// Turns DevTools on or off, for Firefox's developer tools to connect (LAD-45).
+ (void)toggleDevTools;
@end

// The kinds of dialog a page can show: alert(), confirm() and prompt().
typedef NS_ENUM(NSInteger, LBPageDialogKind) {
    LBPageDialogKindAlert,
    LBPageDialogKindConfirm,
    LBPageDialogKindPrompt,
};

typedef NS_ENUM(NSInteger, LBSelectItemKind) {
    LBSelectItemKindOption,
    LBSelectItemKindGroup,
    LBSelectItemKindSeparator,
};

// One entry of a <select>'s dropdown: an option, a group of options under a heading, or a separator.
@interface LBSelectItem : NSObject
@property (readonly) LBSelectItemKind kind;
// The ID to answer with when the user picks the option. 0 for a group or separator.
@property (readonly) uint32_t itemID;
// The option's text, or the group's heading.
@property (readonly, copy) NSString* label;
@property (readonly) BOOL isSelected;
@property (readonly) BOOL isDisabled;
// A group's options. Empty for anything else.
@property (readonly, copy) NSArray<LBSelectItem*>* items;
@end

// One tab's page: a view of the Hub, which the engine loads and runs in its own processes.
// Use it on the main thread only. A tab closes its view when it is freed.
@interface LBTab : NSObject

// Opens a new view in the Hub, sized for the main screen. Nil if the Hub isn't connected or refuses.
+ (nullable LBTab*)openTab;
// The same, private or not. A private tab's cookies, storage and history stay apart from other tabs', and go once the
// last private tab closes.
+ (nullable LBTab*)openPrivateTab:(BOOL)isPrivate;
// The same, in a container if one is named: its cookies, storage and caches stay with the container's, apart from every
// other tab's.
+ (nullable LBTab*)openPrivateTab:(BOOL)isPrivate container:(nullable NSString*)containerID;
// Removes all a container kept, once its tabs have closed.
+ (void)deleteContainer:(NSString*)containerID;
- (instancetype)init NS_UNAVAILABLE;

// Gives the tab the viewport of another, as for a tab opened in the background, which lays out its page at the size it
// will be shown at.
- (void)matchViewportOfTab:(LBTab*)tab;
+ (instancetype)new NS_UNAVAILABLE;

// Loads the URL.
- (void)loadURL:(NSURL*)url;
// Loads what the user typed in an address field: a URL, or a host or path to make one of. NO if it isn't one.
- (BOOL)loadUserInput:(NSString*)input;
- (void)goBack;
- (void)goForward;
- (void)reload;
- (void)reloadBypassingCache;
- (void)stopLoading;
// The page's source, in a new tab.
- (void)viewSource;
@property (readonly) BOOL canViewSource;
- (void)zoomIn;
- (void)zoomOut;
- (void)resetZoom;

// Closes the page now: the Hub destroys its view, and the page stops running. Calling it again does nothing. Afterwards
// the commands do nothing and the properties are empty. Freeing the tab closes it too.
- (void)close;
@property (readonly) BOOL isClosed;

@property (readonly) BOOL isPrivate;
// The container the tab is in, or nil. What the tab's pages open is in it too.
@property (readonly, copy, nullable) NSString* containerID;
// The Hub's ID for the view, or 0 once closed.
@property (readonly) uint64_t viewID;
@property (readonly, copy) NSString* title;
// What the tab shows, or nil before anything is.
@property (readonly, copy, nullable) NSURL* url;
// The site the tab shows, as the address field shows it while the user isn't editing it: the host of a web page, without
// "www.", or the whole URL of any other page. Nil before the tab shows anything.
@property (readonly, copy, nullable) NSString* siteForDisplay;
@property (readonly) BOOL isLoading;
// Whether the page plays sound, and whether it is muted, which toggleMute changes; and whether it uses the camera or the
// microphone. Changes call onChange.
@property (readonly) BOOL isPlayingAudio;
@property (readonly) BOOL isMuted;
@property (readonly) BOOL usesCamera;
@property (readonly) BOOL usesMicrophone;
- (void)toggleMute;
@property (readonly) BOOL canGoBack;
@property (readonly) BOOL canUndo;
@property (readonly) BOOL canRedo;
@property (readonly) BOOL canGoForward;
// 1 is 100%.
@property (readonly) double zoomLevel;
@property (readonly, nullable) NSImage* favicon;

// Called on the main thread after any of the properties above changed.
@property (copy, nullable) void (^onChange)(void);
// The page asks for its tab to be shown, or closed (window.close()).
@property (copy, nullable) void (^onActivateRequest)(void);
@property (copy, nullable) void (^onCloseRequest)(void);

// Whether the page listens for beforeunload, so closing it may need the user's word.
@property (readonly) BOOL needsBeforeUnloadCheck;
// Asks the page whether it may close (and the user, through onBeforeUnloadRequest). Calls the handler once, with NO if
// the user chose to stay.
- (void)requestClosePreflight:(void (^)(BOOL mayClose))completion;
// The page asks whether to leave it, as it has changes it would lose. Answer once: YES to leave.
@property (copy, nullable) void (^onBeforeUnloadRequest)(void (^answer)(BOOL leave));

// The page shows a dialog (alert(), confirm() or prompt()) and waits until it is answered, once, with
// -answerDialogAccepted:text:. Without a handler the page gets the answer of a dismissed dialog. A prompt comes with
// its default text, which is nil for the others.
@property (copy, nullable) void (^onDialogRequest)(LBPageDialogKind kind, NSString* message, NSString* _Nullable defaultText);
// Answers the dialog: accepted (OK) or not (Cancel, or closed), with the text of a prompt. Does nothing if no dialog waits.
- (void)answerDialogAccepted:(BOOL)accepted text:(nullable NSString*)text;
@property (readonly) BOOL hasDialog;
// WebDriver types into the prompt, or accepts or dismisses the dialog.
@property (copy, nullable) void (^onDialogTextChange)(NSString* text);
@property (copy, nullable) void (^onDialogAcceptRequest)(void);
@property (copy, nullable) void (^onDialogDismissRequest)(void);
// The page is about to be navigated away from by the browser (the address field, reload, back or forward), which
// dismisses its dialog.
@property (copy, nullable) void (^onBrowserInitiatedNavigation)(void);

// A <select> asks for its dropdown, at a point of the page view in points from its top-left, at least as wide as given
// in points. Answer once with -closeSelectDropdownWithItemID:, -1 for none. Without a handler, none is picked.
@property (copy, nullable) void (^onSelectDropdownRequest)(NSPoint position, CGFloat minimumWidth, NSArray<LBSelectItem*>* items);
// The page closed its dropdown itself, as when its <select> went away. The menu goes; there is nothing to answer.
// NB: A request while a dropdown is open brings new items for it, or another dropdown in its place.
@property (copy, nullable) void (^onSelectDropdownClosedByPage)(void);
- (void)closeSelectDropdownWithItemID:(int64_t)itemID;
// An <input type=file> asks for files: one, or many, of the types given (none for any type). Answer once with the
// paths the user picked, none if they cancelled.
@property (copy, nullable) void (^onFilePickerRequest)(BOOL allowsMultipleFiles, NSArray<NSString*>* acceptedTypeIdentifiers);
- (void)closeFilePickerWithPaths:(NSArray<NSString*>*)paths;
// An <input type=color> asks for a color, starting at its own. Each color the user tries goes to the page with
// -updateColorPicker:closed:NO, and the one they pick, or nil if they cancel, with closed:YES.
@property (copy, nullable) void (^onColorPickerRequest)(NSColor* currentColor);
- (void)updateColorPicker:(nullable NSColor*)color closed:(BOOL)closed;
// An <input> of type date, month, week, time or datetime-local asks for a value, in the form the HTML spec gives for
// that type, between a minimum and maximum (empty for none). Answer once with the value picked, or nil to keep its own.
@property (copy, nullable) void (^onDatePickerRequest)(NSString* inputType, NSString* value, NSString* minimum, NSString* maximum);
- (void)closeDatePickerWithValue:(nullable NSString*)value;

// Finding text in the page. Each search, and each move to the next or previous match, answers through onFindResult with
// the index of the match shown and the number of matches (-1 while the page doesn't know yet).
- (void)findInPage:(NSString*)query caseSensitive:(BOOL)caseSensitive;
- (void)findNextMatch;
- (void)findPreviousMatch;
- (void)endFindInPage;
@property (copy, nullable) void (^onFindResult)(NSInteger currentMatchIndex, NSInteger totalMatchCount);

// The password manager (LAD-56), for the tab's top-level document only. onSubmitSignInForm: a sign-in form was
// submitted, with the page's URL. onInteractWithSignInField: the user reached a sign-in field, with its rect in the
// page's points. checkForSignInForm answers through onCheckForSignInForm whether the page shows a password field.
// fillSignInFormForURL: fills the form the user is in, if the page is still of that URL's origin.
@property (copy, nullable) void (^onSubmitSignInForm)(NSURL* url, NSString* username, NSString* password);
@property (copy, nullable) void (^onInteractWithSignInField)(NSURL* url, NSRect fieldRect);
@property (copy, nullable) void (^onCheckForSignInForm)(BOOL showsSignInForm);
// The link the pointer is over, as text, and nil as it leaves it.
@property (copy, nullable) void (^onLinkHover)(NSString* _Nullable url);
// The page asks to read the clipboard (navigator.clipboard.readText()). asksToPaste is whether it waits on the user, who
// answers with answerPaste: once; changes call onPasteRequestChange.
@property (readonly) BOOL asksToPaste;
// Why a form wasn't sent, at a point of the page in points, as by the field the user must fix.
@property (copy, nullable) void (^onShowValidationMessage)(NSString* message, NSPoint position);
@property (copy, nullable) void (^onPasteRequestChange)(void);
- (void)answerPaste:(BOOL)allowed;
- (void)fillSignInFormForURL:(NSURL*)url username:(NSString*)username password:(NSString*)password;
- (void)checkForSignInForm;

// Full screen (LAD-39): the page asks to go full screen, or to leave it. The window answers the first with
// setIsFullscreen: once it is, or with denyFullscreen. exitFullscreen is the user leaving it, as with the window's button.
@property (copy, nullable) void (^onFullscreenRequest)(void);
@property (copy, nullable) void (^onExitFullscreenRequest)(void);
- (void)setIsFullscreen:(BOOL)isFullscreen;
- (void)denyFullscreen;
- (void)exitFullscreen;
// The site that locked the pointer, while it is locked, for the notice that Escape shows the cursor. Changes call
// onPointerLockChange.
@property (readonly, copy, nullable) NSString* pointerLockHost;
@property (copy, nullable) void (^onPointerLockChange)(void);

// The Debug menu's tab performance monitor (LAD-45): "CPU 3%  MEM 120 MB  PEAK 150 MB  ↓ 0 B/s  ↑ 0 B/s  FPS 60", as the
// Qt frontend's PerformanceMonitorWidget words it, while the Hub sends it. A * marks numbers for processes this tab
// shares, which performanceStatsNote then explains.
@property (readonly, copy, nullable) NSString* performanceStatsText;
@property (readonly, copy, nullable) NSString* performanceStatsNote;
@property (copy, nullable) void (^onPerformanceStatsChange)(void);

// The content blocker on the page (LAD-24), as the Hub last told: its state, the site it applies to, and what it kept
// the page from loading. Changes call onContentBlockingChange.
@property (readonly) LBContentBlockingState contentBlockingState;
@property (readonly, copy, nullable) NSString* contentBlockingSite;
@property (readonly, copy) NSArray<LBBlockedResource*>* blockedResources;
// Whether the blocker can be turned on or off for the page's site.
@property (readonly) BOOL canToggleContentBlocking;
@property (copy, nullable) void (^onContentBlockingChange)(void);
// Turns the blocker on or off for the page's site, for every page of it, and reloads this one.
- (void)setContentBlockingEnabledForSite:(BOOL)enabled;
- (void)debugRequest:(NSString*)request;

// The compositor's layers for the page, while the Debug menu shows them (LAD-45): nil until the page presents a frame.
@property (readonly, nullable) LBCompositorLayers* compositorLayers;
- (void)setCompositorLayer:(uint64_t)layerID hidden:(BOOL)hidden;
- (void)setSelectedCompositorLayers:(NSArray<NSNumber*>*)layerIDs;
- (void)showOnlyCompositorLayers:(NSArray<NSNumber*>*)layerIDs;
- (void)showAllCompositorLayers;
- (void)resetCompositorLayerRasterCounts;
- (void)dumpGCGraph;

// "Open Link in Space" (LAD-27): the Spaces a link of the page can open in, as [ID, name] pairs, and what opens it there.
// The page's menu lists them when there are any.
@property (copy, nullable) NSArray<NSArray<NSString*>*>* _Nonnull (^linkMenuSpaces)(void);
@property (copy, nullable) void (^onOpenLinkInSpace)(NSString* spaceID, NSURL* url);
// "Open Link in Container" (LAD-27): the user's containers a link of the page can open in, as [ID, name] or
// [ID, name, NSImage], and what opens it there. The page's menu lists them when there are any.
@property (copy, nullable) NSArray<NSArray*>* _Nonnull (^linkMenuContainers)(void);
@property (copy, nullable) void (^onOpenLinkInContainer)(NSString* containerID, NSURL* url);

// Screenshots (LAD-43). A screenshot starts from the page's menu, or when the Hub asks with onScreenshotRequest. The UI
// freezes the page's frame, which beginScreenshot gives it, for the user to select part of; the Hub saves the selection,
// or the visible or the full page, to the downloads.
@property (copy, nullable) void (^onScreenshotRequest)(void);
- (void)requestScreenshot;
// The frame, or nil when there is none. The frame is held until endScreenshot.
- (void)beginScreenshot:(void (^)(NSImage* _Nullable frame))completion;
// The part of the frame to save, in fractions of the frame's size.
- (void)saveScreenshotOfFrameRect:(CGRect)unitRect;
// Whether the page's frame is frozen under the screenshot overlay, which then takes the mouse.
@property (readonly) BOOL showsScreenshotFrame;
// A drag on the page view while it is frozen: the area so far, in fractions of the page's size from the top left, and
// whether the drag ended.
@property (copy, nullable) void (^onScreenshotSelection)(NSRect unitRect, BOOL ended);
- (void)saveVisibleScreenshot;
- (void)saveFullPageScreenshot;
- (void)endScreenshot;

// The page's process crashed, or ran out of memory, and the tab shows its crash screen (LAD-40) until a reload.
@property (readonly) BOOL showsCrashScreen;
@property (readonly) BOOL crashWasForMemoryLimit;
@property (readonly, copy) NSString* crashedURL;
- (void)exitPointerLock;
// The page view holds the pointer for the page's lock, which the page then gets.
- (void)didCapturePointer;
// The next context menu answers an assistive app's Show Menu, and isn't shown unless the app is active: a menu of an app
// that isn't active runs where no assistive app sees it.
@property (nonatomic) BOOL nextMenuIsForAssistiveApp;
// The text selected in the page, or nil for none.
- (void)requestSelectedText:(void (^)(NSString* _Nullable text))completion;
// A page asks to open a link in another app, as mailto: (LAD-42), as the Qt frontend words it: the title ("Open Mail?"),
// the message ("example.com wants to open a mailto link with Mail."), the link, and the Open button's title. The answer
// says whether the user agreed. Without a handler set, the answer is no.
@property (copy, nullable) void (^onExternalURLConfirmationRequest)(NSString* title, NSString* message, NSString* url, NSString* openTitle, void (^answer)(BOOL));
// The site's permission prompt to show, the first of those waiting, or nil. Changes call onPermissionPromptChange.
@property (readonly, nullable) LBPermissionPrompt* permissionPrompt;
@property (copy, nullable) void (^onPermissionPromptChange)(void);
- (void)permissionPromptWasShown;
// Answers the prompt shown, with the device picked (an index into deviceNames, or -1), and shows the next.
- (void)answerPermissionPrompt:(LBPermissionOutcome)outcome deviceIndex:(NSInteger)deviceIndex;
// Escape in the page closes the passkey card or the permission prompt over it, as it does when the card has the
// keyboard. YES if one closed.
- (BOOL)closePromptForEscape;
// Opens the system's privacy settings for what the notice is about.
- (void)openSystemSettingsForPermissionPrompt;
// The step of a passkey ceremony to show (LAD-36), or nil. Changes call onPasskeyPromptChange.
@property (readonly, nullable) LBPasskeyPrompt* passkeyPrompt;
@property (copy, nullable) void (^onPasskeyPromptChange)(void);
- (void)choosePasskeyOption:(NSInteger)index;
- (void)submitPasskeyPin:(NSString*)pin;
// The user leaves the step: Cancel, OK, Escape, or a click elsewhere.
- (void)leavePasskeyPrompt;
// The user chose a phone on the card that asks for a security key: only then does the browser use Bluetooth, which the
// system may ask the user to allow.
- (void)usePhoneForPasskey;
// Translation (LAD-43): whether the page is offered to be translated, and what to.
@property (readonly) BOOL translationOffered;
@property (readonly) BOOL isTranslated;
@property (readonly) BOOL isDownloadingTranslationLanguages;
@property (readonly, copy) NSArray<LBTranslationTarget*>* translationTargets;
// "Use <the higher-quality models> (Slower)", or nil when none are offered.
@property (readonly, copy, nullable) NSString* higherQualityTranslationTitle;
@property (readonly) BOOL prefersHigherQualityTranslation;
- (void)translateToTargetAtIndex:(NSInteger)index;
- (void)downloadLanguagesForTargetAtIndex:(NSInteger)index;
- (void)showOriginal;
- (void)setPrefersHigherQualityTranslation:(BOOL)prefers;
// The site settings (LAD-35): the page's site, as "example.com", or nil for a page with none (as about: pages).
@property (readonly, copy, nullable) NSString* permissionSite;
// The permissions the user decided for the site, or that the page asked for. They change with onChange.
@property (readonly, copy) NSArray<LBSitePermission*>* sitePermissions;
- (void)setSitePermission:(NSString*)feature decision:(LBSitePermissionDecision)decision;
- (void)resetSitePermissions;
// The items of the last right-click menu, for the tester's status line: titles split by "|", "-" for a separator,
// and "(off)" after a disabled one.
@property (readonly) NSString* contextMenuLog;

@end

// Shows a tab's page: the frames the engine's GPU process draws, hosted from its CoreAnimation context. It sends the
// tab its size (in device pixels), its window's size and whether it can be seen, and clips the page to its rounded
// corners. A resize waits for a frame of the new size, so the page and the window change together.
@interface LBPageView : NSView
// For the tester's checks: what happened to the last few keys typed into pages.
@property (class, nonatomic, readonly) NSString* keyLog;

// The tab whose page this shows, or nil to show nothing.
@property (nonatomic, nullable) LBTab* tab;
@property (nonatomic) CGFloat cornerRadius;
// Whether the view is out of use: nothing is shown in it, or one of Spinne's own pages is shown over it. It then takes
// no keys and can't have the keyboard, and gives it up if it has it.
@property (nonatomic) BOOL inert;

// Whether a frame of the engine's has been shown in the view since the tab was set. Only says pixels arrived: the first
// frame of a page can come before the page finished loading, and be blank.
@property (nonatomic, readonly) BOOL hasPresentedFrame;
// The viewport this view last sent the tab, in device pixels.
@property (nonatomic, readonly) NSSize viewportSize;
// Called on the main thread when the two properties above change.
@property (nonatomic, copy, nullable) void (^onFrameChange)(void);
// Called when a mouse button goes down in the view, before the page gets it: a pane of a split view becomes the
// window's current one (LAD-53).
@property (nonatomic, copy, nullable) void (^onMouseDown)(void);

@end

// A row the address field suggests: a page from the history or the bookmarks, or a search.
typedef NS_ENUM(NSInteger, LBSuggestionKind) {
    LBSuggestionKindAddress,
    LBSuggestionKindHistory,
    LBSuggestionKindBookmark,
    LBSuggestionKindSearch,
    // There is no search engine to search with: the row offers to choose one (LAD-58).
    LBSuggestionKindChooseSearchEngine,
};

@interface LBSuggestion : NSObject
@property (nonatomic, readonly) LBSuggestionKind kind;
// What the field would hold for the row: an address, or the words to search for.
@property (nonatomic, readonly, copy) NSString* text;
@property (nonatomic, readonly, copy, nullable) NSString* title;
@property (nonatomic, readonly, copy, nullable) NSString* subtitle;
@property (nonatomic, readonly, copy, nullable) NSData* faviconPNG;
// The row for the text as typed: its address, or the search for it. Not a suggestion the search engine made.
@property (nonatomic, readonly) BOOL isVerbatim;
@end

// What the address field does as the user types in it: suggestions from the history, the bookmarks and the search
// engine, the text completed inline, and where Return goes. LibWebView's Omnibox, which the Qt frontend's location bar
// uses too.
@interface LBOmnibox : NSObject
- (instancetype)initWithPrivate:(BOOL)isPrivate;
// Whether it suggests anything: not until the browser's data is open.
@property (nonatomic, readonly) BOOL isAvailable;

// From the field.
- (void)beginEditing:(NSString*)text;
- (void)endEditing;
- (void)textEdited:(NSString*)text cursorAtEnd:(BOOL)cursorAtEnd;
- (void)cursorMoved:(BOOL)cursorAtEnd;
// Each says whether it took the key: when it didn't, the field does what it would.
- (BOOL)acceptCompletion;
- (void)willDeleteText;
- (void)returnPressed;
- (BOOL)escapeClosedPopup;
- (BOOL)selectNextSuggestion;
- (BOOL)selectPreviousSuggestion;
- (void)suggestionClicked:(NSInteger)row;
- (void)popupDismissed;

@property (nonatomic, readonly) BOOL isPopupVisible;
@property (nonatomic, readonly) NSArray<LBSuggestion*>* popupSuggestions;
// -1 for none.
@property (nonatomic, readonly) NSInteger popupSelectedRow;

// To the field: the text to show, and where the selected part of it starts (-1 for none), as for an inline completion.
@property (nonatomic, copy, nullable) void (^onDisplayChange)(NSString* text, NSInteger selectionStart);
@property (nonatomic, copy, nullable) void (^onPopupChange)(void);
// Where to go: an address, the search engine's for a search.
@property (nonatomic, copy, nullable) void (^onCommit)(NSString* text, NSURL* _Nullable url);
@end

// A site from the history, as the command bar shows the ones visited most (LAD-58).
@interface LBHistorySite : NSObject
@property (nonatomic, readonly, copy) NSString* url;
@property (nonatomic, readonly, copy, nullable) NSString* title;
@property (nonatomic, readonly, copy, nullable) NSData* faviconPNG;
@property (nonatomic, readonly, copy) NSDate* lastVisited;
@property (nonatomic, readonly) NSInteger visitCount;
@end

// A list of filters the content blocker can use, for Settings' Ad Blocking (LAD-72).
@interface LBBlockerList : NSObject
@property (readonly, copy) NSString* identifier;
@property (readonly, copy) NSString* name;
@property (readonly, copy) NSString* detail;
@property (readonly) BOOL enabled;
@property (readonly) BOOL builtIn;
@end

// The engine's settings that Spinne's Settings window shows (LAD-72). Each change is saved by the engine, as
// about:settings' are. Reading before the Hub connects gives the defaults.
@interface LBSettings : NSObject
@property (class) BOOL restoresPreviousSession;
// 1 is 100%.
@property (class) double defaultZoom;
// 0: as the system (or Spinne's own choice), 1: light, 2: dark.
@property (class) NSInteger websiteColorScheme;
@property (class) BOOL globalPrivacyControl;
// 0: allow sound and video, 1: block sound, 2: block sound and video.
@property (class) NSInteger autoplayPolicy;
// Camera, location, microphone and notifications: whether sites may ask (YES) or are blocked (NO).
+ (BOOL)sitesMayAskFor:(NSString*)permission;
+ (void)setSitesMayAsk:(BOOL)mayAsk for:(NSString*)permission;
@property (class) BOOL contentBlockerEnabled;
@property (class, readonly) NSArray<LBBlockerList*>* blockerLists;
+ (void)setBlockerList:(NSString*)identifier enabled:(BOOL)enabled;
@property (class) BOOL filterListUpdatesEnabled;
@property (class) BOOL backgroundNetworkingEnabled;
// YES to ask before sending a crash report, NO never to send one.
@property (class) BOOL asksToSendCrashReports;
@property (class, readonly) NSArray<NSString*>* languages;
@property (class) BOOL translationPrefersHigherQuality;
// Minutes before a tab that isn't shown gives back its memory; 0 never.
@property (class) NSInteger discardHiddenTabsAfterMinutes;
@end

// What the command bar asks of the history and the search engine (LAD-58).
@interface LBCommandBarData : NSObject
// The sites visited most of late, one page for each host, best first.
+ (NSArray<LBHistorySite*>*)frequentSites:(NSInteger)limit;
// The welcome's choices (LAD-73): the search engines there are, by name; the one searched with and whether it suggests as
// the user types; and whether ads and trackers are blocked.
+ (NSArray<NSString*>*)searchEngineNames;
+ (BOOL)searchSuggestionsEnabled;
+ (void)setSearchEngineNamed:(NSString*)name suggestions:(BOOL)suggestions;
+ (BOOL)contentBlockerEnabled;
+ (void)setContentBlockerEnabled:(BOOL)enabled;
// The history, the page visited last first, those whose title or address has the query, for Spinne's History window
// (LAD-71).
+ (NSArray<LBHistorySite*>*)historyMatching:(NSString*)query offset:(NSInteger)offset limit:(NSInteger)limit;
// Takes a page out of the history, as the user asked from a row that suggested it.
+ (void)removeHistoryEntryForURL:(NSString*)url;
// The search engine's name, as "Google", and its address for a search.
+ (nullable NSString*)searchEngineName;
+ (nullable NSURL*)searchURLForQuery:(NSString*)query;
@end

NS_ASSUME_NONNULL_END

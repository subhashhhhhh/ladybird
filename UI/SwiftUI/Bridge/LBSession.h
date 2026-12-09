/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#pragma once

// The session store: the windows and tabs that are open, each tab's back and forward history, and the tabs and windows
// that were closed, kept in the profile so the next launch brings them back. It is the store the Qt frontend uses
// (UI/Qt/SessionStore.cpp), so the two save the same format.
//
// Only normal windows are recorded. Nothing from a private window goes into the store.

#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

@class LBTab;

// A window's frame as the store keeps it: in points, from the top-left of the main screen.
@interface LBSessionGeometry : NSObject
@property (nonatomic) NSRect frame;
@property (nonatomic) BOOL maximized;
@end

// A tab the last run left open, which the next launch opens again.
@interface LBSessionTab : NSObject
@property (nonatomic, readonly) int64_t sessionTabID;
@property (nonatomic, readonly, copy) NSURL* url;
@property (nonatomic, readonly) BOOL pinned;
@end

// A window the last run left open, with its tabs in order.
@interface LBSessionWindow : NSObject
@property (nonatomic, readonly) int64_t sessionWindowID;
@property (nonatomic, readonly, copy) NSArray<LBSessionTab*>* tabs;
@property (nonatomic, readonly) NSInteger activeTabIndex;
@property (nonatomic, readonly, nullable) LBSessionGeometry* geometry;
@end

// A closed tab, or a closed window and its tabs, to open again (⇧⌘T). Open its tabs with +openTab:ofUnit:inWindow:atIndex:
// once the window they go in is known.
@interface LBReopenedUnit : NSObject
@property (nonatomic, readonly) NSInteger tabCount;
@property (nonatomic, readonly) BOOL wasWindow;
@property (nonatomic, readonly) NSInteger activeTabIndex;
// Where a closed tab was: its window (0 if none), and its place in that window's list (-1 if unknown).
@property (nonatomic, readonly) int64_t sourceWindowID;
@property (nonatomic, readonly) NSInteger sourceTabIndex;
@property (nonatomic, readonly, nullable) LBSessionGeometry* geometry;
// The unit's ID in the store: for a closed window, the ID it had while open.
@property (nonatomic, readonly) int64_t unitID;
// The ID one of its tabs had while open, 0 if unknown.
- (int64_t)tabIDAtIndex:(NSInteger)index;
@end

@interface LBSession : NSObject

// Opens the profile's store, once the Hub is connected: a store in memory only for a profile that keeps no sessions
// (such as a temporary one).
+ (void)start;

// The windows to open at launch, the frontmost last. Given once.
+ (NSArray<LBSessionWindow*>*)takeLaunchPlan;

// A window opened, or one from the launch plan was opened again (then pass its ID). Returns the window's ID in the
// store, or 0 if it could not be recorded.
+ (int64_t)windowOpened;
+ (void)windowClosing:(int64_t)windowID activeTabIndex:(NSInteger)activeTabIndex;
+ (void)windowActivated:(int64_t)windowID;
+ (void)windowGeometryChanged:(int64_t)windowID geometry:(LBSessionGeometry*)geometry;

// A tab opened in a window, at a place in its list. Its history is then kept as it changes.
+ (void)tabOpened:(LBTab*)tab inWindow:(int64_t)windowID atIndex:(NSInteger)index active:(BOOL)active;
// A tab from the launch plan, opened again: it takes back its history, or else loads its URL.
+ (void)restoreTab:(LBTab*)tab from:(LBSessionTab*)sessionTab;
+ (void)tabClosed:(LBTab*)tab keepForReopening:(BOOL)keepForReopening;
+ (void)tabMoved:(LBTab*)tab toWindow:(int64_t)windowID atIndex:(NSInteger)index;
+ (void)tabOrderChanged:(int64_t)windowID tabs:(NSArray<LBTab*>*)tabs;
+ (void)activeTabChanged:(LBTab*)tab;
// A tab became a pinned tile, or stopped being one. Pinned tabs come first in their window's list.
+ (void)tabPinnedChanged:(LBTab*)tab pinned:(BOOL)pinned;
// The tab's ID in the store, 0 if it doesn't keep the tab.
+ (int64_t)sessionTabIDOf:(LBTab*)tab;

// The closed tabs and windows, for ⇧⌘T.
@property (class, readonly) BOOL hasClosedUnits;
+ (nullable LBReopenedUnit*)takeMostRecentlyClosed;
// Opens one of the unit's tabs, with its history back, in a window at a place in its list, in a container if one is
// named. Nil if the Hub refuses.
+ (nullable LBTab*)openTab:(NSInteger)index ofUnit:(LBReopenedUnit*)unit inWindow:(int64_t)windowID atIndex:(NSInteger)tabIndex container:(nullable NSString*)containerID NS_SWIFT_NAME(openTab(_:of:inWindow:at:container:));

// After the last run ended unexpectedly more than the store restores by itself, the windows it left open, to offer
// to restore (empty if there are none). Take each with +takeClosedUnit:.
+ (NSArray<NSNumber*>*)unexpectedlyClosedUnitIDs;
+ (nullable LBReopenedUnit*)takeClosedUnit:(int64_t)unitID;

// Where the store keeps sessions, for the status panel: the database file, or nil when it keeps them in memory only.
@property (class, readonly, nullable) NSString* databasePath;
// The profile's data folder, for what the app keeps beside the store; nil when sessions are kept in memory only.
@property (class, readonly, nullable) NSString* dataDirectory;

// The app is quitting: its windows stay open in the store for the next launch, even as they close.
+ (void)applicationQuitting;
+ (void)applicationQuitAborted;
// The run ends normally. A run that never gets here (a crash) counts as unclean.
+ (void)markCleanExit;

@end

NS_ASSUME_NONNULL_END

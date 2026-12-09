/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#pragma once

// What the bridge's own Objective-C++ files see of an LBTab. Not part of the module Swift imports.

#include <UI/SwiftUI/Engine/View.h>

#import "LadybirdBridge.h"

@interface LBTab (Internal)
// Takes on a view the Hub opened itself. Nil if the Hub isn't connected, or doesn't know the view.
+ (nullable LBTab*)tabAdoptingViewID:(uint64_t)viewID isPrivate:(BOOL)isPrivate;
+ (nullable LBTab*)tabAdoptingViewID:(uint64_t)viewID isPrivate:(BOOL)isPrivate container:(nullable NSString*)containerID;
// The tab's view in the Hub, or null once the tab is closed.
- (nullable Ladybird::SwiftUIView*)engineView;
// The page view that shows the tab, if one does. A tab is shown in one place at a time.
@property (nonatomic, weak, nullable) LBPageView* pageView;
// The tab's row in the session store, or 0 if it has none (as in a private window).
@property (nonatomic) int64_t sessionTabID;
@end

@interface LBPageView (Internal)
// The page locked the pointer, or let it go: the cursor hides and stays put, and the mouse's moves go to the page.
- (void)pointerLockDidChange:(BOOL)locked;
@end

// What the Hub answered at launch, or null if it isn't connected.
Hub::InitialState const* _Nullable LBHubInitialState();
// A tab's history changed: the session store keeps it for the tab's row.
void LBSessionTabHistoryChanged(int64_t session_tab_id, WebView::SessionHistorySnapshot, URL::URL);

// A bitmap of the engine's as an NSImage of the same size in points, copying its pixels.
NSImage* _Nonnull LBImageFromBitmap(Gfx::Bitmap const&);

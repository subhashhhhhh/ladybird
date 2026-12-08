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
// The tab's view in the Hub, or null once the tab is closed.
- (nullable Ladybird::SwiftUIView*)engineView;
@end

// A bitmap of the engine's as an NSImage of the same size in points, copying its pixels.
NSImage* _Nonnull LBImageFromBitmap(Gfx::Bitmap const&);

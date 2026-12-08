/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#pragma once

// The only header Swift imports from the engine side. It must stay plain Objective-C: no C++ types, no AK, no Ladybird
// headers, so that Swift never has to understand the engine's own C++.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Where the browser finds its helper processes and resources, for this app bundle.
@interface LBEnvironment : NSObject

// Sets up the engine's paths for this process. Call once, before anything else in the bridge.
+ (void)initializePlatform;

// The full path of a helper process (for example "ladybird-hub") that the engine would launch, or nil if it is missing
// or not executable.
+ (nullable NSString*)pathForHelperProcess:(NSString*)name;

// The directory the engine loads its resources (fonts, themes, internal pages) from.
@property (class, readonly, copy) NSString* resourceRoot;

@end

NS_ASSUME_NONNULL_END

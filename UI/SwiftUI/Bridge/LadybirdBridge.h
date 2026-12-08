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

// The browser's Hub process, which the app starts and talks to over IPC.
@interface LBHub : NSObject

// Starts ladybird-hub with the app's command-line arguments (without AppKit's own -NS/-Apple options), and waits for
// it to answer. Call once, on the main thread, after +[LBEnvironment initializePlatform]. Blocks until the Hub answers.
+ (LBHubState)launch;

// Tells the Hub that the UI has asked for what its windows start out showing.
+ (void)notifyUIDidStart;

@property (class, readonly) LBHubState state;
// When the state is LBHubStateEnded, how the Hub ended. Otherwise 0.
@property (class, readonly) int exitStatus;
// When the state is LBHubStateFailed, why. Otherwise nil.
@property (class, readonly, copy, nullable) NSString* failureReason;
// The Hub's process ID, or 0 when not connected.
@property (class, readonly) pid_t processIdentifier;
// Where the Hub keeps this profile's settings, or nil when not connected.
@property (class, readonly, copy, nullable) NSString* configDirectory;
// The Hub's messages that arrived with no handler yet, in the order they first arrived.
@property (class, readonly, copy) NSArray<NSString*>* unhandledMessageNames;

@end

NS_ASSUME_NONNULL_END

/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// TESTER-OWNED. Prints each normal window that a process owns, one "<width> <height> <window-id> <on-screen 0|1>" per
// line. Reads only window bounds and owners, never pixels, so it captures nothing on screen.
//
// Windows on another Space (for example while the user works in a full-screen app) are not on screen, and the tests
// launch apps in the background so as not to switch Spaces. So a window counts whether or not it is on screen.
//
// Usage: WindowProbe <pid>

import CoreGraphics
import Foundation

guard CommandLine.arguments.count == 2, let pid = Int(CommandLine.arguments[1]) else {
    FileHandle.standardError.write("usage: WindowProbe <pid>\n".data(using: .utf8)!)
    exit(2)
}

let windows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
for window in windows {
    guard (window[kCGWindowOwnerPID as String] as? Int) == pid,
        (window[kCGWindowLayer as String] as? Int) == 0,
        let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
        (bounds["Width"] ?? 0) >= 100, (bounds["Height"] ?? 0) >= 100
    else { continue }
    let onScreen = (window[kCGWindowIsOnscreen as String] as? Bool) == true ? 1 : 0
    print(Int(bounds["Width"] ?? 0), Int(bounds["Height"] ?? 0), window[kCGWindowNumber as String] as? Int ?? 0, onScreen)
}

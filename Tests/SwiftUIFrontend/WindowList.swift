/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// TESTER-OWNED. Prints each normal window that a process owns, one per line, tab-separated:
// "<window-id>\t<x> <y> <width> <height>\t<on-screen 0|1>\t<title>". Reads only window bounds, owners and titles, never
// pixels. Needs no Accessibility permission (titles need Screen Recording, as captures do), so a suite can find a
// window to capture, and read a page's title from its window, in a copy that nothing drives.
//
// Usage: WindowList <pid>

import CoreGraphics
import Foundation

guard CommandLine.arguments.count == 2, let pid = Int(CommandLine.arguments[1]) else {
    FileHandle.standardError.write("usage: WindowList <pid>\n".data(using: .utf8)!)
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
    let frame = ["X", "Y", "Width", "Height"].map { String(Int(bounds[$0] ?? 0)) }.joined(separator: " ")
    let title = (window[kCGWindowName as String] as? String) ?? ""
    print("\(window[kCGWindowNumber as String] as? Int ?? 0)\t\(frame)\t\(onScreen)\t\(title)")
}

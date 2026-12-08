/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// TESTER-OWNED. Exercises the LadybirdBridge API (UI/SwiftUI/Bridge/LadybirdBridge.h) from inside a copy of the app
// bundle. lad7_app_target.sh builds it, drops it into Contents/MacOS of the copy, and runs it. Each check prints one
// "PASS <name>" or "FAIL <name>: <why>" line; the exit status is the number of failures.
//
// Usage: BridgeProbe <bundle-dir> <helper-name>...

import Foundation
import LadybirdBridge

var failures = 0

func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
    if condition {
        print("PASS \(name)")
    } else {
        failures += 1
        print("FAIL \(name): \(detail())")
    }
}

let arguments = CommandLine.arguments
guard arguments.count >= 3 else {
    print("FAIL usage: BridgeProbe <bundle-dir> <helper-name>...")
    exit(1)
}
let bundle = URL(fileURLWithPath: arguments[1]).standardizedFileURL.path
let helpers = Array(arguments[2...])
let macOSDirectory = bundle + "/Contents/MacOS"

// initializePlatform is documented as call-once; a second call must be harmless.
LBEnvironment.initializePlatform()
LBEnvironment.initializePlatform()

// The resource root is the bundle's own Contents/Resources, and it holds what the engine loads.
let resourceRoot = LBEnvironment.resourceRoot
check("resource-root-is-own-bundle", resourceRoot == bundle + "/Contents/Resources",
    "got \(resourceRoot), want \(bundle)/Contents/Resources")
for entry in ["themes", "fonts", "icons"] {
    var isDirectory: ObjCBool = false
    let exists = FileManager.default.fileExists(atPath: resourceRoot + "/" + entry, isDirectory: &isDirectory)
    check("resource-root-has-\(entry)", exists && isDirectory.boolValue, "\(resourceRoot)/\(entry) is missing")
}

// Every helper resolves to the copy in this bundle, not to the Qt bundle or anywhere else.
for helper in helpers {
    let path = LBEnvironment.path(forHelperProcess: helper)
    check("helper-found-\(helper)", path != nil, "nil")
    if let path {
        check("helper-in-own-bundle-\(helper)", path == macOSDirectory + "/" + helper,
            "got \(path), want \(macOSDirectory)/\(helper)")
    }
}

// The header promises nil for a helper that is missing or not executable.
check("missing-helper-is-nil", LBEnvironment.path(forHelperProcess: "ladybird-does-not-exist") == nil,
    "returned \(LBEnvironment.path(forHelperProcess: "ladybird-does-not-exist") ?? "")")
check("non-executable-helper-is-nil", LBEnvironment.path(forHelperProcess: "ladybird-probe-noexec") == nil,
    "returned a path for a file without the execute bit")

// A directory has the search (x) bit, but it is not an executable helper.
check("directory-is-not-a-helper", LBEnvironment.path(forHelperProcess: "ladybird-probe-dir") == nil,
    "returned \(LBEnvironment.path(forHelperProcess: "ladybird-probe-dir") ?? "") for a directory")
check("empty-name-is-nil", LBEnvironment.path(forHelperProcess: "") == nil,
    "returned \(LBEnvironment.path(forHelperProcess: "") ?? "") for an empty name")

// A helper name is a file name. It must not reach outside Contents/MacOS.
for name in ["../MacOS/ladybird-hub", "../../../../../../../../bin/ls", "/bin/ls"] {
    let path = LBEnvironment.path(forHelperProcess: name)
    check("path-name-rejected-\(name)", path == nil, "returned \(path ?? "")")
}

exit(Int32(failures))

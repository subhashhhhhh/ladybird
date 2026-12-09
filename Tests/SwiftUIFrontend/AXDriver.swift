// TESTER-OWNED. Drives one app's window through the accessibility API, without activating it: the app is never brought
// to the front and never takes key focus from the user.
//
// Usage:
//   AXDriver <pid> read <identifier>           prints the element's text (AXValue, else AXTitle, else AXDescription)
//   AXDriver <pid> enabled <identifier>        prints "yes" or "no"
//   AXDriver <pid> exists <identifier>         exit 0 if there is such an element
//   AXDriver <pid> submit <identifier> <text>  focuses a text field in its window, sets its value and confirms it, as
//                                              typing and Return would
//   AXDriver <pid> type <identifier> <text>    the same without confirming: the field keeps focus and the text
//   AXDriver <pid> focus | unfocus <identifier>  gives a text field the window's focus, or takes it away
//   AXDriver <pid> press <identifier>          presses a button
//   AXDriver <pid> windows                     prints the number of the app's windows
//   AXDriver <pid> close-window                presses the close button of the app's first window
//   AXDriver <pid> minimize | unminimize       minimizes the app's first window to the Dock, or brings it back
//                                              (NB: unminimize activates the app: use only with the user's OK)
//   AXDriver <pid> hide | unhide               hides the app (as Command-H does), or shows it again
//   AXDriver <pid> frame <identifier>         prints the element's frame on screen, in points: "x y width height"
//   AXDriver <pid> window-frame                prints the first window's frame on screen, in points
//   AXDriver <pid> resize <width> <height>     resizes the first window, in points
//   AXDriver <pid> move <x> <y>                moves the first window's top-left corner to x, y on screen, in points
//   AXDriver <pid> resize-drag <steps> <w0> <h0> <w1> <h1>
//                                              resizes the first window from one size to another in steps 16 ms
//                                              apart, as dragging its corner does; prints the slowest step in ms
//   AXDriver <pid> reopen                      sends this app (only) the reopen event a Dock click sends
//   AXDriver <pid> quit                        sends this app (only) the quit event, as Quit in its menu would
//   AXDriver <pid> dump                        prints every element with an identifier
//   AXDriver <pid> count <identifier>          prints how many elements have that identifier
//   AXDriver <pid> read-all <identifier>       prints the text of each of them, one per line, in order
//   AXDriver <pid> selected <identifier>       prints the 1-based positions of those that are selected (AXSelected),
//                                              space-separated
//   AXDriver <pid> nth <identifier> <n> <command> [child-identifier] [text]
//                                              runs read, exists, press, select, frame, actions (prints its action
//                                              names), "parents" (role and actions of it and each element above it, up
//                                              to the window) or "act <name>" (performs the action whose name contains
//                                              <name>)
//                                              on the nth (1-based) such element, or, given a child identifier, on
//                                              that element inside it
//   AXDriver <pid> focused <identifier>        prints "yes" if the element has its window's focus, else "no"
//   AXDriver <pid> frontmost                   prints the pid of the frontmost app (any pid will do as <pid>)
//   AXDriver <pid> window-title                prints the first window's title
//   AXDriver <pid> window-buttons              prints the frames of the first window's close, minimize and zoom buttons
//   AXDriver <pid> menu <menu title> <item title>  presses an item of the app's menu bar, as clicking it would
//   AXDriver <pid> menu-items <menu title>     prints that menu's items: "title<TAB>shortcut<TAB>on|off", one per line;
//                                              "*" lists every menu's, each line starting with the menu's title
//
// With AXDRIVER_WINDOW=<text> in the environment, only windows whose title contains that text count, for every
// command ("the first window" is then the first such window). With AXDRIVER_WINDOW_AT="<x> <y>", only the windows
// whose frame holds that point on screen count.
//   AXDriver <pid> press-titled <title>        presses the button with that title, in any window or sheet
//   AXDriver <pid> context-press <title>       presses the item with that title in the context menu that is open
//   AXDriver <pid> raise                       brings the first window in front of the app's others (AXRaise; the
//                                              app itself stays where it is among apps)
//   AXDriver <pid> window-ids                  prints each window's AXIdentifier, one per line (steady, unlike titles)
//   AXDriver <pid> cg-windows                  prints the app's on-screen windows from the window server: "layer x y w h
//                                              name" (menus are layer 101), whatever accessibility shows
//   AXDriver <pid> screens                     prints each screen's visible frame (no menu bar or Dock) in the same
//                                              top-left coordinates as frames: "x y w h" (any pid will do)
//   AXDriver <pid> window-titles               prints each window's title, one per line
//   AXDriver <pid> app-children                prints the role and title of each of the app's own children (open
//                                              menus show here), and their items
//
// Every command that acts checks that the frontmost app is the same before and after, and fails if the app came to the
// front (exit 3).

import AppKit
import ApplicationServices

func fail(_ message: String, _ code: Int32 = 1) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(code)
}

let args = CommandLine.arguments
guard args.count >= 3, let pid = pid_t(args[1]) else { fail("usage: AXDriver <pid> <command> [arguments]", 2) }
guard AXIsProcessTrusted() else { fail("no Accessibility permission for this process", 4) }
let command = args[2]
let app = AXUIElementCreateApplication(pid)
AXUIElementSetMessagingTimeout(app, 5)

func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: AnyObject?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
    return value
}

func children(_ element: AXUIElement) -> [AXUIElement] {
    (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
}

// NB: AXWindows and the app's children leave out windows on another Space, but AXMainWindow and AXFocusedWindow still
//     name them.
func windows() -> [AXUIElement] {
    var result = (attribute(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
    for name in [kAXMainWindowAttribute, kAXFocusedWindowAttribute] {
        if let window = attribute(app, name), CFGetTypeID(window) == AXUIElementGetTypeID() {
            let window = window as! AXUIElement
            if !result.contains(where: { CFEqual($0, window) }) { result.append(window) }
        }
    }
    // Only real windows: not sheets, drawers or the like that some apps list.
    result = result.filter { (attribute($0, kAXRoleAttribute) as? String) == kAXWindowRole }
    if let only = ProcessInfo.processInfo.environment["AXDRIVER_WINDOW"], !only.isEmpty {
        result = result.filter { ((attribute($0, kAXTitleAttribute) as? String) ?? "").contains(only) }
    }
    if let at = ProcessInfo.processInfo.environment["AXDRIVER_WINDOW_AT"], !at.isEmpty {
        let v = at.split(separator: " ").compactMap { Double($0) }
        guard v.count == 2 else { fail("AXDRIVER_WINDOW_AT must be \"x y\"", 2) }
        result = result.filter { window in
            guard let p = attribute(window, kAXPositionAttribute), let z = attribute(window, kAXSizeAttribute) else { return false }
            var point = CGPoint.zero, size = CGSize.zero
            AXValueGetValue(p as! AXValue, .cgPoint, &point)
            AXValueGetValue(z as! AXValue, .cgSize, &size)
            return CGRect(origin: point, size: size).contains(CGPoint(x: v[0], y: v[1]))
        }
    }
    return result
}

func walk(_ element: AXUIElement, depth: Int = 0, _ visit: (AXUIElement) -> Bool) -> Bool {
    if visit(element) { return true }
    guard depth < 40 else { return false }
    for child in children(element) where walk(child, depth: depth + 1, visit) { return true }
    return false
}

func find(_ identifier: String) -> AXUIElement? {
    var found: AXUIElement?
    for window in windows() {
        if walk(window, { element in
            if (attribute(element, "AXIdentifier") as? String) == identifier { found = element; return true }
            return false
        }) { break }
    }
    return found
}

func findAll(_ identifier: String, in roots: [AXUIElement]? = nil) -> [AXUIElement] {
    var found: [AXUIElement] = []
    for root in roots ?? windows() {
        _ = walk(root) { element in
            if (attribute(element, "AXIdentifier") as? String) == identifier { found.append(element) }
            return false
        }
    }
    return found
}

func menuItem(_ menuTitle: String, _ itemTitle: String?) -> (AXUIElement, [AXUIElement]) {
    guard let bar = attribute(app, kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID() else { fail("no menu bar") }
    for top in children(bar as! AXUIElement) where (attribute(top, kAXTitleAttribute) as? String) == menuTitle {
        let items = children(top).flatMap { children($0) }
        guard let itemTitle else { return (top, items) }
        for item in items where (attribute(item, kAXTitleAttribute) as? String) == itemTitle { return (item, items) }
        fail("no item \(itemTitle) in menu \(menuTitle)")
    }
    fail("no menu \(menuTitle)")
}

func text(_ element: AXUIElement) -> String {
    for name in [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute] {
        if let s = attribute(element, name) as? String, !s.isEmpty { return s }
    }
    return ""
}

func frontmost() -> pid_t { NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0 }

func acting(_ body: () -> Void) {
    let before = frontmost()
    body()
    // Give an activation a moment to show.
    RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    let after = frontmost()
    if after == pid && before != pid { fail("the app came to the front (frontmost was pid \(before), now \(after))", 3) }
}

func element(_ identifier: String) -> AXUIElement {
    guard let element = find(identifier) else { fail("no element with identifier \(identifier)") }
    return element
}

switch command {
case "read":
    guard args.count == 4 else { fail("read <identifier>", 2) }
    print(text(element(args[3])))
case "tree", "tree-press", "tree-menu", "tree-set":
    // tree <identifier>: every element under it, one line each: depth, role, then title/description/value in quotes.
    // tree-press <identifier> <role> <name>: presses the first element under it with that role whose title,
    // description or value is that name. For page content, which carries no identifiers. tree-menu: the same, but
    // shows its context menu (AXShowMenu), as a right-click would.
    // tree-set <identifier> <role> <name> <value>: focuses that element and sets its value (a page's text field).
    guard (command == "tree" && args.count == 4) || ((command == "tree-press" || command == "tree-menu") && args.count == 6) || (command == "tree-set" && args.count == 7) else { fail("tree <identifier> | tree-press|tree-menu <identifier> <role> <name> | tree-set <identifier> <role> <name> <value>", 2) }
    let root = element(args[3])
    func name(_ e: AXUIElement) -> [String] {
        [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap { attribute(e, $0) as? String }.filter { !$0.isEmpty }
    }
    var found: AXUIElement?
    func walk(_ e: AXUIElement, _ depth: Int) {
        guard depth < 40, found == nil else { return }
        let role = attribute(e, kAXRoleAttribute) as? String ?? "?"
        if command == "tree" {
            print(String(repeating: "  ", count: depth) + role + name(e).map { " \"\($0.replacingOccurrences(of: "\n", with: " "))\"" }.joined())
        } else if depth > 0 && role == args[4] && name(e).contains(args[5]) {
            found = e; return
        }
        for c in children(e) { walk(c, depth + 1) }
    }
    walk(root, 0)
    if command != "tree" {
        guard let target = found else { fail("no \(args[4]) named \(args[5]) under \(args[3])") }
        if command == "tree-set" {
            acting {
                let focus = AXUIElementSetAttributeValue(target, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                if focus != .success { fail("could not focus: \(focus.rawValue)") }
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
                let set = AXUIElementSetAttributeValue(target, kAXValueAttribute as CFString, args[6] as CFString)
                if set != .success { fail("could not set the value: \(set.rawValue)") }
            }
        } else {
            acting {
                let result = AXUIElementPerformAction(target, (command == "tree-menu" ? kAXShowMenuAction : kAXPressAction) as CFString)
                if result != .success { fail("could not press: \(result.rawValue)") }
            }
        }
    }
case "selection":
    // The selected text of a field (an inline completion shows selected).
    guard args.count == 4 else { fail("selection <identifier>", 2) }
    print(attribute(element(args[3]), kAXSelectedTextAttribute) as? String ?? "")
case "help":
    guard args.count == 4 else { fail("help <identifier>", 2) }
    print(attribute(element(args[3]), kAXHelpAttribute) as? String ?? "")
case "enabled":
    guard args.count == 4 else { fail("enabled <identifier>", 2) }
    print((attribute(element(args[3]), kAXEnabledAttribute) as? Bool ?? false) ? "yes" : "no")
case "exists":
    guard args.count == 4 else { fail("exists <identifier>", 2) }
    exit(find(args[3]) == nil ? 1 : 0)
case "submit", "type":
    guard args.count == 5 else { fail("\(command) <identifier> <text>", 2) }
    let field = element(args[3])
    acting {
        // NB: Focus within the window only; this doesn't activate the app. Without it, SwiftUI's binding doesn't take
        //     the new value, and the field submits what it had before.
        let focus = AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        if focus != .success { fail("could not focus: \(focus.rawValue)") }
        // A person takes far longer than this between clicking into the field and pressing Return.
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        let set = AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, args[4] as CFString)
        if set != .success { fail("could not set the value: \(set.rawValue)") }
        if command == "type" { return }
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        let confirm = AXUIElementPerformAction(field, kAXConfirmAction as CFString)
        if confirm != .success { fail("could not confirm: \(confirm.rawValue)") }
    }
case "focus", "unfocus":
    guard args.count == 4 else { fail("\(command) <identifier>", 2) }
    let field = element(args[3])
    acting {
        let value = command == "focus" ? kCFBooleanTrue : kCFBooleanFalse
        let result = AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, value!)
        if result != .success { fail("could not \(command): \(result.rawValue)") }
    }
case "press":
    guard args.count == 4 else { fail("press <identifier>", 2) }
    let button = element(args[3])
    acting {
        let result = AXUIElementPerformAction(button, kAXPressAction as CFString)
        if result != .success { fail("could not press: \(result.rawValue)") }
    }
case "windows":
    print(windows().count)
case "close-window":
    guard let window = windows().first else { fail("no window") }
    guard let close = attribute(window, kAXCloseButtonAttribute) else { fail("the window has no close button") }
    acting {
        let result = AXUIElementPerformAction(close as! AXUIElement, kAXPressAction as CFString)
        if result != .success { fail("could not press close: \(result.rawValue)") }
    }
case "frame", "window-frame":
    let target: AXUIElement
    if command == "frame" {
        guard args.count == 4 else { fail("frame <identifier>", 2) }
        target = element(args[3])
    } else {
        guard let window = windows().first else { fail("no window") }
        target = window
    }
    var position = CGPoint.zero
    var size = CGSize.zero
    guard let p = attribute(target, kAXPositionAttribute), let s = attribute(target, kAXSizeAttribute) else { fail("no frame") }
    AXValueGetValue(p as! AXValue, .cgPoint, &position)
    AXValueGetValue(s as! AXValue, .cgSize, &size)
    print("\(Int(position.x.rounded())) \(Int(position.y.rounded())) \(Int(size.width.rounded())) \(Int(size.height.rounded()))")
case "resize":
    guard args.count == 5, let w = Double(args[3]), let h = Double(args[4]) else { fail("resize <width> <height>", 2) }
    guard let window = windows().first else { fail("no window") }
    var size = CGSize(width: w, height: h)
    acting {
        let result = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!)
        if result != .success { fail("could not resize: \(result.rawValue)") }
    }
case "move":
    guard args.count == 5, let x = Double(args[3]), let y = Double(args[4]) else { fail("move <x> <y>", 2) }
    guard let window = windows().first else { fail("no window") }
    var point = CGPoint(x: x, y: y)
    acting {
        let result = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &point)!)
        if result != .success { fail("could not move: \(result.rawValue)") }
    }
case "resize-drag":
    guard args.count == 8, let steps = Int(args[3]), steps > 0, let w0 = Double(args[4]), let h0 = Double(args[5]),
          let w1 = Double(args[6]), let h1 = Double(args[7]) else { fail("resize-drag <steps> <w0> <h0> <w1> <h1>", 2) }
    guard let window = windows().first else { fail("no window") }
    var slowest = 0.0
    acting {
        for i in 0...steps {
            let t = Double(i) / Double(steps)
            var size = CGSize(width: (w0 + (w1 - w0) * t).rounded(), height: (h0 + (h1 - h0) * t).rounded())
            let started = Date()
            let result = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!)
            if result != .success { fail("could not resize at step \(i): \(result.rawValue)") }
            let took = Date().timeIntervalSince(started) * 1000
            slowest = max(slowest, took)
            if took < 16 { RunLoop.current.run(until: Date().addingTimeInterval((16 - took) / 1000)) }
        }
    }
    print(Int(slowest.rounded()))
case "minimize", "unminimize":
    guard let window = windows().first else { fail("no window") }
    acting {
        let value = command == "minimize" ? kCFBooleanTrue : kCFBooleanFalse
        let result = AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, value!)
        if result != .success { fail("could not \(command): \(result.rawValue)") }
    }
case "hide", "unhide":
    acting {
        let value = command == "hide" ? kCFBooleanTrue : kCFBooleanFalse
        let result = AXUIElementSetAttributeValue(app, kAXHiddenAttribute as CFString, value!)
        if result != .success { fail("could not \(command): \(result.rawValue)") }
    }
case "reopen", "quit":
    let target = NSAppleEventDescriptor(processIdentifier: pid)
    let id = command == "reopen" ? AEEventID(kAEReopenApplication) : AEEventID(kAEQuitApplication)
    let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: id, targetDescriptor: target,
        returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
    acting {
        do { _ = try event.sendEvent(options: [.noReply], timeout: 5) } catch { fail("could not send \(command): \(error)") }
    }
case "dump":
    for window in windows() {
        _ = walk(window) { element in
            if let id = attribute(element, "AXIdentifier") as? String, !id.isEmpty {
                print("\(id)\t\(attribute(element, kAXRoleAttribute) as? String ?? "?")\t\(text(element))")
            }
            return false
        }
    }
case "count":
    guard args.count == 4 else { fail("count <identifier>", 2) }
    print(findAll(args[3]).count)
case "labels":
    // An element's label, even when it has a value: AXDescription, else the attributed description's string, else
    // AXTitle, else its value.
    guard args.count == 4 else { fail("labels <identifier>", 2) }
    for element in findAll(args[3]) {
        var label = (attribute(element, kAXDescriptionAttribute) as? String) ?? ""
        if label.isEmpty, let a = attribute(element, "AXAttributedDescription") as? NSAttributedString { label = a.string }
        if label.isEmpty { label = (attribute(element, kAXTitleAttribute) as? String) ?? "" }
        if label.isEmpty { label = text(element) }
        print(label)
    }
case "read-all":
    guard args.count == 4 else { fail("read-all <identifier>", 2) }
    for element in findAll(args[3]) { print(text(element)) }
case "selected":
    guard args.count == 4 else { fail("selected <identifier>", 2) }
    let all = findAll(args[3])
    print(all.indices.filter { (attribute(all[$0], kAXSelectedAttribute) as? Bool) == true }.map { String($0 + 1) }.joined(separator: " "))
case "nth":
    guard args.count >= 6, let n = Int(args[4]), n >= 1 else { fail("nth <identifier> <n> <command> [child-identifier]", 2) }
    let all = findAll(args[3])
    guard n <= all.count else { fail("only \(all.count) elements with identifier \(args[3])") }
    var target = all[n - 1]
    let childIndex = args[5] == "act" ? 7 : 6
    if args.count > childIndex {
        guard let child = findAll(args[childIndex], in: [target]).first else { fail("no \(args[childIndex]) in \(args[3]) \(n)") }
        target = child
    }
    var names: CFArray?
    AXUIElementCopyActionNames(target, &names)
    let actionNames = (names as? [String]) ?? []
    switch args[5] {
    case "read": print(text(target))
    case "help": print(attribute(target, kAXHelpAttribute) as? String ?? "")
    case "attrs":
        // Every attribute and its value, to tell a live element from a stale one.
        var names: CFArray?
        AXUIElementCopyAttributeNames(target, &names)
        for name in (names as? [String]) ?? [] {
            var value: CFTypeRef?
            let result = AXUIElementCopyAttributeValue(target, name as CFString, &value)
            let shown = result == .success ? String(describing: value!).replacingOccurrences(of: "\n", with: " ").prefix(120) : "error \(result.rawValue)"
            print("\(name)\t\(shown)")
        }
    case "enabled": print((attribute(target, kAXEnabledAttribute) as? Bool ?? false) ? "yes" : "no")
    case "exists": exit(0)
    case "frame":
        guard let p = attribute(target, kAXPositionAttribute), let z = attribute(target, kAXSizeAttribute) else { fail("no frame") }
        var point = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &point)
        AXValueGetValue(z as! AXValue, .cgSize, &size)
        print("\(Int(point.x)) \(Int(point.y)) \(Int(size.width)) \(Int(size.height))")
    case "press":
        acting {
            let result = AXUIElementPerformAction(target, kAXPressAction as CFString)
            if result != .success { fail("could not press: \(result.rawValue)") }
        }
    case "parents":
        var e: AXUIElement? = target
        while let current = e {
            var n: CFArray?
            AXUIElementCopyActionNames(current, &n)
            let role = attribute(current, kAXRoleAttribute) as? String ?? "?"
            print("\(role)\t\(attribute(current, "AXIdentifier") as? String ?? "")\t\(((n as? [String]) ?? []).map { $0.split(separator: "\n").first.map(String.init) ?? $0 }.joined(separator: ","))")
            if role == kAXWindowRole { break }
            if let parent = attribute(current, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() { e = (parent as! AXUIElement) } else { e = nil }
        }
    case "actions":
        for name in actionNames { print(name.replacingOccurrences(of: "\n", with: " | ")) }
    case "act":
        guard args.count > 6, let name = actionNames.first(where: { $0.contains(args[6]) }) else { fail("no such action; it has: \(actionNames)") }
        acting {
            let result = AXUIElementPerformAction(target, name as CFString)
            if result != .success { fail("could not perform \(name): \(result.rawValue)") }
        }
    case "select-row":
        // Selects the table row this element sits in (an AXRow ancestor), as VoiceOver does.
        var row: AXUIElement? = target
        while let r = row, (attribute(r, kAXRoleAttribute) as? String) != (kAXRowRole as String) {
            guard let parent = attribute(r, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { row = nil; break }
            row = (parent as! AXUIElement)
        }
        guard let found = row else { fail("no AXRow above \(args[3]) \(n)") }
        acting {
            let result = AXUIElementSetAttributeValue(found, kAXSelectedAttribute as CFString, kCFBooleanTrue)
            if result != .success { fail("could not select the row: \(result.rawValue)") }
        }
    case "select":
        acting {
            let result = AXUIElementSetAttributeValue(target, kAXSelectedAttribute as CFString, kCFBooleanTrue)
            if result != .success { fail("could not select: \(result.rawValue)") }
        }
    default: fail("nth: unknown command \(args[5])", 2)
    }
case "focused":
    guard args.count == 4 else { fail("focused <identifier>", 2) }
    print((attribute(element(args[3]), kAXFocusedAttribute) as? Bool ?? false) ? "yes" : "no")
case "press-titled", "context-press":
    guard args.count == 4 else { fail("\(command) <title>", 2) }
    let role = command == "press-titled" ? kAXButtonRole : kAXMenuItemRole
    var found: AXUIElement?
    // NB: An open context menu is a child of the app, not of a window.
    let roots = command == "press-titled" ? windows() : children(app).filter { (attribute($0, kAXRoleAttribute) as? String) == kAXMenuRole }
    for root in roots {
        if walk(root, { e in
            if (attribute(e, kAXRoleAttribute) as? String) == role, (attribute(e, kAXTitleAttribute) as? String) == args[3] { found = e; return true }
            return false
        }) { break }
    }
    guard let found else { fail("no \(role) titled \(args[3])") }
    acting {
        let result = AXUIElementPerformAction(found, kAXPressAction as CFString)
        if result != .success { fail("could not press: \(result.rawValue)") }
    }
case "raise":
    guard let window = windows().first else { fail("no window") }
    acting {
        let result = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        if result != .success { fail("could not raise: \(result.rawValue)") }
    }
case "press-open-menu-item":
    // Presses the item with this exact title in a menu that is open (a context menu shows as an AXMenu child of the app).
    guard args.count > 3 else { fail("press-open-menu-item needs a title") }
    let wanted = args[3]
    for menu in children(app) where (attribute(menu, kAXRoleAttribute) as? String) == kAXMenuRole {
        for item in children(menu) where (attribute(item, kAXTitleAttribute) as? String) == wanted {
            AXUIElementPerformAction(item, kAXPressAction as CFString)
            exit(0)
        }
    }
    fail("no open menu item \(wanted)")
case "app-children":
    for child in children(app) {
        print("\(attribute(child, kAXRoleAttribute) as? String ?? "?")\t\(attribute(child, kAXTitleAttribute) as? String ?? "")")
        for item in children(child) where (attribute(child, kAXRoleAttribute) as? String) == kAXMenuRole {
            print("  \(attribute(item, kAXRoleAttribute) as? String ?? "?")\t\(attribute(item, kAXTitleAttribute) as? String ?? "")")
        }
    }
case "window-ids":
    for window in windows() { print(attribute(window, "AXIdentifier") as? String ?? "") }
case "cg-windows":
    let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
    for w in list where (w[kCGWindowOwnerPID as String] as? Int) == Int(pid) {
        let b = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
        func n(_ k: String) -> Int { Int((b[k] as? Double) ?? Double((b[k] as? Int) ?? 0)) }
        print("\(w[kCGWindowLayer as String] as? Int ?? -1) \(n("X")) \(n("Y")) \(n("Width")) \(n("Height")) \(w[kCGWindowName as String] as? String ?? "")")
    }
case "screens":
    let mainHeight = NSScreen.screens.first?.frame.height ?? 0
    for screen in NSScreen.screens {
        let f = screen.visibleFrame
        print("\(Int(f.minX)) \(Int(mainHeight - f.maxY)) \(Int(f.width)) \(Int(f.height))")
    }
case "window-titles":
    for window in windows() { print(attribute(window, kAXTitleAttribute) as? String ?? "") }
case "frontmost":
    print(frontmost())
case "focused-window-title":
    // The window that has the keyboard (AXFocusedWindow), not the top of the stack: a floating panel can be on top
    // without being key.
    guard let window = attribute(app, kAXFocusedWindowAttribute), CFGetTypeID(window) == AXUIElementGetTypeID() else { fail("no focused window") }
    print(attribute(window as! AXUIElement, kAXTitleAttribute) as? String ?? "")
case "window-title":
    guard let window = windows().first else { fail("no window") }
    print(attribute(window, kAXTitleAttribute) as? String ?? "")
case "window-buttons":
    guard let window = windows().first else { fail("no window") }
    for name in [kAXCloseButtonAttribute, kAXMinimizeButtonAttribute, kAXZoomButtonAttribute] {
        guard let b = attribute(window, name), let p = attribute(b as! AXUIElement, kAXPositionAttribute),
              let z = attribute(b as! AXUIElement, kAXSizeAttribute) else { fail("no \(name)") }
        var point = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &point)
        AXValueGetValue(z as! AXValue, .cgSize, &size)
        print("\(Int(point.x)) \(Int(point.y)) \(Int(size.width)) \(Int(size.height))")
    }
case "menu":
    guard args.count == 5 else { fail("menu <menu title> <item title>", 2) }
    let (item, _) = menuItem(args[3], args[4])
    if (attribute(item, kAXEnabledAttribute) as? Bool) == false { fail("\(args[4]) is disabled", 5) }
    acting {
        let result = AXUIElementPerformAction(item, kAXPressAction as CFString)
        if result != .success { fail("could not press: \(result.rawValue)") }
    }
case "menu-items":
    guard args.count == 4 else { fail("menu-items <menu title>", 2) }
    let mods: [Int: String] = [0: "⌘", 1: "⇧⌘", 2: "⌥⌘", 3: "⌥⇧⌘", 4: "⌃⌘", 5: "⌃⇧⌘", 8: "", 9: "⇧", 12: "⌃", 13: "⌃⇧"]
    var menus: [(String, [AXUIElement])] = []
    if args[3] == "*" {
        guard let bar = attribute(app, kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID() else { fail("no menu bar") }
        for top in children(bar as! AXUIElement) {
            menus.append((attribute(top, kAXTitleAttribute) as? String ?? "?", children(top).flatMap { children($0) }))
        }
    } else {
        menus = [("", menuItem(args[3], nil).1)]
    }
    for (menuTitle, items) in menus { for item in items {
        guard let title = attribute(item, kAXTitleAttribute) as? String, !title.isEmpty else { continue }
        let key = attribute(item, kAXMenuItemCmdCharAttribute) as? String ?? ""
        let m = (attribute(item, kAXMenuItemCmdModifiersAttribute) as? Int) ?? 0
        let glyph = attribute(item, kAXMenuItemCmdGlyphAttribute) as? Int ?? 0
        let enabled = (attribute(item, kAXEnabledAttribute) as? Bool) ?? true
        let shortcut = key.isEmpty && glyph == 0 ? "" : (mods[m] ?? "m\(m)") + (key.isEmpty ? "g\(glyph)" : key == "\t" ? "Tab" : key)
        print("\(menuTitle.isEmpty ? "" : menuTitle + "\t")\(title)\t\(shortcut)\t\(enabled ? "on" : "off")")
    } }
default:
    fail("unknown command \(command)", 2)
}

// TESTER-OWNED. Posts real mouse, scroll and key events, as a person's would arrive, for the input tests (LAD-12).
//
// These events go to the frontmost app and the real pointer moves. So every command that posts takes the pid it is
// meant for, and refuses (exit 3) unless that app is frontmost: if the user switches to another app, nothing is typed
// or clicked there. Run only with the user's OK.
//
// Coordinates are global, in points, from the top-left of the main screen.
//
// Usage: InputPoster <command> ...
//   activate <pid>                                 brings the app to the front (the one command that changes focus)
//   frontmost                                      prints the frontmost app's pid
//   move <pid> <x> <y>
//   click <pid> <x> <y> [button 0-4] [count] [modifiers]   count 2 is a double click; modifiers as for key
//   drag <pid> <x0> <y0> <x1> <y1> [steps]
//   wheel <pid> <x> <y> <lines-y> [lines-x] [times]   a mouse wheel, by the line; negative y scrolls down the page
//   swipe <pid> <x> <y> <pixels-y> [momentum]      a touchpad scroll: began, changed..., ended, then momentum
//   key <pid> <name> [modifiers]                   presses and releases one key; modifiers: cmd,shift,ctrl,opt
//   hold <pid> <name> <ms>                         holds one key down that long, with autorepeats as a held key sends
//   type <pid> <text>                              types ASCII text on a US layout, by the keys that make it
//   clipboard-save <file> | clipboard-restore <file> | clipboard-set <text> | clipboard-get | clipboard-types
//   cursor                                         prints the name of the current system cursor
//   layout                                         prints the current keyboard layout's id

import AppKit
import Carbon

func fail(_ message: String, _ code: Int32 = 1) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(code)
}

let args = CommandLine.arguments
guard args.count >= 2 else { fail("usage: InputPoster <command> ...", 2) }
let command = args[1]

func frontmostPid() -> pid_t { NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0 }

func requireFront(_ pidText: String) {
    guard let pid = pid_t(pidText) else { fail("bad pid \(pidText)", 2) }
    if frontmostPid() != pid { fail("refusing: pid \(pid) is not frontmost (\(frontmostPid()) is)", 3) }
}

func number(_ i: Int) -> Double {
    guard args.count > i, let v = Double(args[i]) else { fail("argument \(i) must be a number", 2) }
    return v
}

func pause(_ ms: Double) { usleep(useconds_t(ms * 1000)) }

let source = CGEventSource(stateID: .hidSystemState)

func post(_ event: CGEvent?) {
    guard let event else { fail("could not make an event") }
    event.post(tap: .cghidEventTap)
}

func mouseTypes(_ button: Int) -> (CGEventType, CGEventType, CGEventType, CGMouseButton) {
    switch button {
    case 0: return (.leftMouseDown, .leftMouseUp, .leftMouseDragged, .left)
    case 1: return (.rightMouseDown, .rightMouseUp, .rightMouseDragged, .right)
    default: return (.otherMouseDown, .otherMouseUp, .otherMouseDragged, CGMouseButton(rawValue: UInt32(button == 2 ? 2 : button))!)
    }
}

// The buttons as AppKit numbers them: 0 left, 1 right, 2 middle, 3 back, 4 forward.
func click(_ point: CGPoint, button: Int, count: Int, modifiers: CGEventFlags = []) {
    let (down, up, _, cgButton) = mouseTypes(button)
    post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left))
    pause(60)
    for i in 1...count {
        let d = CGEvent(mouseEventSource: source, mouseType: down, mouseCursorPosition: point, mouseButton: cgButton)
        d?.setIntegerValueField(.mouseEventClickState, value: Int64(i))
        d?.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button))
        if !modifiers.isEmpty { d?.flags = modifiers }
        post(d)
        pause(30)
        let u = CGEvent(mouseEventSource: source, mouseType: up, mouseCursorPosition: point, mouseButton: cgButton)
        u?.setIntegerValueField(.mouseEventClickState, value: Int64(i))
        u?.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button))
        if !modifiers.isEmpty { u?.flags = modifiers }
        post(u)
        pause(60)
    }
}

let keyCodes: [String: CGKeyCode] = [
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14,
    "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27,
    "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41,
    "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50, " ": 49,
    "return": 36, "tab": 48, "space": 49, "delete": 51, "escape": 53, "left": 123, "right": 124, "down": 125, "up": 126,
    "home": 115, "end": 119, "pageup": 116, "pagedown": 121, "forwarddelete": 117, "f5": 96,
]
let shifted: [Character: Character] = [
    "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0", "_": "-", "+": "=",
    "{": "[", "}": "]", "|": "\\", ":": ";", "\"": "'", "<": ",", ">": ".", "?": "/", "~": "`",
]

func flags(_ text: String) -> CGEventFlags {
    var f: CGEventFlags = []
    for part in text.split(separator: ",") {
        switch part {
        case "cmd": f.insert(.maskCommand)
        case "shift": f.insert(.maskShift)
        case "ctrl": f.insert(.maskControl)
        case "opt": f.insert(.maskAlternate)
        case "": break
        default: fail("unknown modifier \(part)", 2)
        }
    }
    return f
}

let modifierKeys: [(CGEventFlags, CGKeyCode)] = [(.maskCommand, 55), (.maskShift, 56), (.maskControl, 59), (.maskAlternate, 58)]

// Presses a key as a person does: the modifier keys go down first and come up last.
func press(_ code: CGKeyCode, _ mods: CGEventFlags) {
    var held: CGEventFlags = []
    for (flag, key) in modifierKeys where mods.contains(flag) {
        held.insert(flag)
        let e = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true)
        e?.flags = held
        post(e)
        pause(20)
    }
    let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true)
    down?.flags = mods
    post(down)
    pause(40)
    let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
    up?.flags = mods
    post(up)
    pause(20)
    for (flag, key) in modifierKeys.reversed() where mods.contains(flag) {
        held.remove(flag)
        let e = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)
        e?.flags = held
        post(e)
        pause(20)
    }
    pause(30)
}

func pasteboardSnapshot() -> [[String: Data]] {
    (NSPasteboard.general.pasteboardItems ?? []).map { item in
        var types: [String: Data] = [:]
        for type in item.types { if let data = item.data(forType: type) { types[type.rawValue] = data } }
        return types
    }
}

switch command {
case "activate":
    guard args.count == 3, let pid = pid_t(args[2]), let app = NSRunningApplication(processIdentifier: pid) else { fail("activate <pid>", 2) }
    app.activate()
    for _ in 0..<50 where frontmostPid() != pid { pause(100) }
    if frontmostPid() != pid { fail("could not bring pid \(pid) to the front") }
case "frontmost":
    print(frontmostPid())
case "move":
    requireFront(args[2])
    // Set the deltas from where the pointer is, as a real mouse does: while the cursor is held (pointer lock), the
    // position stays put and only the deltas say how far it moved.
    let to = CGPoint(x: number(3), y: number(4))
    let from = CGEvent(source: nil)?.location ?? to
    let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: to, mouseButton: .left)
    move?.setIntegerValueField(.mouseEventDeltaX, value: Int64((to.x - from.x).rounded()))
    move?.setIntegerValueField(.mouseEventDeltaY, value: Int64((to.y - from.y).rounded()))
    post(move)
    pause(50)
case "click":
    requireFront(args[2])
    let button = args.count > 5 ? Int(number(5)) : 0
    let count = args.count > 6 ? Int(number(6)) : 1
    click(CGPoint(x: number(3), y: number(4)), button: button, count: count, modifiers: args.count > 7 ? flags(args[7]) : [])
case "drag":
    requireFront(args[2])
    let from = CGPoint(x: number(3), y: number(4)), to = CGPoint(x: number(5), y: number(6))
    let steps = args.count > 7 ? Int(number(7)) : 20
    post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: from, mouseButton: .left))
    pause(60)
    post(CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: from, mouseButton: .left))
    pause(40)
    for i in 1...steps {
        let t = Double(i) / Double(steps)
        let p = CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)
        post(CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: p, mouseButton: .left))
        pause(16)
    }
    post(CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: to, mouseButton: .left))
    pause(60)
case "wheel":
    requireFront(args[2])
    let at = CGPoint(x: number(3), y: number(4))
    let ly = Int32(number(5)), lx = args.count > 6 ? Int32(number(6)) : 0
    let times = args.count > 7 ? Int(number(7)) : 1
    post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: at, mouseButton: .left))
    pause(60)
    for _ in 0..<times {
        post(CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: ly, wheel2: lx, wheel3: 0))
        pause(120)
    }
case "swipe":
    requireFront(args[2])
    let at = CGPoint(x: number(3), y: number(4))
    let total = number(5)
    let momentum = args.count > 6 ? number(6) != 0 : true
    post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: at, mouseButton: .left))
    pause(60)
    func scroll(_ dy: Double, phase: Int64, momentumPhase: Int64) {
        let e = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 1, wheel1: Int32(dy.rounded()), wheel2: 0, wheel3: 0)
        e?.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        e?.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        e?.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentumPhase)
        post(e)
        pause(16)
    }
    // Phases as CoreGraphics numbers them: 1 began, 2 changed, 4 ended; momentum 1 begin, 2 continue, 3 end.
    let steps = 10
    scroll(0, phase: 1, momentumPhase: 0)
    for _ in 0..<steps { scroll(total / Double(steps), phase: 2, momentumPhase: 0) }
    scroll(0, phase: 4, momentumPhase: 0)
    if momentum {
        var v = total / Double(steps)
        scroll(v, phase: 0, momentumPhase: 1)
        for _ in 0..<15 { v *= 0.8; scroll(v, phase: 0, momentumPhase: 2) }
        scroll(0, phase: 0, momentumPhase: 3)
    }
case "key":
    requireFront(args[2])
    guard args.count >= 4, let code = keyCodes[args[3].lowercased()] else { fail("key <pid> <name> [modifiers]", 2) }
    press(code, flags(args.count > 4 ? args[4] : ""))
case "hold":
    requireFront(args[2])
    guard args.count == 5, let code = keyCodes[args[3].lowercased()], let ms = Int(args[4]) else { fail("hold <pid> <name> <ms>", 2) }
    post(CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true))
    // The system's key repeat starts after its initial delay, then repeats; a posted key doesn't repeat by itself.
    var held = 0
    pause(500); held += 500
    while held < ms {
        let r = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true)
        r?.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        post(r)
        pause(80); held += 80
    }
    post(CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false))
    pause(50)
case "type":
    requireFront(args[2])
    guard args.count == 4 else { fail("type <pid> <text>", 2) }
    for ch in args[3] {
        requireFront(args[2])
        if let base = shifted[ch], let code = keyCodes[String(base)] {
            press(code, .maskShift)
        } else if ch.isUppercase, let code = keyCodes[ch.lowercased()] {
            press(code, .maskShift)
        } else if let code = keyCodes[String(ch)] {
            press(code, [])
        } else {
            fail("cannot type \(ch)", 2)
        }
    }
case "clipboard-save":
    let snapshot = pasteboardSnapshot()
    let data = try! PropertyListSerialization.data(fromPropertyList: snapshot, format: .binary, options: 0)
    FileManager.default.createFile(atPath: args[2], contents: data)
case "clipboard-restore":
    guard let data = FileManager.default.contents(atPath: args[2]),
          let snapshot = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Data]] else { fail("cannot read \(args[2])") }
    NSPasteboard.general.clearContents()
    let items = snapshot.map { types -> NSPasteboardItem in
        let item = NSPasteboardItem()
        for (type, value) in types { item.setData(value, forType: NSPasteboard.PasteboardType(type)) }
        return item
    }
    if !items.isEmpty { NSPasteboard.general.writeObjects(items) }
case "clipboard-set":
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(args[2], forType: .string)
case "clipboard-get":
    print(NSPasteboard.general.string(forType: .string) ?? "")
case "clipboard-types":
    print((NSPasteboard.general.types ?? []).map(\.rawValue).joined(separator: " "))
case "cursor":
    // NB: The current cursor is a copy, not one of NSCursor's own objects; its hot spot and size tell them apart.
    guard let current = NSCursor.currentSystem else { print("none"); exit(0) }
    let named: [(String, NSCursor)] = [("arrow", .arrow), ("pointingHand", .pointingHand), ("iBeam", .iBeam), ("crosshair", .crosshair),
        ("openHand", .openHand), ("closedHand", .closedHand), ("notAllowed", .operationNotAllowed), ("resizeLeftRight", .resizeLeftRight)]
    let name = named.first { $0.1.hotSpot == current.hotSpot && $0.1.image.size == current.image.size }?.0 ?? "other"
    print("\(name) hotspot=\(current.hotSpot) size=\(current.image.size)")
case "layout":
    let source = TISCopyCurrentKeyboardLayoutInputSource().takeRetainedValue()
    let id = Unmanaged<CFString>.fromOpaque(TISGetInputSourceProperty(source, kTISPropertyInputSourceID)).takeUnretainedValue()
    print(id as String)
default:
    fail("unknown command \(command)", 2)
}

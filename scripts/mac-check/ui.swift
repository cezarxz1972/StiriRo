// Drives NewsRo through the macOS accessibility API, for scripts/mac-check/run.sh.
//
//   ui <pid> dump                        print the accessibility tree
//   ui <pid> exists <text>               succeed when an element carries this text
//   ui <pid> press <text>                press the first button / row with this text
//   ui <pid> press-end <text>            click the right end of that element (the „+" of a section header)
//   ui <pid> action <name>               perform the first accessibility action with this name
//   ui <pid> type <field> <text>         focus the text field labelled <field> and type
//   ui <pid> write <text>                type where the cursor is
//   ui <pid> key <code> [cmd]            press a virtual key
//   ui <pid> scroll <lines>              scroll in the middle of the main window
//   ui <pid> place <x> <y> <w> <h>       move and resize the main window
//   ui <pid> scroll-at <x%> <lines>      scroll at that share of the main window's width
//   ui <pid> glide <points/s> <seconds>  scroll like two fingers on a trackpad, 60 steps a second
//   ui <pid> click <x%> <y%>             click at a position inside the main window
import AppKit
import ApplicationServices

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("ui: \(message)\n".utf8))
    exit(1)
}

func value<T>(_ element: AXUIElement, _ name: String) -> T? {
    var result: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
    return result as? T
}

func texts(_ element: AXUIElement) -> [String] {
    [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXPlaceholderValueAttribute, kAXIdentifierAttribute, kAXHelpAttribute]
        .compactMap { value(element, $0) as String? }.filter { !$0.isEmpty }
}

func role(_ element: AXUIElement) -> String { value(element, kAXRoleAttribute) ?? "?" }
func children(_ element: AXUIElement) -> [AXUIElement] { value(element, kAXChildrenAttribute) ?? [] }

/// Depth-first walk; `visit` returns true to stop.
@discardableResult
func walk(_ element: AXUIElement, path: [AXUIElement] = [], _ visit: (AXUIElement, [AXUIElement]) -> Bool) -> Bool {
    if visit(element, path) { return true }
    guard path.count < 60 else { return false }
    for child in children(element) where walk(child, path: path + [element], visit) { return true }
    return false
}

func frame(_ element: AXUIElement) -> CGRect? {
    var position: CFTypeRef?, size: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position) == .success,
          AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size) == .success,
          let position, let size else { return nil }
    var rect = CGRect.zero
    AXValueGetValue(position as! AXValue, .cgPoint, &rect.origin)
    AXValueGetValue(size as! AXValue, .cgSize, &rect.size)
    return rect
}

func click(_ point: CGPoint) {
    for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(80_000)
    }
}

func write(_ text: String) {
    for character in text {
        let units = Array(String(character).utf16)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
            // A shortcut pressed just before would otherwise leave ⌘ on these letters.
            event?.flags = []
            event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            event?.post(tap: .cghidEventTap)
            usleep(20_000)
        }
    }
}

let arguments = CommandLine.arguments
guard arguments.count >= 3, let pid = pid_t(arguments[1]) else { fail("usage: ui <pid> <command> …") }
guard AXIsProcessTrusted() else { fail("no accessibility permission") }
let app = AXUIElementCreateApplication(pid)
NSRunningApplication(processIdentifier: pid)?.activate()
usleep(200_000)

func mainWindowFrame() -> CGRect {
    let windows: [AXUIElement] = value(app, kAXWindowsAttribute) ?? []
    guard let rect = windows.compactMap(frame).max(by: { $0.width * $0.height < $1.width * $1.height }) else { fail("no window") }
    return rect
}

/// Windows only: the menu bar repeats many labels.
func find(_ text: String, roles: Set<String>? = nil) -> (AXUIElement, [AXUIElement])? {
    var found: (AXUIElement, [AXUIElement])?
    for exact in [true, false] {
        for window in (value(app, kAXWindowsAttribute) as [AXUIElement]?) ?? [] {
            walk(window) { element, path in
                if let roles, !roles.contains(role(element)) { return false }
                guard texts(element).contains(where: { exact ? $0 == text : $0.contains(text) }) else { return false }
                found = (element, path)
                return true
            }
            if found != nil { return found }
        }
    }
    return nil
}

switch arguments[2] {
case "dump":
    for window in (value(app, kAXWindowsAttribute) as [AXUIElement]?) ?? [] {
        walk(window) { element, path in
            print(String(repeating: " ", count: path.count) + role(element), texts(element).map { String($0.prefix(300)) })
            return false
        }
    }
case "exists":
    guard find(arguments[3]) != nil else { fail("not found: \(arguments[3])") }
case "press":
    let buttons: Set<String> = ["AXButton", "AXMenuButton", "AXCheckBox", "AXRadioButton"]
    guard let (element, path) = find(arguments[3], roles: buttons) ?? find(arguments[3]) else { fail("not found: \(arguments[3])") }
    print("press:", role(element), texts(element), frame(element) ?? .zero)
    if buttons.contains(role(element)), AXUIElementPerformAction(element, kAXPressAction as CFString) == .success { break }
    if let row = path.last(where: { role($0) == "AXRow" }),
       AXUIElementSetAttributeValue(row, kAXSelectedAttribute as CFString, kCFBooleanTrue) == .success { break }
    guard let rect = frame(element) else { fail("no position: \(arguments[3])") }
    click(CGPoint(x: rect.midX, y: rect.midY))
case "press-end":
    guard let (element, _) = find(arguments[3]), let rect = frame(element) else { fail("not found: \(arguments[3])") }
    print("press-end:", role(element), texts(element), rect)
    click(CGPoint(x: rect.maxX - 6, y: rect.midY))
case "action":
    var done = false
    for window in (value(app, kAXWindowsAttribute) as [AXUIElement]?) ?? [] where !done {
        done = walk(window) { element, _ in
            var names: CFArray?
            guard AXUIElementCopyActionNames(element, &names) == .success,
                  let action = (names as? [String])?.first(where: { $0.contains(arguments[3]) }) else { return false }
            print("action:", role(element), texts(element))
            // An action that opens a menu only returns once the menu closes.
            AXUIElementSetMessagingTimeout(element, 1)
            AXUIElementPerformAction(element, action as CFString)
            return true
        }
    }
    if !done { fail("no action: \(arguments[3])") }
case "type":
    guard let (element, _) = find(arguments[3], roles: ["AXTextField", "AXTextArea"]), let rect = frame(element) else { fail("no field: \(arguments[3])") }
    click(CGPoint(x: rect.maxX - 12, y: rect.midY))
    usleep(300_000)
    write(arguments[4])
case "write":
    write(arguments[3])
case "key":
    guard let code = CGKeyCode(arguments[3]) else { fail("bad key") }
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
        event?.flags = arguments.dropFirst(4).contains("cmd") ? .maskCommand : []
        event?.post(tap: .cghidEventTap)
        usleep(60_000)
    }
case "place":
    let numbers = arguments.dropFirst(3).compactMap(Double.init)
    let windows: [AXUIElement] = value(app, kAXWindowsAttribute) ?? []
    guard numbers.count == 4, let window = windows.first else { fail("bad place") }
    var origin = CGPoint(x: numbers[0], y: numbers[1]), size = CGSize(width: numbers[2], height: numbers[3])
    // Twice: a window wider than the screen may refuse the new position until it is smaller.
    for _ in 0..<2 {
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &origin)!)
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!)
    }
case "scroll", "scroll-at":
    let window = mainWindowFrame()
    let atShare = arguments[2] == "scroll-at"
    let lines = Int32(arguments[atShare ? 4 : 3]) ?? 0
    let x = atShare ? window.minX + window.width * (Double(arguments[3]) ?? 50) / 100 : window.midX + 100
    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: x, y: window.midY), mouseButton: .left)?.post(tap: .cghidEventTap)
    for _ in 0..<20 {
        CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: -lines / 20, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
        usleep(100_000)
    }
case "glide":
    let window = mainWindowFrame()
    guard let speed = Double(arguments[3]), let seconds = Double(arguments[4]) else { fail("bad speed") }
    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: window.midX + 100, y: window.midY), mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(100_000)
    let steps = Int(seconds * 60), start = Date.now
    for step in 0...steps {
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: step == steps ? 0 : Int32(-speed / 60), wheel2: 0, wheel3: 0)
        event?.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        // Began, changed, ended: the phases a trackpad sends.
        event?.setIntegerValueField(.scrollWheelEventScrollPhase, value: step == 0 ? 1 : step == steps ? 4 : 2)
        event?.post(tap: .cghidEventTap)
        let next = start.addingTimeInterval(Double(step + 1) / 60).timeIntervalSinceNow
        if next > 0 { Thread.sleep(forTimeInterval: next) }
    }
case "click":
    let window = mainWindowFrame()
    guard let x = Double(arguments[3]), let y = Double(arguments[4]) else { fail("bad position") }
    click(CGPoint(x: window.minX + window.width * x / 100, y: window.minY + window.height * y / 100))
default:
    fail("unknown command \(arguments[2])")
}

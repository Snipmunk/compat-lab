// Hands and eyes of a macOS desk: types with real key codes of the active layout, clicks, reads the focused element.
// macdesk type <text> <delayMs> | key <cmd+shift+space> <times> | mouse <click|move|drag|scroll> x y … | focus | windows
// macdesk activate <regex> | clip [set <text>] | layout <name> | fields <pid>
import AppKit
import ApplicationServices
import Carbon
import Foundation

let args = Array(CommandLine.arguments.dropFirst())
let source = CGEventSource(stateID: .hidSystemState)

func out(_ value: Any) {
    let data = try! JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
    print(String(data: data, encoding: .utf8)!)
}
func fail(_ text: String) -> Never { out(["error": text]); exit(1) }
func post(_ code: CGKeyCode, _ down: Bool, _ flags: CGEventFlags) {
    let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
    event?.flags = flags
    event?.post(tap: .cghidEventTap)
}
let modifierCodes: [(CGEventFlags, CGKeyCode)] = [(.maskCommand, 55), (.maskShift, 56), (.maskAlternate, 58), (.maskControl, 59)]
func press(_ code: CGKeyCode, _ flags: CGEventFlags, hold: UInt32 = 8_000) {
    var active: CGEventFlags = []
    for (flag, key) in modifierCodes where flags.contains(flag) { active.insert(flag); post(key, true, active); usleep(4_000) }
    post(code, true, flags); usleep(hold); post(code, false, flags)
    for (flag, key) in modifierCodes.reversed() where flags.contains(flag) { active.remove(flag); usleep(4_000); post(key, false, active) }
}

// Character → key code and modifiers on the layout that is active now.
func layoutMap() -> [String: (CGKeyCode, CGEventFlags)] {
    var map: [String: (CGKeyCode, CGEventFlags)] = [:]
    let input = TISCopyCurrentKeyboardLayoutInputSource().takeRetainedValue()
    guard let pointer = TISGetInputSourceProperty(input, kTISPropertyUnicodeKeyLayoutData) else { return map }
    let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
    data.withUnsafeBytes { raw in
        let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress!
        for (state, flags) in [(UInt32(0), CGEventFlags()), (2, .maskShift), (8, .maskAlternate), (10, [.maskAlternate, .maskShift])] {
            for code in CGKeyCode(0)..<CGKeyCode(51) where ![36, 48].contains(code) {
                var dead: UInt32 = 0, length = 0
                var chars = [UniChar](repeating: 0, count: 4)
                UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), state, UInt32(LMGetKbdType()),
                               OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &length, &chars)
                if length > 0 {
                    let text = String(utf16CodeUnits: chars, count: length)
                    if map[text] == nil { map[text] = (code, flags) }
                }
            }
        }
    }
    map["\n"] = (36, []); map["\t"] = (48, []); map[" "] = (49, [])
    return map
}
let named: [String: CGKeyCode] = ["enter": 36, "tab": 48, "space": 49, "backspace": 51, "esc": 53, "delete": 117, "home": 115,
    "end": 119, "pgup": 116, "pgdn": 121, "left": 123, "right": 124, "down": 125, "up": 126, "f1": 122, "f2": 120, "f3": 99,
    "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111]
let modifiers: [String: CGEventFlags] = ["cmd": .maskCommand, "shift": .maskShift, "alt": .maskAlternate, "option": .maskAlternate, "ctrl": .maskControl]

func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: AnyObject?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

switch args.first ?? "" {
case "type":
    let map = layoutMap(), delay = UInt32(args.count > 2 ? args[2] : "60")! * 1000
    var packets = ""
    for character in args[1] {
        let text = String(character)
        if let (code, flags) = map[text] { press(code, flags) } else {
            packets += text
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                let units = Array(text.utf16)
                event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                event?.flags = []
                event?.post(tap: .cghidEventTap)
            }
        }
        usleep(delay > 8_000 ? delay - 8_000 : 1_000)
    }
    out(["typed": args[1].count, "packets": packets])
case "key":
    var flags: CGEventFlags = [], code: CGKeyCode?
    for part in args[1].lowercased().split(separator: "+").map(String.init) {
        if let flag = modifiers[part] { flags.insert(flag) } else if let key = named[part] { code = key } else { code = layoutMap()[part]?.0 }
    }
    guard let code else { fail("unknown key \(args[1])") }
    for _ in 0..<(Int(args.count > 2 ? args[2] : "1") ?? 1) { press(code, flags); usleep(60_000) }
    out(["key": args[1]])
case "mouse":
    let action = args[1], numbers = args.dropFirst(2).compactMap(Double.init)
    let button = args.contains("right") ? CGMouseButton.right : .left
    let (down, up): (CGEventType, CGEventType) = button == .right ? (.rightMouseDown, .rightMouseUp) : (.leftMouseDown, .leftMouseUp)
    let point = CGPoint(x: numbers.count > 1 ? numbers[0] : 0, y: numbers.count > 1 ? numbers[1] : 0)
    func mouse(_ type: CGEventType, _ at: CGPoint, _ clicks: Int64 = 1) {
        let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: at, mouseButton: button)
        event?.setIntegerValueField(.mouseEventClickState, value: clicks)
        event?.flags = []
        event?.post(tap: .cghidEventTap)
        usleep(30_000)
    }
    if action == "scroll" {
        CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 1, wheel1: Int32(numbers.last ?? 0), wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
    } else {
        mouse(.mouseMoved, point)
        if action == "click" { for n in 1...Int64(numbers.count > 2 ? max(1, numbers[2]) : 1) { mouse(down, point, n); mouse(up, point, n) } }
        if action == "drag" {
            mouse(down, point)
            let target = CGPoint(x: numbers[2], y: numbers[3])
            let stepX: Double = (target.x - point.x) / 10, stepY: Double = (target.y - point.y) / 10
            for step in 1...10 { mouse(.leftMouseDragged, CGPoint(x: point.x + stepX * Double(step), y: point.y + stepY * Double(step))) }
            mouse(up, target)
        }
    }
    out([:] as [String: String])
case "focus":
    var result: [String: Any] = ["app": NSWorkspace.shared.frontmostApplication?.localizedName ?? "",
        "bundle": NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "", "trusted": AXIsProcessTrusted(),
        "secureInput": IsSecureEventInputEnabled()]
    // The system-wide question often stays unanswered for a helper without a window; the program itself knows.
    var focused = attribute(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute)
    if focused == nil, let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier {
        focused = attribute(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute)
    }
    if let element = focused {
        let element = element as! AXUIElement
        result["role"] = attribute(element, kAXRoleAttribute) as? String ?? ""
        result["subrole"] = attribute(element, kAXSubroleAttribute) as? String ?? ""
        let title = attribute(element, kAXTitleAttribute) as? String
        let description = attribute(element, kAXDescriptionAttribute) as? String
        result["name"] = title ?? description ?? ""
        if let text = attribute(element, kAXValueAttribute) as? String { result["text"] = String(text.prefix(20000)) }
    }
    out(result)
case "fields":   // text fields a program reports, without switching anything on in it
    guard args.count > 1, let pid = pid_t(args[1]) else { fail("which process?") }
    var fields: [[String: Any]] = [], seen = 0
    let until = Date().addingTimeInterval(7)
    func walk(_ element: AXUIElement, _ depth: Int) {
        seen += 1
        if depth > 45 || seen > 8000 || Date() > until { return }
        let role = attribute(element, kAXRoleAttribute) as? String ?? ""
        if ["AXTextArea", "AXTextField", "AXComboBox", "AXSearchField"].contains(role) {
            var point = CGPoint.zero, size = CGSize.zero
            if let value = attribute(element, kAXPositionAttribute) { AXValueGetValue(value as! AXValue, .cgPoint, &point) }
            if let value = attribute(element, kAXSizeAttribute) { AXValueGetValue(value as! AXValue, .cgSize, &size) }
            let subrole = attribute(element, kAXSubroleAttribute) as? String ?? ""
            let enabled = attribute(element, kAXEnabledAttribute) as? Bool ?? true
            if enabled && subrole != "AXSecureTextField" && size.width > 0 {
                fields.append(["art": role, "class": subrole, "name": (attribute(element, kAXTitleAttribute) as? String ?? "") + (attribute(element, kAXDescriptionAttribute) as? String ?? ""),
                               "rect": [Int(point.x), Int(point.y), Int(point.x + size.width), Int(point.y + size.height)]])
            }
            if role == "AXTextArea" { return }
        }
        for child in (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { walk(child, depth + 1) }
    }
    for window in (attribute(AXUIElementCreateApplication(pid), kAXWindowsAttribute) as? [AXUIElement]) ?? [] { walk(window, 0) }
    out(["fields": fields])
case "windows":
    let front = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    var rows: [[String: Any]] = []
    for row in list {
        let bounds = row[kCGWindowBounds as String] as? [String: Double] ?? [:]
        let x = bounds["X"] ?? 0, y = bounds["Y"] ?? 0, width = bounds["Width"] ?? 0, height = bounds["Height"] ?? 0
        let pid = row[kCGWindowOwnerPID as String] as? Int32 ?? 0
        var entry: [String: Any] = [:]
        entry["title"] = row[kCGWindowName as String] as? String ?? ""
        entry["exe"] = row[kCGWindowOwnerName as String] as? String ?? ""
        entry["pid"] = Int(pid)
        entry["layer"] = row[kCGWindowLayer as String] as? Int ?? 0
        entry["front"] = pid == front
        entry["rect"] = [x, y, x + width, y + height]
        rows.append(entry)
    }
    out(["windows": rows])
case "activate":
    let expression = try! NSRegularExpression(pattern: args[1], options: [.caseInsensitive])
    guard let app = NSWorkspace.shared.runningApplications.first(where: { app in
        let name = (app.localizedName ?? "") + " " + (app.bundleIdentifier ?? "")
        return app.activationPolicy != .prohibited && expression.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
    }) else { fail("no program matches \(args[1])") }
    app.activate(options: [.activateAllWindows]); usleep(400_000)
    // Since macOS 14 a background helper may not push a program forward; accessibility and the launcher still may.
    func front() -> Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier }
    if !front() { AXUIElementSetAttributeValue(AXUIElementCreateApplication(app.processIdentifier), kAXFrontmostAttribute as CFString, kCFBooleanTrue); usleep(400_000) }
    if !front(), let url = app.bundleURL { NSWorkspace.shared.open(url); usleep(900_000) }
    out(["front": NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier, "app": app.localizedName ?? ""])
case "clip":
    if args.count > 2 && args[1] == "set" { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(args[2], forType: .string); out(["set": args[2].count]) }
    else {
        var result: [String: Any] = ["types": (NSPasteboard.general.types ?? []).map { $0.rawValue }]
        if let text = NSPasteboard.general.string(forType: .string) { result["text"] = text } else { result["text"] = NSNull() }
        out(result)
    }
case "layout":
    let all = TISCreateInputSourceList(nil, true).takeRetainedValue() as! [TISInputSource]
    guard let input = all.first(where: {
        guard let id = TISGetInputSourceProperty($0, kTISPropertyInputSourceID) else { return false }
        return (Unmanaged<CFString>.fromOpaque(id).takeUnretainedValue() as String).lowercased().hasSuffix("." + args[1].lowercased())
    }) else { fail("no layout \(args[1])") }
    TISEnableInputSource(input); let code = TISSelectInputSource(input); usleep(300_000)
    out(["code": Int(code), "asked": args[1]])
case "screen":
    let bounds = CGDisplayBounds(CGMainDisplayID())
    out(["screen": [Int(bounds.width), Int(bounds.height)]])
default: fail("unknown command")
}

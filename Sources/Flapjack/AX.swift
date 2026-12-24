import AppKit
import ApplicationServices
import StackCore

// Private but long-stable calls that every macOS window manager relies on.
// They work with System Integrity Protection on.
@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError
@_silgen_name("CGSMainConnectionID")
private func CGSMainConnectionID() -> Int32
@_silgen_name("CGSCopyManagedDisplaySpaces")
private func CGSCopyManagedDisplaySpaces(_ connection: Int32) -> Unmanaged<CFArray>?
@_silgen_name("CGSCopySpacesForWindows")
private func CGSCopySpacesForWindows(_ connection: Int32, _ mask: Int32, _ windows: CFArray) -> Unmanaged<CFArray>?

extension AXUIElement {
    func get<T>(_ name: String) -> T? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(self, name as CFString, &value) == .success else { return nil }
        return value as? T
    }

    func element(_ name: String) -> AXUIElement? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(self, name as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    @discardableResult
    func set(_ name: String, _ value: AnyObject) -> Bool {
        AXUIElementSetAttributeValue(self, name as CFString, value) == .success
    }

    var windowID: WindowID? {
        var id: CGWindowID = 0
        return _AXUIElementGetWindow(self, &id) == .success && id != 0 ? id : nil
    }

    private func axValue(_ name: String) -> AXValue? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(self, name as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        return (value as! AXValue)
    }

    var frame: CGRect? {
        var origin = CGPoint.zero, size = CGSize.zero
        guard let p = axValue(kAXPositionAttribute), AXValueGetValue(p, .cgPoint, &origin),
              let s = axValue(kAXSizeAttribute), AXValueGetValue(s, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    func setPosition(_ point: CGPoint) {
        var point = point
        set(kAXPositionAttribute, AXValueCreate(.cgPoint, &point)!)
    }

    func setSize(_ size: CGSize) {
        var size = size
        set(kAXSizeAttribute, AXValueCreate(.cgSize, &size)!)
    }

    /// True once the window behind this is gone for good, not when its app is just slow to answer.
    var isInvalid: Bool {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(self, kAXRoleAttribute as CFString, &value) == .invalidUIElement
    }

    var isFullScreen: Bool { self.get("AXFullScreen") ?? false }

    func isSettable(_ name: String) -> Bool {
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(self, name as CFString, &settable) == .success && settable.boolValue
    }
}

/// False once a window is closed, also when its app keeps it to show again later.
/// Hidden and minimized windows count as closed here, so check for those first.
func isOpen(_ id: WindowID) -> Bool {
    let connection = CGSMainConnectionID()
    let spaces = CGSCopySpacesForWindows(connection, 7, [NSNumber(value: id)] as CFArray)?.takeRetainedValue() as? [NSNumber]
    return isOpen(spaces: (spaces ?? []).map(\.uint64Value), showing: showingSpaces(connection), isOnScreen: isOnScreen(id))
}

/// Some closed windows still claim to be on a Space. If that Space is showing and they are not, they
/// are closed. On any other Space there is no telling, so they count as open.
func isOpen(spaces: [UInt64], showing: Set<UInt64>, isOnScreen: Bool) -> Bool {
    isOnScreen || (!spaces.isEmpty && showing.isDisjoint(with: spaces))
}

/// Whether a window that does not seem open is really closed. For about half a second while it goes in
/// or out of full screen, a window is on no Space at all, and while macOS changes Space any window can
/// look closed for a moment. So look again before believing it, and longer with full screen involved.
func isClosed(isOpen: () -> Bool, isInvalid: () -> Bool, isFullScreen: () -> Bool, wait: () -> Void) -> Bool {
    for look in 0..<20 {
        if isOpen() { return false }
        if isInvalid() || look > 0 && !isFullScreen() { return true }
        wait()
    }
    return true
}

/// Each display shows a Space of its own.
private func showingSpaces(_ connection: Int32) -> Set<UInt64> {
    let displays = CGSCopyManagedDisplaySpaces(connection)?.takeRetainedValue() as? [[String: Any]] ?? []
    return Set(displays.compactMap { ($0["Current Space"] as? [String: Any])?["id64"] as? UInt64 })
}

/// Whether a display is showing a window in native full screen, where the menu bar hides.
func isShowingFullScreen(_ display: CGDirectDisplayID) -> Bool {
    guard let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue() else { return false }
    let name = CFUUIDCreateString(nil, uuid) as String
    let displays = CGSCopyManagedDisplaySpaces(CGSMainConnectionID())?.takeRetainedValue() as? [[String: Any]] ?? []
    // With "Displays have separate Spaces" off, there is one entry for all of them, called Main.
    let entry = displays.first { $0["Display Identifier"] as? String == name } ?? displays.first
    return (entry?["Current Space"] as? [String: Any])?["type"] as? Int == 4
}

private func isOnScreen(_ id: WindowID) -> Bool {
    var number = UnsafeRawPointer(bitPattern: UInt(id))
    guard let list = CFArrayCreate(nil, &number, 1, nil),
          let info = (CGWindowListCreateDescriptionFromArray(list) as? [[String: Any]])?.first else { return false }
    return info[kCGWindowIsOnscreen as String] as? Bool ?? false
}

/// Overlays such as a dictation pill sit above all normal windows on their own layer.
func isOverlay(_ id: WindowID) -> Bool {
    var number = UnsafeRawPointer(bitPattern: UInt(id))
    guard let list = CFArrayCreate(nil, &number, 1, nil),
          let info = (CGWindowListCreateDescriptionFromArray(list) as? [[String: Any]])?.first,
          let layer = info[kCGWindowLayer as String] as? Int else { return false }
    return layer != 0
}

private struct ProcessSerialNumber { var high: UInt32 = 0, low: UInt32 = 0 }
@_silgen_name("GetProcessForPID")
private func GetProcessForPID(_ pid: pid_t, _ number: UnsafeMutableRawPointer) -> OSStatus
private typealias SetFrontProcess = @convention(c) (UnsafeMutableRawPointer, UInt32, UInt32) -> Int32
private typealias PostEventRecord = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer) -> Int32

private let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
private let setFrontProcess = dlsym(skyLight, "_SLPSSetFrontProcessWithOptions").map { unsafeBitCast($0, to: SetFrontProcess.self) }
private let postEventRecord = dlsym(skyLight, "SLPSPostEventRecordTo").map { unsafeBitCast($0, to: PostEventRecord.self) }

/// Takes the keyboard away from every other app. macOS may ignore an app that merely asks for it.
func takeKeyboard() {
    var process = ProcessSerialNumber()
    if GetProcessForPID(getpid(), &process) == noErr, let setFrontProcess { _ = setFrontProcess(&process, 0, 0x200) }
    NSApp.activate()
}

/// Gives the keyboard to exactly this window, without changing which window covers which.
///
/// The public way activates an app and lets it pick one of its windows, which goes wrong when
/// the app has windows in several workspaces. This is the method yabai uses; it needs no SIP changes.
///
/// `previous` is the window of the same app that has the keyboard now, if there is one.
func giveKeyboard(to window: WindowID, of pid: pid_t, previous: WindowID? = nil) {
    var process = ProcessSerialNumber()
    guard GetProcessForPID(pid, &process) == noErr, let setFrontProcess, let postEventRecord else { return }

    func post(_ kind: UInt8, _ window: WindowID, _ extra: [Int: UInt8]) {
        var record = [UInt8](repeating: 0, count: 0xF8)
        record[0x04] = 0xF8
        record[0x08] = kind
        for (i, byte) in extra { record[i] = byte }
        withUnsafeBytes(of: window.littleEndian) { for (i, byte) in $0.enumerated() { record[0x3C + i] = byte } }
        _ = record.withUnsafeMutableBytes { postEventRecord(&process, $0.baseAddress!) }
    }

    if let previous {
        // An app already in front has to be told that one window lost the keyboard and another got it.
        post(0x0D, previous, [0x8A: 2])
        usleep(10_000)
        post(0x0D, window, [0x8A: 1])
    }
    _ = setFrontProcess(&process, window, 0x200) // marks it as requested by the user

    // Tell the app its window became key: a press and release record aimed outside its content.
    var aim: [Int: UInt8] = [0x3A: 0x10]
    for i in 0x20..<0x30 { aim[i] = 0xFF }
    post(1, window, aim)
    post(2, window, aim)
}

/// An app's real windows on any macOS Space, without overlays and tiny helpers.
func normalWindows(of pid: pid_t) -> [WindowID] {
    let list = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? []
    return list.compactMap { info in
        guard info[kCGWindowOwnerPID as String] as? pid_t == pid, info[kCGWindowLayer as String] as? Int == 0,
              info[kCGWindowAlpha as String] as? Double ?? 1 > 0,
              let bounds = info[kCGWindowBounds as String] as? [String: Double],
              bounds["Width"] ?? 0 >= 80, bounds["Height"] ?? 0 >= 60,
              let id = info[kCGWindowNumber as String] as? WindowID, isOpen(id) else { return nil }
        return id
    }
}

/// Windows on screen, front to back.
func windowOrder() -> [WindowID] {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    return list.compactMap { $0[kCGWindowNumber as String] as? WindowID }
}

/// Window to owning process, for every window the system knows about.
func allWindowOwners() -> [WindowID: pid_t] {
    let list = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? []
    return Dictionary(list.compactMap { info in
        guard let id = info[kCGWindowNumber as String] as? WindowID,
              let pid = info[kCGWindowOwnerPID as String] as? pid_t else { return nil }
        return (id, pid)
    }, uniquingKeysWith: { a, _ in a })
}

func after(_ seconds: Double, _ work: @escaping () -> Void) {
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
}

/// Differs each time the Mac starts.
func currentBoot() -> String? {
    var size = 0
    guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 0 else { return nil }
    var text = [CChar](repeating: 0, count: size)
    guard sysctlbyname("kern.bootsessionuuid", &text, &size, nil, 0) == 0 else { return nil }
    return String(cString: text)
}

enum Log {
    /// Set with --log <path>. Off otherwise.
    static var file: FileHandle?
    private static let start = Date()

    static func write(_ text: @autoclosure () -> String) {
        guard let file else { return }
        file.write(Data(String(format: "%9.3f  ", Date().timeIntervalSince(start)).utf8 + Data((text() + "\n").utf8)))
    }
}

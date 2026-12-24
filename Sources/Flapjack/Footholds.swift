import AppKit
import StackCore

/// macOS only leaves a full-screen window for another window. An empty workspace has none to go to, so
/// Flapjack keeps an invisible one of its own on the desktop of each display.
final class Footholds {
    private final class Foothold: NSWindow {
        override var canBecomeKey: Bool { true }
        override func keyDown(with event: NSEvent) {} // no beep
    }

    private var windows: [CGDirectDisplayID: Foothold] = [:]

    /// Call when the displays or what they show have changed. A new window lands on whatever its
    /// display is showing, so a display in full screen has to wait.
    func update(_ displays: [CGDirectDisplayID]) {
        for (id, window) in windows where !displays.contains(id) {
            window.orderOut(nil)
            windows[id] = nil
        }
        for screen in NSScreen.screens {
            guard let id = screen.displayID, displays.contains(id), windows[id] == nil, !isShowingFullScreen(id) else { continue }
            let corner = NSRect(x: screen.frame.minX, y: screen.frame.minY, width: 1, height: 1)
            let window = Foothold(contentRect: corner, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            window.hasShadow = false
            window.setAccessibilityElement(false)
            window.orderBack(nil)
            windows[id] = window
        }
    }

    /// Goes from full screen to the desktop, taking the keyboard along.
    func goToDesktop(of display: CGDirectDisplayID) {
        guard let window = windows[display] else { return takeKeyboard() }
        giveKeyboard(to: WindowID(window.windowNumber), of: getpid())
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
}

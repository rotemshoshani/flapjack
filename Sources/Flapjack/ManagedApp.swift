import AppKit
import ApplicationServices
import StackCore
import UniformTypeIdentifiers

enum WindowKind { case stack, float, ignore }

/// What a look at one window found.
struct WindowSnapshot {
    var id: WindowID
    var element: AXUIElement
    var kind: WindowKind
    var frame: CGRect
    var isMinimized: Bool
    var isFullScreen: Bool
}

/// One running app. Every Accessibility call to it happens on its own queue,
/// so an app that hangs cannot freeze the others or the hotkeys.
final class ManagedApp {
    let app: NSRunningApplication
    let pid: pid_t
    let element: AXUIElement
    let queue: DispatchQueue
    private var observer: AXObserver?
    private var watched: Set<WindowID> = [] // only used on queue
    private let onEvent: (ManagedApp, String, AXUIElement) -> Void

    var name: String { app.localizedName ?? app.bundleIdentifier ?? "pid \(pid)" }

    init(_ app: NSRunningApplication, onEvent: @escaping (ManagedApp, String, AXUIElement) -> Void) {
        self.app = app
        self.onEvent = onEvent
        pid = app.processIdentifier
        element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, 1)
        queue = DispatchQueue(label: "flapjack.app.\(pid)", qos: .userInteractive)
        queue.async { self.observe(attempt: 0) }
    }

    /// A freshly launched app may not answer yet, so keep trying for a while.
    private func observe(attempt: Int) {
        var created: AXObserver?
        let callback: AXObserverCallback = { _, element, name, context in
            let app = Unmanaged<ManagedApp>.fromOpaque(context!).takeUnretainedValue()
            app.onEvent(app, name as String, element)
        }
        guard AXObserverCreate(pid, callback, &created) == .success, let created else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        let first = AXObserverAddNotification(created, element, kAXWindowCreatedNotification as CFString, context)
        guard first == .success || first == .notificationAlreadyRegistered else {
            if attempt < 40, !app.isTerminated {
                queue.asyncAfter(deadline: .now() + 0.15) { self.observe(attempt: attempt + 1) }
            }
            return
        }
        for name in [
            kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification,
            kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
            kAXWindowMovedNotification, kAXWindowResizedNotification,
        ] {
            AXObserverAddNotification(created, element, name as CFString, context)
        }
        DispatchQueue.main.async {
            self.observer = created
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .commonModes)
            self.onEvent(self, kAXWindowCreatedNotification, self.element)
        }
    }

    func stop() {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observer = nil
    }

    /// Looks at all the app's windows, front to back. nil means the app did not answer.
    func scan(_ done: @escaping ([WindowSnapshot]?) -> Void) {
        queue.async {
            let windows: [AXUIElement]? = self.element.get(kAXWindowsAttribute)
            let found = windows?.compactMap(self.snapshot)
            DispatchQueue.main.async { done(found) }
        }
    }

    func focusedWindow(_ done: @escaping (WindowID?) -> Void) {
        queue.async {
            let id = self.focusedWindowNow()
            DispatchQueue.main.async { done(id) }
        }
    }

    /// Runs on `queue`.
    func focusedWindowNow() -> WindowID? { focusedElementNow()?.windowID }

    /// Runs on `queue`.
    func focusedElementNow() -> AXUIElement? {
        guard var window = element.element(kAXFocusedWindowAttribute) else { return nil }
        // While a save dialog or alert is attached to a window, count its window as focused.
        for _ in 0..<3 {
            guard window.get(kAXRoleAttribute) == kAXSheetRole, let parent = window.element(kAXParentAttribute) else { break }
            window = parent
        }
        return window
    }

    /// Chooses New Window in the app's own menu, which works without bringing the app forward.
    /// Runs on `queue`. False if the app has no such command.
    func pressNewWindow() -> Bool {
        func children(_ element: AXUIElement) -> [AXUIElement] { element.get(kAXChildrenAttribute) ?? [] }
        guard let bar = element.element(kAXMenuBarAttribute) else { return false }
        let entries = children(bar).dropFirst().flatMap(children).flatMap(children) // the first is the Apple menu
        for title in ["New Window", "New \(name) Window"] {
            if let entry = entries.first(where: { $0.get(kAXTitleAttribute) == title }) {
                return AXUIElementPerformAction(entry, kAXPressAction as CFString) == .success
            }
        }
        return false
    }

    /// Closes a window, or quits the app if it has no other. Either way the app may first ask
    /// about unsaved work. Runs on `queue`. False if the window has no close button.
    func close(_ window: AXUIElement) -> Bool {
        let isFinder = app.bundleIdentifier == "com.apple.finder" // quitting it would take the desktop away
        if !isFinder, !hasWindows(besides: window) { return app.terminate() }
        guard let button = window.element(kAXCloseButtonAttribute) else { return false }
        return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
    }

    private func hasWindows(besides window: AXUIElement) -> Bool {
        // If the app does not answer, assume there are more: closing one is the safer mistake.
        guard let id = window.windowID, let listed: [AXUIElement] = element.get(kAXWindowsAttribute) else { return true }
        if listed.contains(where: { $0.windowID != id && snapshot($0).map { $0.kind != .ignore } ?? false }) { return true }
        // Accessibility leaves out windows in native full screen, so ask the system as well.
        return normalWindows(of: pid).contains { $0 != id }
    }

    /// Whether a window is closed for good. Takes a moment, as long as it is not open. Runs on `queue`.
    func isClosed(_ id: WindowID, _ window: AXUIElement, wasFullScreen: Bool) -> Bool {
        Flapjack.isClosed(
            isOpen: { isOpen(id) }, isInvalid: { window.isInvalid },
            isFullScreen: { wasFullScreen || window.isFullScreen }, wait: { usleep(100_000) }
        )
    }

    private func snapshot(_ window: AXUIElement) -> WindowSnapshot? {
        guard let id = window.windowID, let frame = window.frame else { return nil }
        if !watched.contains(id), let observer {
            let context = Unmanaged.passUnretained(self).toOpaque()
            AXObserverAddNotification(observer, window, kAXUIElementDestroyedNotification as CFString, context)
            watched.insert(id)
        }
        return WindowSnapshot(
            id: id, element: window, kind: isHelper(id, frame) ? .ignore : visibleKind(of: window), frame: frame,
            isMinimized: window.get(kAXMinimizedAttribute) ?? false,
            isFullScreen: window.isFullScreen
        )
    }

    /// Overlays and tiny helper windows belong to their app, not to a workspace.
    private func isHelper(_ id: WindowID, _ frame: CGRect) -> Bool {
        frame.width < 80 || frame.height < 60 || isOverlay(id)
    }

    /// Settings windows float even when they can be resized.
    private func isSettings(_ window: AXUIElement) -> Bool {
        // SwiftUI names its settings window, whatever the language.
        let identifier: String? = window.get(kAXIdentifierAttribute)
        if identifier == "com_apple_SwiftUI_Settings_window" { return true }
        if window.isFullScreen || showsDocument(window) { return false }
        // Apps turn off the yellow button for settings and panels, hardly ever for a main window.
        let canMinimize = window.element(kAXMinimizeButtonAttribute).map { $0.get(kAXEnabledAttribute) ?? true }
        if canMinimize == false { return true }
        // In a browser the title is the web page's.
        return isSettingsTitle(window.get(kAXTitleAttribute) ?? "", app: name) && !isBrowser
    }

    /// Whether a window shows a file. Apps built on web pages report their own page here, which is not one.
    private func showsDocument(_ window: AXUIElement) -> Bool {
        guard let address: String = window.get(kAXDocumentAttribute), let url = URL(string: address) else { return false }
        return url.isFileURL && !url.path.contains(".app/")
    }

    /// Other apps also register for web links, so ask for both signs of a browser.
    private lazy var isBrowser: Bool = {
        let activities = app.bundleURL.flatMap(Bundle.init(url:))?.infoDictionary?["NSUserActivityTypes"] as? [String] ?? []
        guard activities.contains(NSUserActivityTypeBrowsingWeb) else { return false }
        let readers = NSWorkspace.shared.urlsForApplications(toOpen: UTType.html)
        return readers.contains { $0.standardizedFileURL == app.bundleURL?.standardizedFileURL }
    }()

    /// What `isSettings` goes by, for the log. Leaves the title out: it can be private.
    func describe(_ window: AXUIElement) -> String {
        let minimize = window.element(kAXMinimizeButtonAttribute).map { "\($0.get(kAXEnabledAttribute) ?? true)" } ?? "none"
        return "identifier \(window.get(kAXIdentifierAttribute) ?? "none"), minimize \(minimize), document \(showsDocument(window)), "
            + "settings title \(isSettingsTitle(window.get(kAXTitleAttribute) ?? "", app: name)), browser \(isBrowser)"
    }

    /// Some apps keep an invisible dialog around for their own use. It has no content at all.
    private func visibleKind(of window: AXUIElement) -> WindowKind {
        let kind = kind(of: window)
        if kind == .stack, isSettings(window) { return .float }
        guard kind == .float else { return kind }
        let content: [AXUIElement] = window.get(kAXChildrenAttribute) ?? []
        return content.isEmpty ? .ignore : .float
    }

    /// Dialogs, pickers, settings and anything of a fixed size float; real windows stack.
    private func kind(of window: AXUIElement) -> WindowKind {
        func isEnabled(_ button: String) -> Bool? {
            window.element(button).map { $0.get(kAXEnabledAttribute) ?? true }
        }
        let subrole: String? = window.get(kAXSubroleAttribute)
        let zoom = isEnabled(kAXZoomButtonAttribute) ?? isEnabled("AXFullScreenButton")
        switch subrole {
        case kAXStandardWindowSubrole:
            guard window.isSettable(kAXSizeAttribute) else { return .float }
            if let zoom { return zoom ? .stack : .float }
            // No green button. With a close button it is a panel; with no buttons at all
            // it is an app drawing its own title bar.
            return isEnabled(kAXCloseButtonAttribute) == nil ? .stack : .float
        case kAXDialogSubrole, kAXSystemDialogSubrole, kAXFloatingWindowSubrole, kAXSystemFloatingWindowSubrole:
            // Some cross-platform apps label their main window a dialog.
            return subrole == kAXDialogSubrole && zoom == true && window.isSettable(kAXSizeAttribute) ? .stack : .float
        default:
            return .ignore // tooltips, menus, drag images
        }
    }

    /// Moves and resizes a window, then reports where it really ended up.
    /// Runs on `queue`.
    func place(_ window: AXUIElement, at target: CGRect) -> CGRect? {
        // Some apps animate changes while this is on, which makes them land late and off target.
        let enhanced = "AXEnhancedUserInterface"
        let wasEnhanced = element.get(enhanced) == true
        if wasEnhanced { element.set(enhanced, kCFBooleanFalse) }
        defer { if wasEnhanced { element.set(enhanced, kCFBooleanTrue) } }

        // Size first so it fits where it is going, and again because macOS
        // limits the size to the screen at the old position.
        window.setSize(target.size)
        window.setPosition(target.origin)
        window.setSize(target.size)

        // Some apps apply a resize a moment later.
        var actual = window.frame
        for _ in 0..<4 where actual.map({ !$0.isClose(to: target) }) ?? false {
            usleep(50_000)
            actual = window.frame
        }
        return actual
    }
}

extension CGRect {
    func isClose(to other: CGRect, tolerance: Double = 2) -> Bool {
        abs(minX - other.minX) <= tolerance && abs(minY - other.minY) <= tolerance
            && abs(width - other.width) <= tolerance && abs(height - other.height) <= tolerance
    }
}

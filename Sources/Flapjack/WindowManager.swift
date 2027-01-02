import AppKit
import ApplicationServices
import os
import StackCore

/// Keeps real windows matching the WindowModel, and the model up to date with what the user does.
/// Main thread only; Accessibility calls are handed to each ManagedApp's queue.
final class WindowManager {
    private final class Window {
        let id: WindowID
        let element: AXUIElement
        let app: ManagedApp
        /// Where it goes when floating.
        var floatFrame: CGRect
        /// The display it was last placed on.
        var display: Int?
        var isDragged = false
        /// In native full screen it has a macOS Space to itself. It stays in its workspace, so that the
        /// number keys lead to it, but macOS decides its place until it comes back.
        var isFullScreen: Bool
        /// Being looked at to see whether it is closed.
        var isInDoubt = false
        var placement: Placement?
        /// Whether that placement was as a floating window.
        var placedFloating = false
        /// Where it ended up after the last placement, which may differ from what was asked.
        var settled: CGRect?
        /// Learned when the window refuses to get narrower.
        var minWidth: Double = 0
        var checkedFit = false
        /// Until then, a title that arrives late can still show this to be a settings window.
        var undecidedUntil = Date.distantPast
        var snapBacks: [Date] = []
        /// Lets a queued move be skipped when a newer one is already waiting.
        let latest = OSAllocatedUnfairLock(initialState: 0)

        init(_ found: WindowSnapshot, app: ManagedApp) {
            id = found.id
            element = found.element
            self.app = app
            floatFrame = found.frame
            isFullScreen = found.isFullScreen
        }
    }

    private struct Display: Equatable {
        var id: CGDirectDisplayID
        /// In the coordinates Accessibility uses, from the top left of the main display.
        var frame: CGRect
        /// Without the menu bar and the Dock.
        var area: CGRect
    }

    private enum Placement: Equatable { case hidden(HidingSpot), shown(CGRect) }
    private struct Parked { var workspace: Int; var floating: Bool; var floatFrame: CGRect? }
    enum FocusMode { case ifChanged, always, never }

    private(set) var model = WindowModel()
    private(set) var config = Config()
    var onChange: () -> Void = {}

    private var apps: [pid_t: ManagedApp] = [:]
    private var windows: [WindowID: Window] = [:]
    /// Minimized and hidden (Cmd-H) windows, with where to put them back.
    private var parked: [WindowID: Parked] = [:]

    /// The focus change we asked for and are waiting to see happen. Until then, reports of other
    /// windows are leftovers from before and must not drag the user back to another workspace.
    private var pendingFocus: (id: WindowID?, deadline: Date, retried: Bool)?
    private var lastFocus: WindowID?
    /// Set when we change the focus ourselves; floats are lifted once for each such change.
    private var shouldLiftFloats = false
    /// While floats are being lifted the focus hops around by our own doing.
    private var ignoreFocusUntil = Date.distantPast
    /// The last time an app coming forward took the user to another workspace.
    private var lastJump: (from: Int, app: pid_t, at: Date)?
    /// A new window asked for with a shortcut, and where it should open.
    private var expected: (bundleID: String, workspace: Int, until: Date)?
    /// True from a step until Cmd is let go. Floats wait for that, so they do not flicker on the way.
    private var isStepping = false
    /// A full-screen window that belongs to no workspace, such as a presentation, is in front.
    private var inOtherFullScreen = false
    private var isStarting = true
    private var ignoreDragsUntil = Date.distantPast
    private var movedWindows: Set<WindowID> = []
    /// The main one first, then from left to right.
    private var displays: [Display] = []
    private let footholds = Footholds()
    private var hidingSpot = HidingSpot(screen: .zero, side: .right)

    // MARK: Start and stop

    func start(config: Config) {
        self.config = config
        restoreState()
        model.displays.setHomes(config.homes)
        measureScreen()

        let center = NSWorkspace.shared.notificationCenter
        func on(_ name: Notification.Name, _ handle: @escaping (NSRunningApplication) -> Void) {
            center.addObserver(forName: name, object: nil, queue: .main) { note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                handle(app)
            }
        }
        on(NSWorkspace.didLaunchApplicationNotification) { [weak self] in self?.track($0) }
        on(NSWorkspace.didTerminateApplicationNotification) { [weak self] in self?.appQuit($0.processIdentifier) }
        on(NSWorkspace.didActivateApplicationNotification) { [weak self] app in
            self?.track(app)
            self?.checkFocus()
        }
        on(NSWorkspace.didHideApplicationNotification) { [weak self] in self?.appHidden($0.processIdentifier) }
        on(NSWorkspace.didUnhideApplicationNotification) { [weak self] app in
            self?.apps[app.processIdentifier].map { self?.scan($0) }
        }
        center.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            footholds.update(displays.map(\.id))
            for window in windows.values where window.isFullScreen { checkFullScreen(window) }
            checkFocus()
        }
        center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            after(1) { self?.screenChanged() }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in after(0.5) { self?.screenChanged() } }

        NSWorkspace.shared.runningApplications.forEach(track)
        after(1) { [weak self] in
            guard let self else { return }
            isStarting = false
            // Anything remembered from last time that never showed up is gone, unless it is on another
            // macOS Space, as in full screen. Apps only tell about those once you go there.
            for id in model.allWindows where windows[id] == nil {
                if let number = model.workspace(of: id), isOpen(id) {
                    parked[id] = Parked(workspace: number, floating: model.isFloating(id))
                }
                model.remove(id)
            }
            commit()
            checkFocus()
        }
    }

    /// Puts every window back on screen. Called on quit, so nothing is left in the corner.
    func restoreAllWindows() {
        let group = DispatchGroup()
        for window in windows.values {
            guard case .hidden = window.placement, !window.isFullScreen else { continue }
            let frame = model.isFloating(window.id) ? window.floatFrame : area(of: window)
            window.latest.withLock { $0 += 1 }
            window.app.queue.async(group: group) { _ = window.app.place(window.element, at: frame) }
        }
        _ = group.wait(timeout: .now() + 3)
    }

    // MARK: Hotkey actions

    /// Returns true when this went to the next window rather than changing workspace.
    @discardableResult
    func press(_ number: Int) -> Bool {
        let steps = number == model.current && !inOtherFullScreen
        if steps || number != model.current { model.press(number) }
        if steps { isStepping = true }
        lastJump = nil
        Log.write("press \(number) -> \(describe())")
        commit(focus: .always)
        return steps
    }

    /// Call when Cmd is let go after stepping through the stack.
    func endStepping() {
        isStepping = false
        liftFloatsSoon()
    }

    func moveFocused(to number: Int) {
        act { $0.move($1, to: number) }
    }

    func toggleFloat() {
        guard !isFocusFullScreen else { return NSSound.beep() }
        let area = area(of: model.current) // not inside, where the model is being changed
        act { model, id in
            let floating = !model.isFloating(id)
            self.windows[id]?.undecidedUntil = .distantPast
            if floating, let window = self.windows[id] {
                if !self.isUsable(window.floatFrame, in: area) || self.fills(window.floatFrame.size, area) {
                    window.floatFrame = self.centered(window.floatFrame.size, in: area)
                }
            }
            if !floating { self.windows[id]?.checkedFit = false }
            model.setFloating(id, floating)
        }
    }

    private func act(_ change: (inout WindowModel, WindowID) -> Void) {
        guard !inOtherFullScreen, let id = model.currentWorkspace.focus else { return NSSound.beep() }
        change(&model, id)
        Log.write("action on \(id) -> \(describe())")
        commit(focus: .always)
    }

    /// Opens a new window of an app in this workspace, starting the app if needed.
    func newWindow(of bundleID: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            Log.write("no app \(bundleID)")
            return NSSound.beep()
        }
        Log.write("new window of \(bundleID) in \(model.current)")
        expected = (bundleID.lowercased(), model.current, Date().addingTimeInterval(5))
        let open = { NSWorkspace.shared.openApplication(at: url, configuration: .init()) }
        guard let app = apps.values.first(where: { $0.app.bundleIdentifier?.lowercased() == bundleID.lowercased() }) else {
            return open()
        }
        app.queue.async {
            if !app.pressNewWindow() { DispatchQueue.main.async(execute: open) }
        }
    }

    /// Closes the window in use, and quits its app if that was the last one.
    func closeFocused() {
        func close(_ window: AXUIElement, _ app: ManagedApp) {
            app.queue.async {
                let done = app.close(window)
                Log.write("close in \(app.name): \(done)")
                if !done { DispatchQueue.main.async { NSSound.beep() } }
            }
        }
        // Right after a change the old window may still have the keyboard. Go by what is on screen.
        if let pending = pendingFocus {
            guard let window = pending.id.flatMap({ windows[$0] }) else { return NSSound.beep() }
            return close(window.element, window.app)
        }
        guard let front = NSWorkspace.shared.frontmostApplication, let app = apps[front.processIdentifier] else {
            return NSSound.beep()
        }
        app.queue.async {
            let window = app.focusedElementNow()
            let id = window?.windowID
            DispatchQueue.main.async { [weak self] in
                // Never close something in a workspace the user is not looking at.
                guard let self, let window, let id,
                      model.workspace(of: id).map({ $0 == self.model.current }) ?? true else { return NSSound.beep() }
                close(window, app)
            }
        }
    }

    /// On an app with a pair in the config this is the switch for the pair. Otherwise, an ordinary split.
    func toggleSplit() {
        guard !inOtherFullScreen, !isFocusFullScreen else { return NSSound.beep() }
        if model.currentWorkspace.split == nil, let id = model.currentWorkspace.focus, join(id) {
            return commit(focus: .always)
        }
        guard model.toggleSplit() else { return NSSound.beep() }
        if let split = model.currentWorkspace.split, [split.left, split.right].contains(where: { windows[$0]?.isFullScreen == true }) {
            // It would leave an empty half.
            model.toggleSplit()
            return NSSound.beep()
        }
        Log.write("split -> \(describe())")
        commit(focus: .always)
    }

    /// Pairs a window with one of the app that the config pairs it with, which comes to this window's
    /// workspace. Returns false if there is none, or if either is floating or in full screen.
    private func join(_ id: WindowID) -> Bool {
        guard let window = windows[id], let number = model.workspace(of: id),
              let pair = config.pairs.first(where: { $0.side(of: window.app.app.bundleIdentifier) != nil }),
              let side = pair.side(of: window.app.app.bundleIdentifier),
              let partner = stackedWindows(of: side == .left ? pair.right : pair.left).first,
              !window.isFullScreen, windows[partner]?.isFullScreen == false,
              model.pair(side == .left ? Split(left: id, right: partner) : Split(left: partner, right: id), in: number)
        else { return false }
        Log.write("paired \(id) with \(partner) -> \(describe())")
        return true
    }

    /// Joins a window that just arrived, unless its app already had one: only the first counts.
    private func joinArrival(_ id: WindowID) {
        guard let bundleID = windows[id]?.app.app.bundleIdentifier, stackedWindows(of: bundleID) == [id] else { return }
        _ = join(id)
    }

    /// The oldest first.
    private func stackedWindows(of bundleID: String) -> [WindowID] {
        windows.values.filter {
            $0.app.app.bundleIdentifier?.lowercased() == bundleID.lowercased()
                && model.workspace(of: $0.id) != nil && !model.isFloating($0.id)
        }.map(\.id).sorted()
    }

    /// Swaps what this display and the other one show.
    func trade() {
        guard !inOtherFullScreen, !isFocusFullScreen, model.trade() else { return NSSound.beep() }
        Log.write("trade -> \(describe())")
        commit(focus: .always)
    }

    func focusSide(_ side: Side) {
        model.focusSide(side)
        commit(focus: .always)
    }

    func nudgeDivider(_ side: Side) {
        model.nudgeDivider(by: side == .left ? -0.05 : 0.05)
        commit()
    }

    func go(to number: Int) {
        model.go(to: number)
        commit(focus: .always)
    }

    func focus(_ id: WindowID) {
        model.focus(id)
        commit(focus: .always)
    }

    func icon(of id: WindowID) -> NSImage? { windows[id]?.app.app.icon }
    func name(of id: WindowID) -> String { windows[id]?.app.name ?? "?" }

    // MARK: Config

    /// Rules apply to new windows, and straight away to open windows of apps whose rule changed.
    func reload(_ new: Config) {
        let old = config
        config = new
        model.displays.setHomes(new.homes)
        defer { Log.write("config applied -> \(describe())") }
        for (id, window) in windows {
            let app = window.app.app
            let before = old.rule(name: app.localizedName, bundleID: app.bundleIdentifier)
            let now = new.rule(name: app.localizedName, bundleID: app.bundleIdentifier)
            if now.float != before.float, let float = now.float { model.setFloating(id, float) }
            if now.workspace != before.workspace, let number = now.workspace { model.move(id, to: number) }
        }
        for pair in old.pairs where !new.pairs.contains(pair) { stackedWindows(of: pair.left).forEach { model.unpair($0) } }
        for pair in new.pairs where !old.pairs.contains(pair) { _ = stackedWindows(of: pair.left).first.map(join) }
        commit()
    }

    // MARK: Following apps and windows

    private func track(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard apps[pid] == nil, app.activationPolicy == .regular, !app.isTerminated,
              pid != ProcessInfo.processInfo.processIdentifier else { return }
        apps[pid] = ManagedApp(app) { [weak self] app, event, element in self?.handle(event, from: app, element) }
    }

    private func appQuit(_ pid: pid_t) {
        guard let app = apps.removeValue(forKey: pid) else { return }
        app.stop()
        for window in windows.values where window.app === app { forget(window.id) }
        commit()
        // Keep it alive a little longer: an event may still be on its way to it.
        after(5) { _ = app }
    }

    private func appHidden(_ pid: pid_t) {
        for window in windows.values where window.app.pid == pid { park(window.id) }
        commit()
    }

    private func forget(_ id: WindowID) {
        model.remove(id)
        windows[id] = nil
        parked[id] = nil
    }

    /// Takes a window out of its workspace but remembers where it belongs.
    private func park(_ id: WindowID) {
        guard let number = model.workspace(of: id), let window = windows[id] else { return }
        parked[id] = Parked(workspace: number, floating: model.isFloating(id), floatFrame: window.floatFrame)
        model.remove(id)
        windows[id] = nil
    }

    private func handle(_ event: String, from app: ManagedApp, _ element: AXUIElement) {
        switch event {
        case kAXUIElementDestroyedNotification:
            if let window = windows.values.first(where: { CFEqual($0.element, element) }) {
                Log.write("closed \(window.id) \(app.name)")
                forget(window.id)
                commit()
            }
        case kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification:
            checkFocus()
        case kAXWindowMovedNotification, kAXWindowResizedNotification:
            if let window = windows.values.first(where: { CFEqual($0.element, element) }) {
                windowMoved(window.id)
            } else {
                scan(app)
            }
        default:
            scan(app)
            // A new window can change its mind about what it is just after opening.
            if event == kAXWindowCreatedNotification {
                after(0.3) { [weak self] in self?.scan(app) }
                after(1.2) { [weak self] in self?.scan(app) }
            }
        }
    }

    private func scan(_ app: ManagedApp) {
        app.scan { [weak self] found in
            guard let self, let found, apps[app.pid] === app else { return }
            update(app, found)
        }
    }

    private func update(_ app: ManagedApp, _ found: [WindowSnapshot]) {
        let before = model
        let seen = Set(found.map(\.id))
        for window in windows.values where window.app === app && !seen.contains(window.id) {
            // Windows on another macOS Space are not listed either, so check before dropping one.
            if !isOpen(window.id) { forgetIfClosed(window) }
        }
        let isFront = NSWorkspace.shared.frontmostApplication?.processIdentifier == app.pid
        for item in found where item.kind != .ignore {
            if item.isMinimized || app.app.isHidden {
                park(item.id)
            } else if windows[item.id] == nil {
                adopt(item, app, isFront: isFront)
            } else if item.kind == .float, !item.isFullScreen, let window = windows[item.id], window.undecidedUntil > Date() {
                window.undecidedUntil = .distantPast
                window.checkedFit = true
                model.setFloating(item.id, true)
            }
            if let window = windows[item.id], window.isFullScreen != item.isFullScreen { checkFullScreen(window) }
        }
        if model != before {
            Log.write("\(app.name) changed -> \(describe())")
            commit()
            if isFront { checkFocus() }
        }
    }

    private func forgetIfClosed(_ window: Window) {
        guard !window.isInDoubt else { return }
        window.isInDoubt = true
        let app = window.app, wasFullScreen = window.isFullScreen
        app.queue.async {
            let isClosed = app.isClosed(window.id, window.element, wasFullScreen: wasFullScreen)
            DispatchQueue.main.async { [weak self] in
                window.isInDoubt = false
                guard let self, isClosed, windows[window.id] === window else { return }
                forget(window.id)
                Log.write("\(window.id) \(app.name) is closed -> \(describe())")
                commit()
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.pid { checkFocus() }
            }
        }
    }

    /// Notices a window going in or out of native full screen.
    private func checkFullScreen(_ window: Window) {
        window.app.queue.async {
            let isFullScreen = window.element.isFullScreen, isSomewhere = isOpen(window.id)
            DispatchQueue.main.async { [weak self] in
                guard let self, windows[window.id] === window, window.isFullScreen != isFullScreen else { return }
                if !isFullScreen, !isSomewhere {
                    // Still on its way out, or closed. This waits to find out which, and then looks again.
                    forgetIfClosed(window)
                    return checkFullScreen(window)
                }
                window.isFullScreen = isFullScreen
                Log.write("\(window.id) \(window.app.name) \(isFullScreen ? "went" : "left") full screen")
                guard !isFullScreen else { return }
                window.placement = nil
                commit()
            }
        }
    }

    private var isFocusFullScreen: Bool { model.currentWorkspace.focus.flatMap { windows[$0] }?.isFullScreen ?? false }

    private func adopt(_ item: WindowSnapshot, _ app: ManagedApp, isFront: Bool) {
        let window = Window(item, app: app)
        windows[item.id] = window
        if Log.file != nil { app.queue.async { Log.write("\(item.id) \(app.name): \(item.kind), \(app.describe(item.element))") } }
        if !displays.contains(where: { isUsable(window.floatFrame, in: $0.area) }) {
            window.floatFrame = centered(window.floatFrame.size, in: mainArea)
        }
        if model.workspace(of: item.id) != nil { return } // remembered from last time

        let rule = config.rule(name: app.app.localizedName, bundleID: app.app.bundleIdentifier)
        let home = parked.removeValue(forKey: item.id)
        // Opening a new window of an app first brings its old ones forward, wherever they are.
        // The new window belongs where the user was when they asked for it.
        var wanted: Int?
        if home == nil, let expected, expected.until > Date(), expected.bundleID == app.app.bundleIdentifier?.lowercased() {
            wanted = rule.workspace ?? expected.workspace
            self.expected = nil
            // Undo the app taking the user elsewhere, but not the user going elsewhere.
            if lastJump?.app == app.pid, model.current != expected.workspace { model.go(to: expected.workspace) }
            lastJump = nil
        } else if isFront, home == nil, rule.workspace == nil, item.kind == .stack,
           let jump = lastJump, jump.app == app.pid, jump.at.timeIntervalSinceNow > -0.7 {
            Log.write("new window, back to \(jump.from)")
            model.go(to: jump.from)
            lastJump = nil
        }
        let number = home?.workspace ?? wanted ?? rule.workspace ?? model.current
        let onTop = isFront || wanted != nil
        let floating = home?.floating ?? rule.float.map { $0 } ?? (item.kind == .float && !item.isFullScreen)
        if rule.float != nil || home != nil { window.checkedFit = true }
        if rule.float == nil, home == nil, !floating { window.undecidedUntil = Date().addingTimeInterval(2) }
        if wanted != nil, floating { window.floatFrame = centered(window.floatFrame.size, in: area(of: number)) }
        // Only main windows get the size from the config, not dialogs. A new tab counts as a new window
        // but opens exactly where the last one was, so it stays there.
        let isTab = windows.values.contains { $0 !== window && $0.app === app && $0.floatFrame.isClose(to: item.frame) }
        if home == nil, floating, item.kind == .stack, !isStarting, !isTab, rule.width != nil || rule.height != nil {
            window.floatFrame = Layout.centered(item.frame.size, width: rule.width, height: rule.height, in: area(of: number))
        }
        if let home {
            // Coming back from hidden or minimized. Several may return at once, to several
            // workspaces; the one that gets the focus then comes to the top and takes you along.
            if let frame = home.floatFrame { window.floatFrame = frame }
            model.add(item.id, to: number, floating: floating, at: .bottom)
            joinArrival(item.id)
            return
        }
        model.add(item.id, to: number, floating: floating, at: isStarting ? .bottom : onTop ? .top : .behind)
        joinArrival(item.id)
        // Opening an app that lives elsewhere takes you there.
        if !isStarting, number != model.current, wanted == nil ? isFront : rule.workspace != nil { model.go(to: number) }
    }

    // MARK: Following the focus

    /// Not every app says so when a window closes, above all one it keeps to show again later. Left in
    /// its workspace, that window would open there next time, wherever the user is by then.
    private func lookForClosedWindows() {
        let shown = Set(windowOrder())
        let suspects = windows.values.filter { !shown.contains($0.id) && !isOpen($0.id) }
        for app in Set(suspects.map(\.app.pid)).compactMap({ apps[$0] }) { scan(app) }
    }

    private func checkFocus() {
        lookForClosedWindows()
        guard let front = NSWorkspace.shared.frontmostApplication else { return }
        guard let app = apps[front.processIdentifier] else {
            if front.processIdentifier == ProcessInfo.processInfo.processIdentifier, pendingFocus?.id == nil {
                pendingFocus = nil
            }
            return
        }
        app.focusedWindow { [weak self] id in
            // Skip answers that are already out of date.
            guard let self, NSWorkspace.shared.frontmostApplication?.processIdentifier == app.pid else { return }
            focusReported(id, app)
        }
    }

    private func focusReported(_ id: WindowID?, _ app: ManagedApp) {
        if Date() < ignoreFocusUntil { return }
        if let pending = pendingFocus {
            if pending.id == id {
                pendingFocus = nil
                inOtherFullScreen = false
                liftFloatsSoon()
                return
            }
            if Date() < pending.deadline { return }
            pendingFocus = nil
            if let wanted = pending.id, let window = windows[wanted], wanted == model.currentWorkspace.focus {
                if !pending.retried {
                    Log.write("focus did not reach \(wanted), trying again")
                    return requestFocus(wanted, retried: true)
                }
                // The app insists on its other window. That is not the user going there.
                if window.app === app, id.flatMap(model.workspace) != model.current { return }
            }
        }
        guard let id else { return }
        guard windows[id] != nil, let number = model.workspace(of: id) else {
            app.scan { [weak self] found in
                guard let self, let found, apps[app.pid] === app else { return }
                update(app, found)
                inOtherFullScreen = windows[id] == nil && found.contains { $0.id == id && $0.isFullScreen }
            }
            return
        }
        inOtherFullScreen = false
        if id == model.currentWorkspace.focus { lastFocus = id; return }
        if number == model.current { return follow(id) }

        // Focus landed in another workspace. If the user went there, follow. But when a window closes,
        // quits or hides, macOS picks some other window by itself; that must not pull the user away.
        guard let previous = model.currentWorkspace.focus, let window = windows[previous] else { return follow(id) }
        let wasFullScreen = window.isFullScreen
        window.app.queue.async {
            let minimized: Bool = window.element.get(kAXMinimizedAttribute) ?? false
            // A hidden or minimized window does not count as open either, so do not wait for those.
            let isAway = minimized || window.app.app.isHidden || window.app.app.isTerminated
            let isClosed = !isAway && window.app.isClosed(previous, window.element, wasFullScreen: wasFullScreen)
            DispatchQueue.main.async { [weak self] in
                guard let self, pendingFocus == nil, windows[previous] === window else { return }
                if window.app.app.isHidden || minimized {
                    park(previous)
                } else if window.app.app.isTerminated || isClosed {
                    forget(previous)
                } else {
                    return follow(id)
                }
                Log.write("stayed in \(model.current) after \(previous) went away")
                commit(focus: .always)
            }
        }
    }

    private func follow(_ id: WindowID) {
        let before = model.current
        model.focus(id)
        if model.current != before, let pid = windows[id]?.app.pid { lastJump = (before, pid, Date()) }
        lastFocus = id
        Log.write("followed focus to \(id) -> \(describe())")
        commit(focus: .never)
    }

    private func requestFocus(_ id: WindowID?, retried: Bool = false) {
        pendingFocus = (id, Date().addingTimeInterval(0.5), retried)
        lastFocus = id
        shouldLiftFloats = true
        ignoreFocusUntil = .distantPast
        if let id, let window = windows[id] {
            window.app.queue.async {
                giveKeyboard(to: id, of: window.app.pid)
                AXUIElementPerformAction(window.element, kAXRaiseAction as CFString)
            }
        } else {
            // Empty workspace: take the keyboard ourselves, so typing does not go to a window you cannot see.
            let index = model.displays.display(of: model.current) - 1
            if displays.indices.contains(index), isShowingFullScreen(displays[index].id) {
                footholds.goToDesktop(of: displays[index].id)
            } else {
                takeKeyboard()
            }
        }
        after(0.1) { [weak self] in self?.checkFocus() }
        after(0.55) { [weak self] in self?.checkFocus() }
    }

    /// Floating windows stay above the stack. macOS only lets the app in front lift its windows, so
    /// each buried one comes to the front for a moment and then the stack gets the keyboard back.
    /// Only after our own focus changes: after a click this would close menus the click had opened.
    private func liftFloatsSoon() {
        guard shouldLiftFloats, pendingFocus == nil, !isStepping else { return }
        shouldLiftFloats = false
        let focus = model.currentWorkspace.focus
        // The app reports its focus a moment before the window is really on top.
        after(0.06) { [weak self] in
            guard let self, pendingFocus == nil, model.currentWorkspace.focus == focus else { return }
            liftFloats()
        }
    }

    private func liftFloats(isRecheck: Bool = false) {
        let workspace = model.currentWorkspace
        guard let focus = workspace.focus, let target = windows[focus], workspace.stack.contains(focus) else { return }
        let order = windowOrder()
        guard let depth = order.firstIndex(of: focus) else { return }
        let buried = workspace.floating.reversed().filter { order.firstIndex(of: $0).map { $0 > depth } ?? false }
            .compactMap { windows[$0] }
        guard !buried.isEmpty else { return }
        Log.write("lifting floats \(buried.map(\.id)) above \(focus)")
        ignoreFocusUntil = Date().addingTimeInterval(0.35)
        target.app.queue.async {
            for window in buried {
                giveKeyboard(to: window.id, of: window.app.pid)
                AXUIElementPerformAction(window.element, kAXRaiseAction as CFString)
            }
            let last = buried.last.flatMap { $0.app === target.app ? $0.id : nil }
            giveKeyboard(to: focus, of: target.app.pid, previous: last)
            // When the float belongs to the same app, it sometimes holds on to the keyboard.
            // Typing must never go to the wrong window, so check at once and insist.
            guard last != nil else { return }
            for attempt in 1...8 {
                usleep(20_000)
                guard let actual = target.app.focusedWindowNow(), actual != focus,
                      buried.contains(where: { $0.id == actual }) else { continue }
                Log.write("keyboard stayed on \(actual), handing it back to \(focus) (\(attempt))")
                giveKeyboard(to: focus, of: target.app.pid, previous: actual)
            }
        }
        after(0.4) { [weak self] in
            guard let self else { return }
            checkFocus()
            // During very fast switching an app can raise itself late, so look once more.
            if !isRecheck, pendingFocus == nil, !isStepping, model.currentWorkspace.focus == focus,
               NSEvent.pressedMouseButtons == 0 {
                liftFloats(isRecheck: true)
            }
        }
    }

    // MARK: Putting windows in place

    /// Makes the screen match the model.
    func commit(focus: FocusMode = .ifChanged) {
        guard !isStarting else { return }
        let shown = model.shown
        for number in shown { layOut(number) }
        for (number, other) in model.workspaces where !shown.contains(number) {
            for id in other.stack + other.floating { hide(id) }
        }

        let target = model.currentWorkspace.focus
        if focus == .always || (focus == .ifChanged && target != lastFocus && !inOtherFullScreen) {
            requestFocus(target)
        }
        onChange()
        saveState()
    }

    private func layOut(_ number: Int) {
        let workspace = model[number], area = area(of: number), display = model.displays.display(of: number)

        // A pair keeps its halves while it is behind another window, so nothing resizes on the way past.
        var halves: [WindowID: CGRect] = [:]
        if let split = workspace.split ?? workspace.pair, let left = windows[split.left], let right = windows[split.right] {
            let frames = Layout.halves(of: area, ratio: workspace.ratio, minLeft: left.minWidth, minRight: right.minWidth)
            halves = [split.left: frames.left, split.right: frames.right]
        }
        if let split = workspace.split, !halves.isEmpty {
            for id in [split.left, split.right] { windows[id].map { place($0, .shown(halves[id]!)) } }
            for id in workspace.waiting { hide(id) }
        } else {
            let covering = number == model.current ? [] : windowsCoveringTop(of: workspace)
            for id in workspace.stack {
                if covering.contains(id) { hide(id) } else { windows[id].map { place($0, .shown(halves[id] ?? area)) } }
            }
        }
        for id in workspace.floating {
            guard let window = windows[id] else { continue }
            if window.display != display {
                if !isUsable(window.floatFrame, in: area) {
                    window.floatFrame = centered(window.floatFrame.size, in: area)
                    window.placement = nil
                }
            } else if window.placedFloating, case .shown = window.placement {
                continue // Leave a floating window where the user put it; only bring it back from hiding.
            }
            place(window, .shown(window.floatFrame))
        }
        for id in workspace.stack + workspace.floating { windows[id]?.display = display }
    }

    /// Going to a workspace brings its top window to the front. On a display that is only being
    /// looked at nothing does, so windows that are in front of the top one have to hide.
    private func windowsCoveringTop(of workspace: Workspace) -> Set<WindowID> {
        guard workspace.stack.count > 1, let top = workspace.stack.first else { return [] }
        return Set(windowOrder().prefix { $0 != top }).intersection(workspace.stack)
    }

    private func hide(_ id: WindowID) {
        windows[id].map { place($0, .hidden(hidingSpot)) }
    }

    private func place(_ window: Window, _ placement: Placement) {
        guard !window.isFullScreen else { return }
        let floating = model.isFloating(window.id)
        guard window.placement != placement || window.placedFloating != floating else { return }
        let wasShownFloating = window.placedFloating && { if case .shown = window.placement { true } else { false } }()
        window.placement = placement
        window.placedFloating = floating
        window.settled = nil
        let ticket = window.latest.withLock { $0 += 1; return $0 }
        let isLatest = { window.latest.withLock { $0 } == ticket }

        window.app.queue.async {
            guard isLatest() else { return }
            if window.element.isFullScreen { return DispatchQueue.main.async { [weak self] in self?.checkFullScreen(window) } }
            switch placement {
            case .hidden(let spot):
                let frame = window.element.frame
                window.element.setPosition(spot.origin(width: Double(frame?.width ?? spot.screen.width)))
                DispatchQueue.main.async {
                    if wasShownFloating, let frame { window.floatFrame = frame }
                }
            case .shown(let target):
                let actual = window.app.place(window.element, at: target)
                DispatchQueue.main.async { [weak self] in
                    guard isLatest(), let actual else { return }
                    self?.settled(window, target: target, actual: actual)
                }
            }
        }
    }

    private func settled(_ window: Window, target: CGRect, actual: CGRect) {
        window.settled = actual
        guard !model.isFloating(window.id) else { return }

        if !window.checkedFit {
            window.checkedFit = true
            // It will not grow to fill the screen: a fixed-size window that did not say so.
            if actual.width < target.width * 0.75 || actual.height < target.height * 0.75 {
                Log.write("\(window.id) \(window.app.name) will not resize, floating it")
                let area = area(of: window)
                if !isUsable(window.floatFrame, in: area) { window.floatFrame = centered(actual.size, in: area) }
                model.setFloating(window.id, true)
                return commit()
            }
        }
        if actual.width > target.width + 2, actual.width > window.minWidth {
            Log.write("\(window.id) \(window.app.name) is at least \(actual.width) wide")
            window.minWidth = actual.width
            commit(focus: .never)
        }
    }

    /// The user dragged or resized something. Floating windows keep it; stacked ones go back.
    private func windowMoved(_ id: WindowID) {
        // macOS moves windows too, above all when displays come and go. Only a held button is the user.
        if NSEvent.pressedMouseButtons != 0, Date() > ignoreDragsUntil { windows[id]?.isDragged = true }
        guard movedWindows.insert(id).inserted else { return }
        after(0.3) { [weak self] in
            guard let self else { return }
            movedWindows.remove(id)
            guard let window = windows[id] else { return }
            if NSEvent.pressedMouseButtons != 0 { return windowMoved(id) }
            checkFullScreen(window)
            guard !window.isFullScreen, let placement = window.placement else { return }
            if case .hidden = placement { return hiddenWindowMoved(window, placement) }
            window.app.queue.async {
                let frame = window.element.frame
                DispatchQueue.main.async { self.windowLanded(window, frame) }
            }
        }
    }

    /// macOS pulls a hidden window into view when it opens a dialog. If it has the focus we go
    /// to its workspace; otherwise it goes back to hiding until the user gets there.
    private func hiddenWindowMoved(_ window: Window, _ placement: Placement) {
        checkFocus()
        after(0.3) { [weak self] in
            guard let self, windows[window.id] === window, window.placement == placement else { return }
            window.app.queue.async {
                guard let frame = window.element.frame else { return }
                DispatchQueue.main.async {
                    guard window.placement == placement, self.hidingSpot.isOut(frame), self.maySnapBack(window) else { return }
                    Log.write("\(window.id) came out of hiding, putting it back")
                    window.placement = nil
                    self.place(window, placement)
                }
            }
        }
    }

    /// False for an app that keeps fighting back.
    private func maySnapBack(_ window: Window) -> Bool {
        window.snapBacks = window.snapBacks.filter { $0.timeIntervalSinceNow > -5 } + [Date()]
        return window.snapBacks.count <= 3
    }

    private func windowLanded(_ window: Window, _ frame: CGRect?) {
        let wasDragged = window.isDragged
        window.isDragged = false
        guard windows[window.id] === window, !window.isFullScreen, let frame, case .shown = window.placement else { return }
        if wasDragged, drop(window, at: frame) { return }
        if model.isFloating(window.id) {
            window.floatFrame = frame
            return
        }
        guard let settled = window.settled, !frame.isClose(to: settled) else { return }
        guard maySnapBack(window) else { return }
        let placement = window.placement!
        window.placement = nil
        place(window, placement)
    }

    /// A window dragged to another display joins the workspace showing there.
    private func drop(_ window: Window, at frame: CGRect) -> Bool {
        func overlap(_ display: Display) -> Double {
            let shared = display.frame.intersection(frame)
            return shared.isNull ? 0 : shared.width * shared.height
        }
        guard let index = displays.indices.max(by: { overlap(displays[$0]) < overlap(displays[$1]) }),
              let from = model.workspace(of: window.id), index + 1 != model.displays.display(of: from),
              let to = model.shown(on: index + 1) else { return false }
        window.floatFrame = frame
        window.display = index + 1
        model.move(window.id, to: to)
        model.focus(window.id)
        Log.write("dropped \(window.id) on display \(index + 1) -> \(describe())")
        commit(focus: .always)
        return true
    }

    // MARK: Displays

    private func screenChanged() {
        measureScreen()
        ignoreDragsUntil = Date().addingTimeInterval(3)
        for window in windows.values {
            window.placement = nil
            window.display = nil
        }
        Log.write("displays are now \(displays.map(\.area)) -> \(describe())")
        commit(focus: .never)
    }

    private var mainArea: CGRect { displays.first?.area ?? .zero }

    private func area(of workspace: Int) -> CGRect {
        let index = model.displays.display(of: workspace) - 1
        return displays.indices.contains(index) ? displays[index].area : mainArea
    }

    private func area(of window: Window) -> CGRect { model.workspace(of: window.id).map(area) ?? mainArea }

    /// Accessibility counts from the top left; AppKit from the bottom left.
    private func measureScreen() {
        let screens = NSScreen.screens
        guard let main = screens.first else { return }
        func flipped(_ frame: CGRect) -> CGRect {
            CGRect(x: frame.minX, y: main.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
        }
        let others = screens.dropFirst().sorted { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }
        let new = ([main] + others).map { screen in
            Display(id: screen.displayID ?? 0, frame: flipped(screen.frame), area: flipped(screen.visibleFrame))
        }
        if new.map(\.id) != displays.map(\.id) { model.displays.connect(count: new.count) }
        displays = new
        footholds.update(new.map(\.id))
        hidingSpot = Layout.hidingSpot(on: new[0].frame, others: new.dropFirst().map(\.frame))
    }

    private func isUsable(_ frame: CGRect, in area: CGRect) -> Bool {
        let shown = frame.intersection(area)
        return !shown.isNull && shown.width >= min(frame.width, 100) && shown.height >= min(frame.height, 60)
            && frame.minY >= area.minY - 1
    }

    private func fills(_ size: CGSize, _ area: CGRect) -> Bool {
        size.width > area.width * 0.9 && size.height > area.height * 0.9
    }

    private func centered(_ size: CGSize, in area: CGRect) -> CGRect {
        // A window that filled the screen gets smaller, so you can see that it floats.
        let scale = fills(size, area) ? 0.7 : 1
        let width = min(size.width, area.width) * scale, height = min(size.height, area.height) * scale
        return CGRect(x: (area.midX - width / 2).rounded(), y: (area.midY - height / 2).rounded(), width: width.rounded(), height: height.rounded())
    }

    // MARK: Remembering across restarts

    private struct SavedState: Codable {
        /// Which start of the Mac this is from. Window and process numbers begin again after a restart.
        var boot: String? = currentBoot()
        var model: WindowModel
        var owners: [WindowID: pid_t]
    }

    private static let stateFile = URL.applicationSupportDirectory.appending(path: "Flapjack/state.json")

    private func saveState() {
        let state = SavedState(model: model, owners: windows.mapValues { $0.app.pid })
        try? FileManager.default.createDirectory(at: Self.stateFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(state).write(to: Self.stateFile, options: .atomic)
    }

    /// Window numbers are only good while the window lives, so keep just those with the same owner.
    private func restoreState() {
        guard let data = try? Data(contentsOf: Self.stateFile),
              var state = try? JSONDecoder().decode(SavedState.self, from: data),
              state.boot == currentBoot() else { return }
        let owners = allWindowOwners()
        for id in state.model.allWindows where owners[id] == nil || owners[id] != state.owners[id] {
            state.model.remove(id)
        }
        model = state.model
    }

    private func describe() -> String {
        let spaces = model.workspaces.sorted { $0.key < $1.key }.filter { !$0.value.isEmpty }.map { number, w in
            "\(number):\(w.stack)" + (w.split.map { " split \($0.left)|\($0.right)" } ?? "")
                + (w.floating.isEmpty ? "" : " float \(w.floating)")
        }
        return "on \(model.current) showing \(model.shown) focus \(model.currentWorkspace.focus.map(String.init) ?? "-") {\(spaces.joined(separator: "; "))}"
    }
}

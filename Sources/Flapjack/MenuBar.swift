import AppKit
import ServiceManagement
import StackCore

/// The menu bar indicator: workspace numbers, with the apps of the current one beside its number.
final class MenuBar: NSObject, NSMenuDelegate {
    var onNumber: (Int) -> Void = { _ in }
    var onIcon: (WindowID) -> Void = { _ in }
    var onOpenConfig: () -> Void = {}
    /// Shown instead of the workspaces while Flapjack cannot run.
    var notice: (short: String, long: String)? { didSet { refresh() } }
    var configProblem: String? { didSet { refresh() } }
    var hotkeyFailures: [String] = []
    var onNotice: () -> Void = {}

    private static let maxIcons = 7
    private let item: NSStatusItem = {
        // macOS gives out room from right to left and hides what is left over. Start near the system's own
        // icons, so that others are hidden first. This is only a default: dragging the item still counts.
        UserDefaults.standard.register(defaults: ["NSStatusItem Preferred Position Flapjack": 200])
        return NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    }()
    let view = IndicatorView()

    override init() {
        super.init()
        item.autosaveName = "Flapjack"
        item.button?.addSubview(view)
        view.onClick = { [weak self] part in
            switch part {
            case .number(let number, _): self?.onNumber(number)
            case .icon(let id, _, _): self?.onIcon(id)
            case .text: self?.onNotice()
            case .more: break
            }
        }
        view.onMenu = { [weak self] in self?.showMenu() }
        followRoom()
    }

    private var model = WindowModel()
    private var icon: (WindowID) -> NSImage? = { _ in nil }
    private var name: (WindowID) -> String = { _ in "" }

    func show(_ model: WindowModel, icon: @escaping (WindowID) -> NSImage?, name: @escaping (WindowID) -> String) {
        self.model = model
        self.icon = icon
        self.name = name
        refresh()
    }

    private func refresh() {
        var parts: [IndicatorView.Part] = []
        var spoken: [String] = []
        if let notice {
            parts = [.text(notice.short)]
            spoken = [notice.short]
        } else {
            parts = row(fitting: limit)
            for number in WindowModel.workspaceNumbers where isListed(number) {
                spoken.append("\(number)")
                guard number == model.current else { continue }
                let shown = model[number].visible, waiting = model[number].waiting
                spoken.append("showing \(shown.map(name).joined(separator: " and ")); waiting \(waiting.map(name).joined(separator: ", "))")
            }
        }
        view.parts = parts
        let height = NSStatusBar.system.thickness
        item.length = view.width
        view.frame = NSRect(x: 0, y: ((item.button?.bounds.height ?? height) - height) / 2, width: view.width, height: height)
        view.needsDisplay = true
        item.button?.setAccessibilityLabel("Flapjack workspaces: " + spoken.joined(separator: ", "))
    }

    // MARK: Fitting in

    /// How wide the item may be. macOS hides an item that does not fit beside the notch or the app's
    /// menus, and a wide one goes first, so this one gets narrower instead.
    var limit = Double.infinity { didSet { if limit != oldValue { refresh() } } }
    /// It was hidden even at the width that should have fitted. Stay small until something changes.
    private var staysSmall = false
    private var grewAt = Date.distantPast
    private var isCheckingRoom = false

    /// The widest row that fits: first fewer icons, then no other workspaces, then just the number.
    private func row(fitting limit: Double) -> [IndicatorView.Part] {
        let shown = max(1, model.currentWorkspace.visible.count)
        let choices = (max(3, shown)...Self.maxIcons).reversed().map { (icons: $0, others: true) }
            + (shown...Self.maxIcons).reversed().map { (icons: $0, others: false) }
        for choice in choices {
            let parts = row(maxIcons: choice.icons, others: choice.others)
            if IndicatorView.width(of: parts) <= limit { return parts }
        }
        return row(maxIcons: 0, others: false)
    }

    /// Empty workspaces are left out, unless you are looking at them.
    private func isListed(_ number: Int) -> Bool { !model[number].isEmpty || model.shown.contains(number) }

    private func row(maxIcons: Int, others: Bool) -> [IndicatorView.Part] {
        var parts: [IndicatorView.Part] = configProblem == nil ? [] : [.text("⚠︎")]
        for number in WindowModel.workspaceNumbers where number == model.current || (others && isListed(number)) {
            parts.append(.number(number, number == model.current ? .current : model.shown.contains(number) ? .showing : .hidden))
            guard number == model.current, maxIcons > 0 else { continue }
            let workspace = model[number]
            let shown = workspace.visible
            // Stacked, the icons keep their places and only the highlight moves.
            // Split, the two halves come first, as they are on screen. A pair sits together in the row anyway.
            let row = workspace.split == nil || workspace.isShowingPair ? workspace.row : shown + workspace.waiting
            let last = row.lastIndex(where: shown.contains) ?? 0
            let icons = row.dropFirst(max(0, last + 1 - maxIcons)).prefix(maxIcons)
            parts += icons.map { .icon($0, icon($0), lit: shown.contains($0)) }
            if row.count > icons.count { parts.append(.more(row.count - icons.count)) }
        }
        return parts
    }

    private func followRoom() {
        for name in [NSWindow.didMoveNotification, NSWindow.didChangeOcclusionStateNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let self, let window = note.object as? NSWindow, window === item.button?.window else { return }
                checkRoomSoon()
            }
        }
        // Nothing is measured while the menu bar hides for full screen, so do it on the way back.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.checkRoomSoon() }
        // Another app has other menus, so there may be more room now.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, staysSmall else { return }
            staysSmall = false
            checkRoomSoon()
        }
    }

    /// The menu bar moves things around in several steps, so wait until it is done.
    private func checkRoomSoon() {
        guard !isCheckingRoom else { return }
        isCheckingRoom = true
        after(0.2) { [weak self] in
            self?.isCheckingRoom = false
            self?.checkRoom()
        }
    }

    private func checkRoom() {
        guard let window = item.button?.window, let screen = window.screen else { return }
        // The item is the same in every menu bar, so the one with the notch decides.
        if screen.auxiliaryTopRightArea == nil, NSScreen.screens.contains(where: { $0.auxiliaryTopRightArea != nil }) { return }
        // In full screen the whole menu bar hides, which says nothing about the room in it.
        if let id = screen.displayID, isShowingFullScreen(id) { return }
        guard window.occlusionState.contains(.visible) else {
            guard limit > 0 else { return }
            staysSmall = grewAt.timeIntervalSinceNow > -1.5
            Log.write("menu bar item hidden at \(item.length) wide, making it small\(staysSmall ? " for now" : "")")
            limit = 0
            return
        }
        guard !staysSmall else { return }
        let new = Self.room(upTo: window.frame.maxX, margins: window.frame.width - item.length, notchEnd: screen.auxiliaryTopRightArea.map { Double($0.minX) })
        guard abs(new - limit) > 1 else { return }
        if limit == 0 { grewAt = Date() }
        Log.write("menu bar item may be \(new) wide")
        limit = new
    }

    /// How wide the item can be, from its right edge to the notch. Without a notch there is no telling.
    static func room(upTo right: Double, margins: Double, notchEnd: Double?) -> Double {
        // macOS keeps this much free beside the notch.
        notchEnd.map { max(1, right - margins - $0 - 23) } ?? .infinity
    }

    private func showMenu() {
        let menu = NSMenu()
        func info(_ text: String) {
            let line = NSMenuItem(title: text, action: nil, keyEquivalent: "")
            line.isEnabled = false
            menu.addItem(line)
        }
        if let notice { info(notice.long) }
        if let configProblem { info("Config not loaded. \(configProblem)") }
        if !hotkeyFailures.isEmpty { info("Keys already taken: \(hotkeyFailures.joined(separator: ", "))") }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        let open = NSMenuItem(title: "Open Config File", action: #selector(openConfig), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        let login = NSMenuItem(title: "Start at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = LoginItem.isOn ? .on : .off
        menu.addItem(login)
        menu.addItem(NSMenuItem(title: "Quit Flapjack", action: #selector(NSApplication.terminate(_:)), keyEquivalent: ""))
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: view)
    }

    @objc private func openConfig() { onOpenConfig() }

    @objc private func toggleLogin() {
        do { try LoginItem.set(!LoginItem.isOn) } catch { NSSound.beep() }
        if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }
}

final class IndicatorView: NSView {
    /// The workspace in use, one that is showing on another display, or one that is not showing.
    enum NumberStyle { case current, showing, hidden }

    enum Part {
        case number(Int, NumberStyle)
        case icon(WindowID, NSImage?, lit: Bool)
        case more(Int)
        case text(String)
    }

    var parts: [Part] = []
    var onClick: (Part) -> Void = { _ in }
    var onMenu: () -> Void = {}

    private static let iconSize = 16.0, padding = 4.0
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    private static let boldFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold)

    private static func text(_ part: Part) -> NSAttributedString? {
        switch part {
        case .number(let number, let style):
            return NSAttributedString(string: "\(number)", attributes: [
                .font: style == .current ? Self.boldFont : Self.font, .foregroundColor: NSColor.labelColor,
            ])
        case .more(let count):
            return NSAttributedString(string: "+\(count)", attributes: [
                .font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.secondaryLabelColor,
            ])
        case .text(let string):
            return NSAttributedString(string: string, attributes: [.font: Self.font, .foregroundColor: NSColor.labelColor])
        case .icon: return nil
        }
    }

    private static func width(of part: Part) -> Double {
        switch part {
        case .number(let number, _): number < 10 ? 18 : 25
        case .icon: iconSize + 4
        default: ceil(text(part)?.size().width ?? 0) + 6
        }
    }

    static func width(of parts: [Part]) -> Double { parts.reduce(padding * 2) { $0 + width(of: $1) } }
    var width: Double { Self.width(of: parts) }

    func placedParts() -> [(Part, NSRect)] {
        var x = Self.padding
        return parts.map { part in
            let rect = NSRect(x: x, y: 0, width: Self.width(of: part), height: bounds.height)
            x = rect.maxX
            return (part, rect)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let items = placedParts()

        // The highlight: around the window on top, or around both halves while split.
        let lit = items.filter { if case .icon(_, _, lit: true) = $0.0 { true } else { false } }
        if let first = lit.first, let last = lit.last {
            let box = first.1.union(last.1)
            let highlight = NSBezierPath(roundedRect: NSRect(x: box.minX + 0.5, y: box.midY - 10.5, width: box.width - 1, height: 21), xRadius: 5, yRadius: 5)
            NSColor.labelColor.withAlphaComponent(0.3).setFill()
            highlight.fill()
        }

        for (part, rect) in items {
            if case .icon(_, let image, let lit) = part {
                let square = NSRect(x: rect.midX - Self.iconSize / 2, y: rect.midY - Self.iconSize / 2, width: Self.iconSize, height: Self.iconSize)
                image?.draw(in: square, from: .zero, operation: .sourceOver, fraction: lit ? 1 : 0.35)
                continue
            }
            if case .number(_, let style) = part, style != .hidden {
                let box = NSRect(x: rect.minX + 1, y: rect.midY - 8, width: rect.width - 2, height: 16)
                if style == .current {
                    NSColor.labelColor.withAlphaComponent(0.25).setFill()
                    NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
                } else {
                    NSColor.labelColor.withAlphaComponent(0.5).setStroke()
                    NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4).stroke()
                }
            }
            guard let text = Self.text(part) else { continue }
            let size = text.size()
            text.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { return onMenu() }
        let point = convert(event.locationInWindow, from: nil)
        if let hit = placedParts().first(where: { $0.1.contains(point) }) { onClick(hit.0) }
    }

    override func rightMouseDown(with event: NSEvent) { onMenu() }
}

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
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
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
            if configProblem != nil { parts.append(.text("⚠︎")) }
            for number in WindowModel.workspaceNumbers where number == model.current || !model[number].isEmpty {
                let isCurrent = number == model.current
                parts.append(.number(number, isCurrent: isCurrent))
                spoken.append("\(number)")
                guard isCurrent else { continue }
                let workspace = model[number]
                let shown = workspace.visible, waiting = workspace.waiting
                // Stacked, the icons keep their places and only the highlight moves.
                // Split, the two halves come first, as they are on screen.
                let row = workspace.split == nil ? workspace.row : shown + waiting
                let last = row.lastIndex(where: shown.contains) ?? 0
                let icons = row.dropFirst(max(0, last + 1 - Self.maxIcons)).prefix(Self.maxIcons)
                parts += icons.map { .icon($0, icon($0), lit: shown.contains($0)) }
                if row.count > icons.count { parts.append(.more(row.count - icons.count)) }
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
    enum Part {
        case number(Int, isCurrent: Bool)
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

    private func text(_ part: Part) -> NSAttributedString? {
        switch part {
        case .number(let number, let isCurrent):
            return NSAttributedString(string: "\(number)", attributes: [
                .font: isCurrent ? Self.boldFont : Self.font, .foregroundColor: NSColor.labelColor,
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

    private func width(of part: Part) -> Double {
        switch part {
        case .number(let number, _): number < 10 ? 18 : 25
        case .icon: Self.iconSize + 4
        default: ceil(text(part)?.size().width ?? 0) + 6
        }
    }

    var width: Double { parts.reduce(Self.padding * 2) { $0 + width(of: $1) } }

    func placedParts() -> [(Part, NSRect)] {
        var x = Self.padding
        return parts.map { part in
            let rect = NSRect(x: x, y: 0, width: width(of: part), height: bounds.height)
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
            if case .number(_, isCurrent: true) = part {
                let box = NSRect(x: rect.minX + 1, y: rect.midY - 8, width: rect.width - 2, height: 16)
                NSColor.labelColor.withAlphaComponent(0.25).setFill()
                NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
            }
            guard let text = text(part) else { continue }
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

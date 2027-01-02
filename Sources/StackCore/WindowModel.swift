/// All workspaces and every transition between their states.
public struct WindowModel: Equatable, Codable, Sendable {
    public static let workspaceNumbers = 1...10

    public private(set) var workspaces: [Int: Workspace] = [:]
    /// The workspace in use, on whichever display it is.
    public private(set) var current = 1 {
        didSet {
            // The previous one too: a layout saved by an older version does not have it in the list.
            guard current != oldValue else { return }
            recent = [current, oldValue] + others(than: current).filter { $0 != oldValue }
        }
    }
    /// Workspaces by last use, the current one first. Missing in layouts saved by older versions.
    private var recent: [Int]?
    public var displays = Displays()

    /// The displays are looked up afresh each time, not saved.
    private enum CodingKeys: CodingKey { case workspaces, current, recent }

    public init() {}

    public subscript(number: Int) -> Workspace { workspaces[number] ?? Workspace() }
    public var currentWorkspace: Workspace { self[current] }
    public var allWindows: Set<WindowID> {
        Set(workspaces.values.flatMap { $0.stack + $0.floating })
    }

    public func workspace(of id: WindowID) -> Int? {
        workspaces.first { $0.value.contains(id) }?.key
    }

    public func isFloating(_ id: WindowID) -> Bool {
        workspaces.values.contains { $0.floating.contains(id) }
    }

    // MARK: Displays

    private func others(than number: Int) -> [Int] { (recent ?? []).filter { $0 != number } }

    /// The workspace showing on a display: the last one used of those that live there.
    /// nil if none do, which leaves that display alone.
    public func shown(on display: Int) -> Int? {
        let residents = Self.workspaceNumbers.filter { displays.display(of: $0) == display }
        return ([current] + others(than: current)).first(where: residents.contains) ?? residents.first
    }

    /// What every display shows. The current workspace is always among them.
    public var shown: [Int] { (1...displays.count).compactMap(shown) }

    /// Swaps what this display and the other one show, so that nothing gets covered. The keyboard
    /// stays with the current workspace. Doing it again from either of the two sends both home.
    /// Returns false when there is only one display.
    @discardableResult
    public mutating func trade() -> Bool {
        guard displays.count > 1 else { return false }
        let old = displays.trade
        let comesHere: Int?
        if let old, current == old.guest || current == old.host {
            comesHere = current == old.guest ? old.host : old.guest
            displays.trade = nil
        } else if displays.display(of: current) == 1 {
            let display = old?.display ?? 2
            comesHere = shown(on: display)
            displays.trade = .init(guest: current, display: display, host: old.map(\.host) ?? comesHere)
        } else {
            guard let guest = shown(on: 1) else { return false }
            comesHere = guest
            displays.trade = .init(guest: guest, display: displays.display(of: current), host: current)
        }
        // So that each of the two shows up where the other one was.
        if let comesHere { recent = [current, comesHere] + others(than: current).filter { $0 != comesHere } }
        return true
    }

    // MARK: Workspaces

    public mutating func go(to number: Int) {
        guard Self.workspaceNumbers.contains(number) else { return }
        current = number
    }

    /// Cmd + number: go there, or on to the next window when already there.
    public mutating func press(_ number: Int) {
        if number == current { edit(current) { $0.next() } } else { go(to: number) }
    }

    public mutating func move(_ id: WindowID, to number: Int) {
        guard Self.workspaceNumbers.contains(number), let from = workspace(of: id), from != number else { return }
        if let pair = self[from].pair, let side = pair.side(of: id) {
            // The two go together, with the same one in use.
            let partner = pair[side.other]
            edit(from) { $0.remove(partner); $0.remove(id) }
            edit(number) { $0.push(partner, .top); $0.push(id, .top); $0.setPair(pair) }
            return
        }
        let floating = isFloating(id)
        edit(from) { $0.remove(id) }
        edit(number) {
            if floating { $0.pushFloating(id, focused: true) } else { $0.push(id, .top) }
        }
    }

    // MARK: Windows

    public mutating func add(_ id: WindowID, to number: Int, floating: Bool, at spot: Spot) {
        guard workspace(of: id) == nil, Self.workspaceNumbers.contains(number) else { return }
        edit(number) {
            if floating { $0.pushFloating(id, focused: spot == .top) } else { $0.push(id, spot) }
        }
    }

    public mutating func remove(_ id: WindowID) {
        guard let number = workspace(of: id) else { return }
        edit(number) { $0.remove(id) }
    }

    /// The user focused a window some other way (a click, Cmd-Tab, the Dock): follow them to it.
    public mutating func focus(_ id: WindowID) {
        guard let number = workspace(of: id) else { return }
        if number == current, currentWorkspace.focus == id { return }
        current = number
        edit(number) { $0.focus(id) }
    }

    public mutating func setFloating(_ id: WindowID, _ floating: Bool) {
        guard let number = workspace(of: id), isFloating(id) != floating else { return }
        let hadFocus = self[number].focus == id
        edit(number) {
            $0.remove(id)
            if floating { $0.pushFloating(id, focused: hadFocus) } else { $0.push(id, hadFocus ? .top : .behind) }
        }
    }

    // MARK: Split

    /// Returns false when the workspace has fewer than two stacked windows.
    @discardableResult
    public mutating func toggleSplit() -> Bool {
        var changed = false
        edit(current) { changed = $0.toggleSplit() }
        return changed
    }

    /// Makes two stacked windows count as one, fetching them to this workspace if needed.
    @discardableResult
    public mutating func pair(_ pair: Split, in number: Int) -> Bool {
        let ids = [pair.left, pair.right]
        guard pair.left != pair.right, Self.workspaceNumbers.contains(number),
              ids.allSatisfy({ workspace(of: $0) != nil && !isFloating($0) }) else { return false }
        for id in ids {
            guard let from = workspace(of: id), from != number else { continue }
            edit(from) { $0.remove(id) }
            edit(number) { $0.push(id, .behind) }
        }
        edit(number) { $0.setPair(pair) }
        return true
    }

    /// Makes the pair this window is in two ordinary windows again.
    public mutating func unpair(_ id: WindowID) {
        guard let number = workspace(of: id), self[number].pair?.side(of: id) != nil else { return }
        edit(number) { $0.unpair() }
    }

    public mutating func focusSide(_ side: Side) {
        guard let id = currentWorkspace.split?[side] else { return }
        focus(id)
    }

    public mutating func nudgeDivider(by amount: Double) {
        guard currentWorkspace.split != nil else { return }
        edit(current) { $0.ratio = min(0.8, max(0.2, $0.ratio + amount)) }
    }

    private mutating func edit(_ number: Int, _ change: (inout Workspace) -> Void) {
        var workspace = self[number]
        change(&workspace)
        workspaces[number] = workspace
    }
}

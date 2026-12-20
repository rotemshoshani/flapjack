/// All workspaces and every transition between their states.
public struct WindowModel: Equatable, Codable, Sendable {
    public static let workspaceNumbers = 1...10

    public private(set) var workspaces: [Int: Workspace] = [:]
    public private(set) var current = 1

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

public typealias WindowID = UInt32

public enum Side: String, Codable, Sendable {
    case left, right
    public var other: Side { self == .left ? .right : .left }
}

/// The two visible windows while a workspace is split.
public struct Split: Equatable, Codable, Sendable {
    public var left: WindowID
    public var right: WindowID

    public init(left: WindowID, right: WindowID) {
        self.left = left
        self.right = right
    }

    public func side(of id: WindowID) -> Side? {
        id == left ? .left : id == right ? .right : nil
    }

    public subscript(side: Side) -> WindowID {
        get { side == .left ? left : right }
        set { if side == .left { left = newValue } else { right = newValue } }
    }
}

/// Where a window joins the stack.
public enum Spot: Sendable {
    /// Takes the screen, or the active half.
    case top
    /// Next in line behind what is showing.
    case behind
    case bottom
}

/// One workspace: a stack of full-screen windows, an optional two-way split of it, and any
/// floating windows above it.
///
/// The stack is a loop. Its first window is the one on top, and the second is the one that comes
/// next. Changing windows only turns the loop, so the order never depends on what you used last.
public struct Workspace: Equatable, Codable, Sendable {
    public internal(set) var stack: [WindowID] = []
    public internal(set) var split: Split?
    /// Where the loop is cut open to show it as a row, so that turning it does not move the row.
    var rowStart: WindowID?
    /// Ordered by last use, first = most recent.
    public internal(set) var floating: [WindowID] = []
    /// The half that changes when you move on, and that new windows go to.
    public internal(set) var activeSide: Side = .left
    /// Share of the width given to the left half.
    public internal(set) var ratio: Double = 0.5
    /// The last pair shown side by side, so split off then straight on again brings it back.
    var lastSplit: Split?
    /// True while a floating window, not the stack, has the focus.
    var floatFocused = false

    public init() {}

    public var isEmpty: Bool { stack.isEmpty && floating.isEmpty }

    /// The window that should have the keyboard when this workspace is showing.
    public var focus: WindowID? {
        if floatFocused || stack.isEmpty, let float = floating.first { return float }
        if let split { return split[activeSide] }
        return stack.first
    }

    /// The windows you can see, left to right. One, or two while split.
    public var visible: [WindowID] {
        if let split { return [split.left, split.right] }
        return stack.first.map { [$0] } ?? []
    }

    /// Windows behind the visible ones, in the order they come up.
    public var waiting: [WindowID] {
        let visible = visible
        return stack.filter { !visible.contains($0) }
    }

    /// The whole stack as a row that stays put while you change windows. The next window is the one
    /// to the right, and after the last comes the first.
    public var row: [WindowID] {
        guard let cut = rowStart.flatMap(stack.firstIndex) else { return stack }
        return Array(stack[cut...] + stack[..<cut])
    }

    public func contains(_ id: WindowID) -> Bool {
        stack.contains(id) || floating.contains(id)
    }

    // MARK: Mutations (used by WindowModel)

    mutating func push(_ id: WindowID, _ spot: Spot) {
        remove(id)
        if rowStart == nil { rowStart = stack.first }
        switch stack.isEmpty ? .top : spot {
        case .top:
            if split == nil, !stack.isEmpty { lastSplit = nil }
            if rowStart == stack.first { rowStart = id }
            stack.insert(id, at: 0)
            split?[activeSide] = id
            if spot == .top { floatFocused = false }
        case .behind:
            stack.insert(id, at: 1)
        case .bottom:
            // The end of the row, wherever the loop has turned to.
            let cut = rowStart.flatMap(stack.firstIndex) ?? 0
            stack.insert(id, at: cut == 0 ? stack.count : cut)
        }
    }

    mutating func pushFloating(_ id: WindowID, focused: Bool) {
        remove(id)
        if focused || floating.isEmpty {
            floating.insert(id, at: 0)
        } else {
            floating.append(id)
        }
        if focused { floatFocused = true }
    }

    mutating func remove(_ id: WindowID) {
        if let index = floating.firstIndex(of: id) {
            let hadFocus = floatFocused && index == 0
            floating.remove(at: index)
            if hadFocus { floatFocused = false }
        }
        guard stack.contains(id) else { return }
        let next = waiting.first
        if rowStart == id { rowStart = row.dropFirst().first }
        stack.removeAll { $0 == id }
        if let side = split?.side(of: id) {
            if let next {
                split?[side] = next
                // The active half is always the front of the stack.
                turn(to: split![activeSide])
            } else {
                split = nil
            }
        }
        if lastSplit?.side(of: id) != nil { lastSplit = nil }
    }

    /// Makes a window the one in use. A waiting window takes the active half.
    mutating func focus(_ id: WindowID) {
        if let index = floating.firstIndex(of: id) {
            floating.remove(at: index)
            floating.insert(id, at: 0)
            floatFocused = true
            return
        }
        guard stack.contains(id) else { return }
        if let current = split {
            if let side = current.side(of: id) {
                activeSide = side
            } else {
                split?[activeSide] = id
            }
        } else if stack.first != id {
            lastSplit = nil
        }
        turn(to: id)
        floatFocused = false
    }

    /// Moves on to the next window in the loop, or back to the stack if a float has the focus
    /// and nothing is waiting.
    mutating func next() {
        if let id = waiting.first ?? (floatFocused ? split?[activeSide] ?? stack.first : nil) { focus(id) }
    }

    /// Turns the loop until a window is at the front. The order around the loop stays the same.
    private mutating func turn(to id: WindowID) {
        guard let index = stack.firstIndex(of: id) else { return }
        if rowStart == nil { rowStart = stack.first }
        stack = Array(stack[index...] + stack[..<index])
    }

    /// Returns false when there are not two windows to put side by side.
    mutating func toggleSplit() -> Bool {
        if let current = split {
            lastSplit = current
            split = nil
            return true
        }
        guard stack.count >= 2 else { return false }
        if let lastSplit, lastSplit.side(of: stack[0]) != nil {
            split = lastSplit
        } else {
            split = Split(left: stack[0], right: stack[1])
        }
        activeSide = split!.side(of: stack[0])!
        return true
    }
}

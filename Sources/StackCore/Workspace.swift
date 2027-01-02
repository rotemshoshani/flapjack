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
    /// Two windows that count as one: next to each other in the loop, and side by side whenever
    /// either is on top. While there is a pair, the split is only ever the pair itself.
    public internal(set) var pair: Split?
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

    public var isShowingPair: Bool { pair != nil && split == pair }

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
        defer { settlePair() }
        if rowStart == nil { rowStart = stack.first }
        switch stack.isEmpty ? .top : spot {
        case .top:
            if isShowingPair, let pair {
                // Beside the pair, not in place of one of its halves.
                split = nil
                turn(to: pair.left)
            }
            if split == nil, !stack.isEmpty { lastSplit = nil }
            if rowStart == stack.first { rowStart = id }
            stack.insert(id, at: 0)
            split?[activeSide] = id
            if spot == .top { floatFocused = false }
        case .behind:
            stack.insert(id, at: isShowingPair && activeSide == .left ? 2 : 1)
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
        defer { settlePair() }
        if let pair, let side = pair.side(of: id) {
            // The other half gets the whole screen.
            if isShowingPair { turn(to: pair[side.other]) }
            unpair()
        }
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
        defer { settlePair() }
        if isShowingPair, pair?.side(of: id) == nil { split = nil }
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
        guard let id = waiting.first ?? (floatFocused ? split?[activeSide] ?? stack.first : nil) else { return }
        // Coming back to the pair, go to the half that was used last.
        if let pair, pair.side(of: id) != nil { focus(pair[activeSide]) } else { focus(id) }
    }

    /// Turns the loop until a window is at the front. The order around the loop stays the same.
    private mutating func turn(to id: WindowID) {
        guard let index = stack.firstIndex(of: id) else { return }
        if rowStart == nil { rowStart = stack.first }
        stack = Array(stack[index...] + stack[..<index])
    }

    // MARK: Pair

    /// Makes two windows of the stack count as one.
    mutating func setPair(_ new: Split) {
        split = nil
        lastSplit = nil
        pair = new
        settlePair()
    }

    /// Makes the pair two ordinary windows again.
    mutating func unpair() {
        if isShowingPair { split = nil }
        pair = nil
    }

    /// Keeps the pair together in the row, and side by side exactly while one of them is on top.
    private mutating func settlePair() {
        guard let pair, let front = stack.first else { return }
        var row = row
        if let left = row.firstIndex(of: pair.left), row.dropFirst(left + 1).first != pair.right {
            row.removeAll { $0 == pair.right }
            row.insert(pair.right, at: row.firstIndex(of: pair.left)! + 1)
            rowStart = row.first
            stack = row
            turn(to: front)
        }
        if let side = pair.side(of: front) {
            split = pair
            activeSide = side
        } else {
            split = nil
        }
    }

    /// Returns false when there are not two windows to put side by side.
    mutating func toggleSplit() -> Bool {
        if isShowingPair {
            unpair()
            return true
        }
        if let current = split {
            lastSplit = current
            split = nil
            return true
        }
        guard stack.count >= 2 else { return false }
        unpair()
        if let lastSplit, lastSplit.side(of: stack[0]) != nil {
            split = lastSplit
        } else {
            split = Split(left: stack[0], right: stack[1])
        }
        activeSide = split!.side(of: stack[0])!
        return true
    }
}

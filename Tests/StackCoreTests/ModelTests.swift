import CoreGraphics
import Foundation
import Testing
@testable import StackCore

private let chrome: WindowID = 1, code: WindowID = 2, slack: WindowID = 3, notes: WindowID = 4

/// Workspace 1 with the given stack, first = on top.
private func model(_ stack: [WindowID]) -> WindowModel {
    var m = WindowModel()
    for id in stack.reversed() { m.add(id, to: 1, floating: false, at: .top) }
    return m
}

/// The loop as a cycle, starting from its lowest window, so two turns of the same loop are equal.
private func cycle(_ stack: [WindowID]) -> [WindowID] {
    guard let low = stack.min(), let at = stack.firstIndex(of: low) else { return [] }
    return Array(stack[at...] + stack[..<at])
}

@Suite struct StackTests {
    @Test func newWindowsGoOnTop() {
        let m = model([slack, code, chrome])
        #expect(m[1].stack == [slack, code, chrome])
        #expect(m[1].visible == [slack])
        #expect(m[1].focus == slack)
    }

    @Test func backgroundWindowsGoRightBehind() {
        var m = model([chrome, code])
        m.add(slack, to: 1, floating: false, at: .behind)
        #expect(m[1].stack == [chrome, slack, code])
        #expect(m[1].focus == chrome)
    }

    @Test func windowsFoundAtStartKeepTheirOrder() {
        var m = WindowModel()
        for id in [chrome, code, slack] { m.add(id, to: 1, floating: false, at: .bottom) }
        #expect(m[1].stack == [chrome, code, slack])
    }

    @Test func everyPressGoesToTheNextWindowAndWraps() {
        var m = model([chrome, code, slack])
        for expected in [code, slack, chrome, code, slack, chrome] {
            m.press(1)
            #expect(m[1].visible == [expected])
        }
        #expect(m[1].stack == [chrome, code, slack])
    }

    @Test func clickingAWindowDoesNotChangeTheOrder() {
        var m = model([chrome, code, slack, notes])
        m.focus(slack)
        #expect(m[1].stack == [slack, notes, chrome, code])
        m.press(1); #expect(m[1].visible == [notes])
        m.press(1); #expect(m[1].visible == [chrome])
    }

    @Test func afterOpeningAWindowTheNextIsWhereYouWere() {
        var m = model([chrome, code])
        m.add(slack, to: 1, floating: false, at: .top)
        m.press(1); #expect(m[1].visible == [chrome])
        m.press(1); #expect(m[1].visible == [code])
        m.press(1); #expect(m[1].visible == [slack])
    }

    @Test func closingAWindowShowsTheNext() {
        var m = model([chrome, code, slack])
        m.press(1)
        m.remove(code)
        #expect(m[1].stack == [slack, chrome])
    }

    @Test func jumpingThenPressingAgainSteps() {
        var m = model([chrome, code])
        m.press(2)
        #expect(m.current == 2)
        m.press(1)
        #expect(m[1].visible == [chrome])
        m.press(1)
        #expect(m[1].visible == [code])
    }

    @Test func steppingWithOneOrNoWindowsDoesNothing() {
        var m = model([chrome]); let before = m
        m.press(1); #expect(m == before)
        m.press(5); m.press(5)
        #expect(m.current == 5)
    }

    @Test func moveToWorkspace() {
        var m = model([chrome, code])
        m.move(chrome, to: 3)
        #expect(m.current == 1)
        #expect(m[1].stack == [code])
        #expect(m[3].stack == [chrome])
        m.move(code, to: 12)
        #expect(m[1].stack == [code])
    }

    @Test func focusingElsewhereFollows() {
        var m = model([chrome, code])
        m.add(slack, to: 3, floating: false, at: .top)
        m.focus(slack)
        #expect(m.current == 3)
        m.focus(code)
        #expect(m.current == 1)
        #expect(m[1].stack == [code, chrome])
    }
}

@Suite struct RowTests {
    @Test func theRowStaysPutWhileYouChangeWindows() {
        var m = model([chrome, code, slack])
        for _ in 0..<5 {
            m.press(1)
            #expect(m[1].row == [chrome, code, slack])
        }
        m.focus(chrome)
        #expect(m[1].row == [chrome, code, slack])
    }

    @Test func newWindowsAppearLeftOfTheOneYouWereOn() {
        var m = model([chrome, code])
        m.add(slack, to: 1, floating: false, at: .top)
        #expect(m[1].row == [slack, chrome, code])
        m.focus(code)
        m.add(notes, to: 1, floating: false, at: .top)
        #expect(m[1].row == [slack, chrome, notes, code])
        m.press(1)
        #expect(m[1].focus == code)
    }

    @Test func closingLeavesTheOthersInPlace() {
        var m = model([chrome, code, slack, notes])
        m.focus(slack)
        m.remove(slack)
        #expect(m[1].row == [chrome, code, notes] && m[1].focus == notes)
        m.remove(chrome)
        #expect(m[1].row == [code, notes] && m[1].focus == notes)
    }

    @Test func windowsAddedAtTheBottomGoToTheEnd() {
        var m = model([chrome, code])
        m.press(1)
        m.add(slack, to: 1, floating: false, at: .bottom)
        #expect(m[1].row == [chrome, code, slack])
    }

    @Test func aSplitDoesNotDisturbTheRow() {
        var m = model([chrome, code, slack])
        m.toggleSplit(); m.focusSide(.right); m.press(1); m.toggleSplit()
        #expect(m[1].row == [chrome, code, slack] && m[1].focus == slack)
    }
}

@Suite struct SplitTests {
    /// The worked example from the requirements.
    @Test func requirementsExample() {
        var m = model([chrome, code, slack])
        m.toggleSplit()
        #expect(m[1].visible == [chrome, code])
        #expect(m[1].waiting == [slack])
        m.focusSide(.right)
        m.press(1)
        #expect(m[1].visible == [chrome, slack])
        #expect(m[1].waiting == [code])
        #expect(m[1].focus == slack)
        m.press(1)
        #expect(m[1].visible == [chrome, code])
    }

    @Test func splitOffKeepsTheFocusedWindowAndTheStack() {
        var m = model([chrome, code, slack])
        m.toggleSplit(); m.toggleSplit()
        #expect(m[1].stack == [chrome, code, slack])
        #expect(m[1].visible == [chrome])
    }

    @Test func splitOffAndOnKeepsTheSides() {
        var m = model([chrome, code, slack])
        m.toggleSplit(); m.focusSide(.right); m.toggleSplit()
        #expect(m[1].visible == [code])
        m.toggleSplit()
        #expect(m[1].visible == [chrome, code])
        #expect(m[1].focus == code)
    }

    @Test func movingOnBetweenSplitsPairsTheNewTopTwo() {
        var m = model([chrome, code, slack])
        m.toggleSplit(); m.toggleSplit(); m.press(1); m.toggleSplit()
        #expect(m[1].visible == [code, slack])
    }

    @Test func needsTwoWindows() {
        var m = model([chrome])
        let changed = m.toggleSplit()
        #expect(!changed)
        #expect(m[1].split == nil)
    }

    @Test func steppingWhileSplitGoesThroughTheWaitingOnes() {
        var m = model([chrome, code, slack, notes])
        m.toggleSplit()
        m.press(1); #expect(m[1].visible == [slack, code])
        m.press(1); #expect(m[1].visible == [notes, code])
        m.press(1); #expect(m[1].visible == [chrome, code])
        #expect(m[1].stack == [chrome, code, slack, notes])
    }

    @Test func steppingWithNothingWaitingDoesNothing() {
        var m = model([chrome, code]); m.toggleSplit(); let before = m
        m.press(1)
        #expect(m == before)
    }

    @Test func newWindowTakesTheActiveHalf() {
        var m = model([chrome, code]); m.toggleSplit(); m.focusSide(.right)
        m.add(slack, to: 1, floating: false, at: .top)
        #expect(m[1].visible == [chrome, slack])
        #expect(m[1].waiting == [code])
    }

    @Test func closingAHalfPullsInTheNextWaiting() {
        var m = model([chrome, code, slack]); m.toggleSplit()
        m.remove(chrome)
        #expect(m[1].visible == [slack, code])
        #expect(m[1].focus == slack)
        m.toggleSplit()
        #expect(m[1].visible == [slack]) // split off shows the half that was active
        m.toggleSplit()
        m.remove(code)
        #expect(m[1].split == nil)
        #expect(m[1].visible == [slack])
    }

    @Test func focusingAWaitingWindowSwapsItIn() {
        var m = model([chrome, code, slack]); m.toggleSplit()
        m.focus(slack)
        #expect(m[1].visible == [slack, code])
    }

    @Test func dividerIsBounded() {
        var m = model([chrome, code]); m.toggleSplit()
        for _ in 0..<50 { m.nudgeDivider(by: 0.05) }
        #expect(m[1].ratio == 0.8)
    }
}

/// Chrome and code are ordinary windows; slack and notes are the pair, slack on the left.
@Suite struct PairTests {
    private let both = Split(left: slack, right: notes)

    private func paired(_ stack: [WindowID] = [chrome, code, slack, notes]) -> WindowModel {
        var m = model(stack)
        m.pair(both, in: 1)
        return m
    }

    @Test func isOneStopInTheLoop() {
        var m = paired()
        #expect(m[1].visible == [chrome])
        for _ in 0..<2 {
            m.press(1); #expect(m[1].visible == [code])
            m.press(1); #expect(m[1].visible == [slack, notes])
            m.press(1); #expect(m[1].visible == [chrome])
        }
        #expect(m[1].row == [chrome, code, slack, notes])
    }

    @Test func comesBackToTheHalfYouUsed() {
        var m = paired(); m.focus(slack); m.focusSide(.right)
        #expect(m[1].focus == notes)
        m.press(1); #expect(m[1].visible == [chrome])
        m.press(1); m.press(1)
        #expect(m[1].visible == [slack, notes] && m[1].focus == notes)
    }

    @Test func movesTogetherInTheRow() {
        #expect(paired([notes, chrome, slack, code])[1].row == [chrome, slack, notes, code])
        #expect(paired([slack, chrome, notes, code])[1].visible == [slack, notes])
        #expect(paired([notes, chrome, slack, code])[1].focus == notes)
    }

    @Test func thePartnerComesToTheOneThatOpened() {
        var m = WindowModel()
        m.add(notes, to: 5, floating: false, at: .top)
        m.add(chrome, to: 1, floating: false, at: .top)
        m.add(slack, to: 1, floating: false, at: .top)
        let joined = m.pair(both, in: 1)
        #expect(joined && m[5].isEmpty)
        #expect(m[1].visible == [slack, notes] && m[1].focus == slack)
        #expect(m[1].waiting == [chrome])
    }

    @Test func joiningInTheBackgroundChangesNothingOnTop() {
        var m = model([chrome, notes])
        m.add(slack, to: 1, floating: false, at: .behind)
        m.pair(both, in: 1)
        #expect(m[1].visible == [chrome] && m[1].split == nil)
    }

    @Test func splitKeySeparatesIt() {
        var m = paired(); m.focus(notes)
        m.toggleSplit()
        #expect(m[1].pair == nil && m[1].visible == [notes])
        m.press(1); #expect(m[1].visible == [chrome])
        m.pair(both, in: 1); m.focus(notes)
        #expect(m[1].visible == [slack, notes])
    }

    @Test func anOrdinarySplitSeparatesIt() {
        var m = paired()
        m.toggleSplit()
        #expect(m[1].pair == nil && m[1].visible == [chrome, code])
    }

    @Test func pairingEndsAnOrdinarySplit() {
        var m = model([chrome, code, slack, notes]); m.toggleSplit()
        m.pair(both, in: 1)
        #expect(m[1].visible == [chrome])
    }

    @Test func clickingAnotherWindowDoesNotReplaceAHalf() {
        var m = paired(); m.focus(slack); m.focus(code)
        #expect(m[1].visible == [code] && m[1].pair == both)
    }

    @Test(arguments: [Side.left, .right])
    func aNewWindowOpensBesideIt(side: Side) {
        var m = paired(); m.focus(slack); m.focusSide(side)
        m.add(9, to: 1, floating: false, at: .top)
        #expect(m[1].visible == [9])
        m.press(1)
        #expect(m[1].visible == [slack, notes] && m[1].focus == both[side])
        m.add(8, to: 1, floating: false, at: .behind)
        #expect(m[1].visible == [slack, notes])
        m.press(1)
        #expect(m[1].visible == [8])
    }

    @Test(arguments: [Side.left, .right])
    func losingOneGivesTheOtherTheScreen(side: Side) {
        var m = paired(); m.focus(both[side])
        m.remove(both[side])
        #expect(m[1].pair == nil && m[1].visible == [both[side.other]])
        m = paired(); m.focus(both[side])
        m.setFloating(both[side], true)
        #expect(m[1].pair == nil && m[1].visible == [both[side.other]] && m[1].focus == both[side])
    }

    @Test func movesAsOne() {
        var m = paired(); m.add(9, to: 5, floating: false, at: .top)
        m.focus(notes); m.move(notes, to: 5)
        #expect(m[1].stack.count == 2 && m[1].pair == nil && m[1].split == nil)
        #expect(m[5].pair == both && m[5].visible == [slack, notes] && m[5].focus == notes)
        #expect(m[5].waiting == [9])
    }

    @Test func floatingWindowsDoNotPair() {
        var m = model([chrome, slack, notes]); m.setFloating(notes, true)
        let joined = m.pair(both, in: 1)
        #expect(!joined && m[1].pair == nil)
    }

    @Test func survivesSavingAndLoading() throws {
        var m = paired(); m.focus(notes)
        #expect(try JSONDecoder().decode(WindowModel.self, from: JSONEncoder().encode(m)) == m)
    }
}

@Suite struct FloatingTests {
    @Test func floatsAreNotPartOfTheLoop() {
        var m = model([chrome, code])
        m.add(notes, to: 1, floating: true, at: .top)
        #expect(m[1].focus == notes)
        #expect(m[1].visible == [chrome])
        m.press(1)
        #expect(m[1].focus == code)
        m.press(1)
        #expect(m[1].focus == chrome)
    }

    @Test func steppingReturnsFromAFloatToALoneWindow() {
        var m = model([chrome])
        m.add(notes, to: 1, floating: true, at: .top)
        m.press(1)
        #expect(m[1].focus == chrome)
    }

    @Test func toggleFloatAndBack() {
        var m = model([chrome, code])
        m.setFloating(chrome, true)
        #expect(m[1].stack == [code] && m[1].floating == [chrome])
        #expect(m[1].focus == chrome)
        m.setFloating(chrome, false)
        #expect(m[1].stack == [chrome, code] && m[1].floating.isEmpty)
    }

    @Test func floatingAHalfPullsInTheNextWaiting() {
        var m = model([chrome, code, slack]); m.toggleSplit()
        m.setFloating(chrome, true)
        #expect(m[1].visible == [slack, code])
        #expect(m[1].focus == chrome)
    }

    @Test func movedFloatStaysFloating() {
        var m = model([chrome])
        m.add(notes, to: 1, floating: true, at: .top)
        m.move(notes, to: 2)
        #expect(m[2].floating == [notes])
        #expect(m[1].focus == chrome)
    }
}

@Suite struct InvariantTests {
    /// Thousands of random actions: nothing is lost, duplicated, or left inconsistent.
    @Test func randomActionsKeepTheModelConsistent() throws {
        var rng = SeededGenerator(state: 42)
        var m = WindowModel()
        var alive: Set<WindowID> = []
        var next: WindowID = 1
        m.displays.setHomes([3: 2])
        for step in 0..<20_000 {
            let some = alive.randomElement(using: &rng)
            switch Int.random(in: 0..<14, using: &rng) {
            case 0, 1:
                if alive.count < 12 {
                    m.add(next, to: .random(in: 1...3, using: &rng), floating: .random(using: &rng), at: [.top, .behind, .bottom].randomElement(using: &rng)!)
                    alive.insert(next); next += 1
                }
            case 2: if let some { m.remove(some); alive.remove(some) }
            case 3: if let some { m.focus(some) }
            case 4: if let some { m.move(some, to: .random(in: 1...3, using: &rng)) }
            case 5: if let some { m.setFloating(some, .random(using: &rng)) }
            case 6: m.toggleSplit()
            case 7: m.nudgeDivider(by: 0.05)
            case 8: m.focusSide(Bool.random(using: &rng) ? .left : .right)
            case 9:
                let before = m.current
                let traded = m.trade()
                try #require(traded == (m.displays.count > 1), "step \(step)")
                try #require(m.current == before, "step \(step)")
            case 10: if step % 5 == 0 { m.displays.connect(count: .random(in: 1...3, using: &rng)) }
            case 11:
                if let some, let other = alive.randomElement(using: &rng) {
                    m.pair(Split(left: some, right: other), in: .random(in: 1...3, using: &rng))
                }
            default: m.press(.random(in: 1...3, using: &rng))
            }
            // Displays 1 and 2 always show one workspace each, never the same, one being the current.
            // Nothing lives on display 3.
            try #require(m.shown.count == min(m.displays.count, 2) && Set(m.shown).count == m.shown.count, "step \(step)")
            try #require(m.shown.contains(m.current), "step \(step)")
            let listed = m.workspaces.values.flatMap { $0.stack + $0.floating }
            try #require(listed.count == alive.count && Set(listed) == alive, "step \(step)")
            for w in m.workspaces.values {
                if let split = w.split {
                    try #require(split.left != split.right, "step \(step)")
                    try #require(w.stack.contains(split.left) && w.stack.contains(split.right), "step \(step)")
                    try #require(w.stack.first == split[w.activeSide], "step \(step)")
                }
                if let pair = w.pair, let front = w.stack.first {
                    let left = try #require(w.row.firstIndex(of: pair.left), "step \(step)")
                    try #require(w.row.dropFirst(left + 1).first == pair.right, "step \(step)")
                    try #require(w.split == (pair.side(of: front) == nil ? nil : pair), "step \(step)")
                }
                let at = w.stack.first.flatMap(w.row.firstIndex) ?? 0
                try #require(Array(w.row[at...] + w.row[..<at]) == w.stack, "step \(step)")
                try #require((w.focus == nil) == w.isEmpty, "step \(step)")
            }
        }
    }

    /// Only opening, closing and moving windows may change the order.
    @Test func nothingYouDoToChangeWindowsReordersThem() throws {
        var rng = SeededGenerator(state: 7)
        let ids = Array(WindowID(1)...7)
        var m = model(ids)
        for step in 0..<20_000 {
            switch Int.random(in: 0..<6, using: &rng) {
            case 0: m.focus(ids.randomElement(using: &rng)!)
            case 1: m.toggleSplit()
            case 2: m.focusSide(Bool.random(using: &rng) ? .left : .right)
            case 3: m.press(2)
            default: m.press(1)
            }
            try #require(cycle(m[1].stack) == ids, "step \(step)")
            try #require(m[1].row == ids, "step \(step)")
        }
    }

    @Test func survivesSavingAndLoading() throws {
        var m = model([chrome, code, slack]); m.toggleSplit(); m.focusSide(.right)
        let copy = try JSONDecoder().decode(WindowModel.self, from: JSONEncoder().encode(m))
        #expect(copy == m)
    }
}

@Suite struct DisplayTests {
    /// Workspaces 1 to 4 and 10 in use, 10 living on the second display.
    private func twoDisplays(at current: Int = 3) -> WindowModel {
        var m = WindowModel()
        for number in [1, 2, 3, 4, 10] { m.add(WindowID(number), to: number, floating: false, at: .top) }
        m.displays.setHomes([10: 2])
        m.displays.connect(count: 2)
        m.go(to: current)
        return m
    }

    @Test func tenStaysOnTheSecondDisplay() {
        var m = twoDisplays()
        #expect(m.shown == [3, 10])
        m.press(1)
        #expect(m.shown == [1, 10])
        m.press(10)
        #expect(m.shown == [1, 10] && m.current == 10)
        m.press(2)
        #expect(m.shown == [2, 10] && m.current == 2)
    }

    /// The table in the README, row by row.
    @Test func trading() {
        var m = twoDisplays()
        m.trade()
        #expect(m.shown == [10, 3] && m.current == 3)
        m.press(1)
        #expect(m.shown == [1, 3] && m.current == 1)
        m.trade()
        #expect(m.shown == [3, 1] && m.current == 1)
        m.trade()
        #expect(m.shown == [1, 10] && m.current == 1)
        #expect(m.displays.trade == nil)
    }

    @Test func tradingFromTheSecondDisplay() {
        var m = twoDisplays()
        m.go(to: 10)
        m.trade()
        #expect(m.shown == [10, 3] && m.current == 10)
        m.trade()
        #expect(m.shown == [3, 10] && m.current == 10)
    }

    @Test func tenSendsBothHomeFromAnywhere() {
        var m = twoDisplays()
        m.trade()
        m.press(1)
        m.press(10)
        #expect(m.shown == [10, 3])
        m.trade()
        #expect(m.shown == [3, 10] && m.current == 10)
    }

    @Test func aVisitingWorkspaceIsReachedWhereItIs() {
        var m = twoDisplays()
        m.trade(); m.press(1); m.press(3)
        #expect(m.shown == [1, 3] && m.current == 3)
    }

    @Test func tradingWithADisplayNothingLivesOn() {
        var m = twoDisplays()
        m.displays.setHomes([:])
        #expect(m.shown == [3])
        m.go(to: 1); m.go(to: 3)
        m.trade()
        #expect(m.shown == [1, 3] && m.current == 3)
        m.trade()
        #expect(m.shown == [3])
    }

    @Test func oneDisplayHasNothingToTradeWith() {
        var m = twoDisplays()
        m.displays.connect(count: 1)
        let before = m
        let traded = m.trade()
        #expect(!traded)
        #expect(m == before && m.shown == [3])
    }

    @Test func unpluggingAndPluggingIn() {
        for current in [3, 10] {
            var m = twoDisplays(at: 3)
            m.go(to: current)
            m.displays.connect(count: 1)
            #expect(m.shown == [current])
            m.press(10); m.press(current)
            m.displays.connect(count: 2)
            #expect(m.shown == [3, 10] && m.current == current)
        }
    }

    @Test func unpluggingDuringATradeStartsClean() {
        for current in [3, 1, 10] {
            var m = twoDisplays()
            m.trade()
            m.press(current == 3 ? 1 : current)
            if current == 3 { m.press(3) }
            m.displays.connect(count: 1)
            #expect(m.shown == [current])
            m.displays.connect(count: 2)
            #expect(m.shown.last == 10 && m.current == current)
        }
    }

    @Test func aSplitTravelsAlong() {
        var m = twoDisplays()
        m.add(50, to: 3, floating: false, at: .top)
        m.toggleSplit()
        let before = m[3]
        m.trade()
        #expect(m[3] == before && m[3].split != nil)
    }

    @Test func opensLayoutsSavedByOlderVersions() throws {
        let old = #"{"current":3,"workspaces":{"3":{"activeSide":"left","stack":[31708,49],"rowStart":31708,"floating":[68],"floatFocused":false,"ratio":0.5},"10":{"activeSide":"left","stack":[7],"rowStart":7,"floating":[],"floatFocused":false,"ratio":0.5}}}"#
        var m = try JSONDecoder().decode(WindowModel.self, from: Data(old.utf8))
        #expect(m.current == 3 && m[3].stack == [31708, 49] && m[3].floating == [68])
        m.displays.setHomes([10: 2])
        m.displays.connect(count: 2)
        #expect(m.shown == [3, 10])
        m.press(10)
        #expect(m.shown == [3, 10])
    }
}

struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

@Suite struct LayoutTests {
    let area = CGRect(x: 0, y: 40, width: 1710, height: 1072)

    @Test func evenHalves() {
        let h = Layout.halves(of: area, ratio: 0.5)
        #expect(h.left == CGRect(x: 0, y: 40, width: 855, height: 1072))
        #expect(h.right == CGRect(x: 855, y: 40, width: 855, height: 1072))
    }

    @Test func dividerGivesWayToAMinimumWidth() {
        let h = Layout.halves(of: area, ratio: 0.5, minRight: 1000)
        #expect(h.left.width == 710)
        #expect(h.right.minX == 710)
    }

    @Test func twoMinimumsThatCannotFitStayOnScreen() {
        let h = Layout.halves(of: area, ratio: 0.5, minLeft: 1000, minRight: 1000)
        #expect(h.left.minX == 0 && h.left.width == 1000)
        #expect(h.right.maxX == 1710 && h.right.width == 1000)
    }

    @Test func windowsHideAwayFromOtherDisplays() {
        let main = CGRect(x: 0, y: 0, width: 1710, height: 1112)
        func side(_ others: CGRect...) -> Side { Layout.hidingSpot(on: main, others: others).side }
        #expect(side() == .right)
        #expect(side(CGRect(x: 1710, y: 0, width: 2560, height: 1440)) == .left) // right of it, reaching lower
        #expect(side(CGRect(x: 1710, y: -328, width: 2560, height: 1440)) == .left) // right of it, bottoms level
        #expect(side(CGRect(x: 1710, y: -700, width: 2560, height: 1440)) == .right) // right of it, well above
        #expect(side(CGRect(x: -2560, y: 0, width: 2560, height: 1440)) == .right) // left of it
        #expect(side(CGRect(x: 800, y: 1112, width: 2560, height: 1440)) == .left) // below, towards the right
    }

    @Test func hiddenWindowsKeepOnePointOnScreen() {
        let main = CGRect(x: 0, y: 0, width: 1710, height: 1112)
        for side in [Side.left, .right] {
            let spot = HidingSpot(screen: main, side: side)
            let frame = CGRect(origin: spot.origin(width: 800), size: CGSize(width: 800, height: 600))
            #expect(frame.intersection(main).size == CGSize(width: 1, height: 1))
            #expect(!spot.isOut(frame))
            #expect(spot.isOut(CGRect(x: 300, y: 200, width: 800, height: 600)))
        }
    }
}

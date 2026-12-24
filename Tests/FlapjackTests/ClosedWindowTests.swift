import Testing
@testable import Flapjack

@Suite struct ClosedWindowTests {
    @Test func aWindowOnScreenIsOpen() {
        #expect(isOpen(spaces: [1], showing: [1], isOnScreen: true))
    }

    @Test func aClosedWindowThatStillClaimsTheSpaceIsClosed() {
        #expect(!isOpen(spaces: [1], showing: [1, 7], isOnScreen: false))
        #expect(!isOpen(spaces: [], showing: [1], isOnScreen: false))
    }

    @Test func aWindowOnAnotherSpaceIsNotTakenForClosed() {
        #expect(isOpen(spaces: [5], showing: [1, 7], isOnScreen: false))
    }
}

@Suite struct ClosedForGoodTests {
    /// Goes through what each look finds, then stays with the last.
    private func check(open: [Bool], fullScreen: [Bool] = [false], invalid: Bool = false) -> (closed: Bool, waits: Int) {
        var look = 0
        func now(_ found: [Bool]) -> Bool { found[min(look, found.count - 1)] }
        let closed = isClosed(
            isOpen: { now(open) }, isInvalid: { invalid }, isFullScreen: { now(fullScreen) }, wait: { look += 1 }
        )
        return (closed, look)
    }

    @Test func aWindowGoingInOrOutOfFullScreenIsNotClosed() {
        #expect(!check(open: Array(repeating: false, count: 6) + [true], fullScreen: [true]).closed)
        // Full screen may only show at the second look.
        #expect(!check(open: [false, false, false, true], fullScreen: [false, true]).closed)
    }

    @Test func aWindowThatLooksClosedForAMomentIsNot() {
        #expect(!check(open: [false, true]).closed)
    }

    @Test func aClosedWindowIsFoundOutQuickly() {
        #expect(check(open: [false]) == (true, 1))
        #expect(check(open: [false], fullScreen: [true], invalid: true) == (true, 0))
    }

    @Test func aWindowClosedFromFullScreenIsFoundOutInTheEnd() {
        #expect(check(open: [false], fullScreen: [true]).closed)
    }
}

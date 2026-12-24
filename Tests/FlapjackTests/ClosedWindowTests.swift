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

import AppKit
import Testing
@testable import Flapjack
@testable import StackCore

@Suite @MainActor struct MenuBarTests {
    /// Clicks the middle of every part of the indicator, the way the menu bar would deliver it.
    private func clickAll(_ view: IndicatorView) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 40), styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView!.addSubview(view)
        for (_, rect) in view.placedParts() {
            let point = view.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            view.mouseDown(with: NSEvent.mouseEvent(
                with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        }
    }

    @Test func clicksReachTheRightWorkspaceAndWindow() {
        _ = NSApplication.shared
        var model = WindowModel()
        for id: WindowID in [10, 11, 12] { model.add(id, to: 2, floating: false, at: .bottom) }
        model.add(20, to: 5, floating: false, at: .top)
        model.go(to: 2)
        model.toggleSplit()

        let bar = MenuBar()
        var numbers: [Int] = [], icons: [WindowID] = []
        bar.onNumber = { numbers.append($0) }
        bar.onIcon = { icons.append($0) }
        bar.show(model, icon: { _ in nil }, name: { "\($0)" })
        clickAll(bar.view)

        #expect(numbers == [2, 5]) // empty workspaces are not shown
        #expect(icons == [10, 11, 12]) // the two halves, then what waits
        let lit = bar.view.parts.compactMap { if case .icon(_, _, let lit) = $0 { lit } else { nil } }
        #expect(lit == [true, true, false])
    }

    private func icons(_ bar: MenuBar) -> [(id: WindowID, lit: Bool)] {
        bar.view.parts.compactMap { if case .icon(let id, _, let lit) = $0 { (id, lit) } else { nil } }
    }

    @Test func iconsStayInPlaceAndOnlyTheHighlightMoves() {
        _ = NSApplication.shared
        var model = WindowModel()
        for id: WindowID in [10, 11, 12] { model.add(id, to: 1, floating: false, at: .bottom) }
        let bar = MenuBar()
        for expected: WindowID in [10, 11, 12, 10] {
            bar.show(model, icon: { _ in nil }, name: { "\($0)" })
            #expect(icons(bar).map(\.id) == [10, 11, 12])
            #expect(icons(bar).filter(\.lit).map(\.id) == [expected])
            model.press(1)
        }
    }

    @Test func theCurrentWindowIsAlwaysAmongTheIcons() {
        _ = NSApplication.shared
        var model = WindowModel()
        for id: WindowID in 1...12 { model.add(id, to: 1, floating: false, at: .bottom) }
        let bar = MenuBar()
        for expected: WindowID in 1...12 {
            bar.show(model, icon: { _ in nil }, name: { "\($0)" })
            #expect(icons(bar).count == 7)
            #expect(icons(bar).filter(\.lit).map(\.id) == [expected])
            model.press(1)
        }
    }

    @Test func longStacksAreShortened() {
        _ = NSApplication.shared
        var model = WindowModel()
        for id: WindowID in 1...12 { model.add(id, to: 1, floating: false, at: .bottom) }
        let bar = MenuBar()
        bar.show(model, icon: { _ in nil }, name: { "\($0)" })
        guard case .more(5) = bar.view.parts.last else { Issue.record("expected +5"); return }
    }

    @Test func workspaceTenIsShownLast() {
        _ = NSApplication.shared
        var model = WindowModel()
        model.add(1, to: 9, floating: false, at: .top)
        model.add(2, to: 1, floating: false, at: .top)
        model.go(to: 1)
        model.move(2, to: 10)
        model.go(to: 10)
        #expect(model.current == 10)
        let bar = MenuBar()
        var numbers: [Int] = []
        bar.onNumber = { numbers.append($0) }
        bar.show(model, icon: { _ in nil }, name: { "\($0)" })
        clickAll(bar.view)
        #expect(numbers == [9, 10])
    }

    /// What the item shows, as text: numbers, * for the current window, o for others, +n.
    private func shown(_ bar: MenuBar) -> String {
        bar.view.parts.map {
            switch $0 {
            case .number(let number, _): "\(number)"
            case .icon(_, _, let lit): lit ? "*" : "o"
            case .more(let count): "+\(count)"
            case .text(let text): text
            }
        }.joined(separator: " ")
    }

    @Test func theItemGetsNarrowerWhenRoomIsTight() {
        _ = NSApplication.shared
        var model = WindowModel()
        for id: WindowID in 1...5 { model.add(id, to: 3, floating: false, at: .bottom) }
        model.add(20, to: 1, floating: false, at: .top)
        model.add(21, to: 4, floating: false, at: .top)
        model.go(to: 3)
        let bar = MenuBar()
        bar.show(model, icon: { _ in nil }, name: { "\($0)" })
        #expect(shown(bar) == "1 3 * o o o o 4")
        bar.limit = 150
        #expect(shown(bar) == "1 3 * o o +2 4")
        bar.limit = 110
        #expect(shown(bar) == "3 * o o +2")
        bar.limit = 0
        #expect(shown(bar) == "3")
        bar.limit = .infinity
        #expect(shown(bar) == "1 3 * o o o o 4")
    }

    @Test(arguments: Array(stride(from: 26.0, through: 260, by: 9)))
    func theItemNeverExceedsTheRoomAndKeepsTheCurrentWindow(limit: Double) {
        _ = NSApplication.shared
        var model = WindowModel()
        for id: WindowID in 1...9 { model.add(id, to: 10, floating: false, at: .bottom) }
        for number in 1...9 { model.add(WindowID(100 + number), to: number, floating: false, at: .top) }
        model.go(to: 10)
        let bar = MenuBar()
        bar.limit = limit
        for _ in 0..<9 {
            bar.show(model, icon: { _ in nil }, name: { "\($0)" })
            #expect(bar.view.width <= max(limit, 33))
            #expect(icons(bar).isEmpty || icons(bar).filter(\.lit).count == 1)
            model.press(10)
        }
    }

    @Test func roomIsMeasuredFromTheNotch() {
        #expect(MenuBar.room(upTo: 1161, margins: 14, notchEnd: 960) == 164)
        #expect(MenuBar.room(upTo: 970, margins: 14, notchEnd: 960) == 1)
        #expect(MenuBar.room(upTo: 1161, margins: 14, notchEnd: nil) == .infinity)
    }

    @Test func theOtherDisplaysWorkspaceIsOutlined() {
        _ = NSApplication.shared
        var model = WindowModel()
        model.add(1, to: 1, floating: false, at: .top)
        model.add(2, to: 3, floating: false, at: .top)
        model.go(to: 3)
        func styles() -> [Int: IndicatorView.NumberStyle] {
            let bar = MenuBar()
            bar.show(model, icon: { _ in nil }, name: { "\($0)" })
            return Dictionary(uniqueKeysWithValues: bar.view.parts.compactMap {
                if case .number(let number, let style) = $0 { (number, style) } else { nil }
            })
        }
        #expect(styles() == [1: .hidden, 3: .current])
        model.displays.setHomes([10: 2])
        model.displays.connect(count: 2)
        #expect(styles() == [1: .hidden, 3: .current, 10: .showing]) // even while it is empty
    }
}

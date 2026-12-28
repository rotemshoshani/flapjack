import CoreGraphics

/// A spot just past one of a screen's bottom corners, where windows go to hide. macOS keeps about
/// a point of them on the screen.
public struct HidingSpot: Equatable, Sendable {
    public var screen: CGRect
    public var side: Side

    public init(screen: CGRect, side: Side) {
        self.screen = screen
        self.side = side
    }

    /// Where the top left of a window of this width goes.
    public func origin(width: Double) -> CGPoint {
        CGPoint(x: side == .right ? screen.maxX - 1 : screen.minX + 1 - width, y: screen.maxY - 1)
    }

    /// Whether a window has been pulled back into view.
    public func isOut(_ frame: CGRect) -> Bool {
        side == .right ? frame.minX < screen.maxX - 61 : frame.maxX > screen.minX + 61
    }
}

public enum Layout {
    /// The bottom corner where hidden windows show least on the other displays.
    public static func hidingSpot(on screen: CGRect, others: [CGRect]) -> HidingSpot {
        func showing(_ side: Side) -> Double {
            let spot = HidingSpot(screen: screen, side: side)
            // macOS does not let a title bar go all the way down: windows stay up to 64 points higher.
            let window = CGRect(origin: spot.origin(width: screen.width), size: screen.size)
                .offsetBy(dx: 0, dy: -70)
            return others.map { $0.intersection(window) }.filter { !$0.isNull }.reduce(0) { $0 + $1.width * $1.height }
        }
        return HidingSpot(screen: screen, side: showing(.left) < showing(.right) ? .left : .right)
    }

    /// A window in the middle of the screen, sized in percent of it. Without a percent it keeps its own size.
    public static func centered(_ size: CGSize, width: Int?, height: Int?, in area: CGRect) -> CGRect {
        let width = (width.map { area.width * Double($0) / 100 } ?? min(size.width, area.width)).rounded()
        let height = (height.map { area.height * Double($0) / 100 } ?? min(size.height, area.height)).rounded()
        return CGRect(
            x: (area.midX - width / 2).rounded(), y: (area.midY - height / 2).rounded(), width: width, height: height
        )
    }

    /// The two halves. If a window refuses to get as narrow as its half, the divider gives way,
    /// so the windows do not overlap unless the two minimums cannot both fit.
    public static func halves(
        of area: CGRect, ratio: Double, minLeft: Double = 0, minRight: Double = 0
    ) -> (left: CGRect, right: CGRect) {
        let usable = area.width
        var left = (usable * ratio).rounded()
        if minLeft + minRight <= usable {
            left = min(max(left, minLeft), usable - minRight)
        }
        // When both minimums cannot fit, each window still touches its own screen edge.
        let leftWidth = max(left, minLeft)
        let rightWidth = max(usable - left, minRight)
        return (
            CGRect(x: area.minX, y: area.minY, width: leftWidth, height: area.height),
            CGRect(x: area.maxX - rightWidth, y: area.minY, width: rightWidth, height: area.height)
        )
    }
}

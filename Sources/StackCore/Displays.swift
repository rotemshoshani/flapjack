/// Which display each workspace lives on. Display 1 is the main one, 2 the next, and so on.
///
/// Nothing here depends on what happened before, except a trade. So connecting and disconnecting
/// displays needs no bookkeeping: a workspace whose display is gone simply lives on the main one.
public struct Displays: Equatable, Sendable {
    /// A workspace of the main display that is visiting another one.
    struct Trade: Equatable, Sendable {
        var guest: Int
        var display: Int
        /// The workspace that went to the main display in exchange, if there was one.
        var host: Int?
    }

    public private(set) var count = 1
    /// From the config. Workspaces that are not listed live on the main display.
    public private(set) var homes: [Int: Int] = [:]
    var trade: Trade?

    public init() {}

    public func display(of workspace: Int) -> Int {
        if let trade {
            if workspace == trade.guest { return trade.display }
            if workspace == trade.host { return 1 }
        }
        let home = homes[workspace] ?? 1
        return home <= count ? home : 1
    }

    /// Displays were connected or disconnected. This ends a trade, so you always start clean.
    public mutating func connect(count: Int) {
        self.count = max(1, count)
        trade = nil
    }

    public mutating func setHomes(_ homes: [Int: Int]) {
        guard homes != self.homes else { return }
        self.homes = homes
        trade = nil
    }
}

/// The settings file: a small, strict subset of TOML.
public struct Config: Equatable, Sendable {
    public struct Rule: Equatable, Sendable {
        /// App name or bundle identifier, compared without regard to case.
        public var app: String
        /// true = always float, false = always stack, nil = decide from the window.
        public var float: Bool?
        public var workspace: Int?
        /// The size a floating window opens at, in percent of the screen. nil = the app decides.
        public var width: Int?
        public var height: Int?
    }

    /// A shortcut that opens a new window of an app in the current workspace.
    public struct Key: Equatable, Sendable {
        /// "a" to "z", or "enter".
        public var key: String
        public var shift: Bool
        /// Bundle identifier.
        public var newWindow: String
    }

    /// Two apps whose windows count as one, side by side. Bundle identifiers.
    public struct Pair: Equatable, Sendable {
        public var left: String
        public var right: String

        public func side(of bundleID: String?) -> Side? {
            guard let id = bundleID?.lowercased() else { return nil }
            return id == left.lowercased() ? .left : id == right.lowercased() ? .right : nil
        }
    }

    public struct Problem: Error, Equatable, CustomStringConvertible {
        public var line: Int
        public var message: String
        public var description: String { "Line \(line): \(message)" }
    }

    public var rules: [Rule] = []
    /// Workspaces that live on another display than the main one.
    public var homes: [Int: Int] = [:]
    public var keys: [Key] = []
    public var pairs: [Pair] = []
    /// Cmd + Shift + left/right moves the divider while split.
    public var dividerKeys = false
    /// A shell command to run each time Flapjack starts.
    public var atStart: String?

    public init() {}

    /// All matching rules merged; a later rule wins over an earlier one.
    public func rule(name: String?, bundleID: String?) -> Rule {
        var merged = Rule(app: bundleID ?? name ?? "")
        for rule in rules {
            let app = rule.app.lowercased()
            guard app == name?.lowercased() || app == bundleID?.lowercased() else { continue }
            merged.float = rule.float ?? merged.float
            merged.workspace = rule.workspace ?? merged.workspace
            merged.width = rule.width ?? merged.width
            merged.height = rule.height ?? merged.height
        }
        return merged
    }

    public init(toml: String) throws {
        enum Section { case top, rule, key, workspace, pair }
        var section = Section.top, sectionLine = 0
        var workspace: Int?, display: Int?

        func finishSection() throws {
            switch section {
            case .top: break
            case .rule:
                if rules.last!.app.isEmpty { throw Problem(line: sectionLine, message: "this rule needs an app") }
            case .workspace:
                guard let workspace, let display else {
                    throw Problem(line: sectionLine, message: "this workspace needs a number and a display")
                }
                if homes.updateValue(display, forKey: workspace) != nil {
                    throw Problem(line: sectionLine, message: "workspace \(workspace) is listed twice")
                }
                if WindowModel.workspaceNumbers.allSatisfy({ homes[$0] ?? 1 != 1 }) {
                    throw Problem(line: sectionLine, message: "display 1 needs at least one workspace")
                }
            case .key:
                if keys.last!.key.isEmpty { throw Problem(line: sectionLine, message: "this key needs a press") }
                if keys.last!.newWindow.isEmpty { throw Problem(line: sectionLine, message: "this key needs a new_window") }
            case .pair:
                let pair = pairs.last!
                if pair.left.isEmpty || pair.right.isEmpty {
                    throw Problem(line: sectionLine, message: "this pair needs a left and a right")
                }
                if pair.left.lowercased() == pair.right.lowercased() {
                    throw Problem(line: sectionLine, message: "a pair needs two different apps")
                }
                if let app = [pair.left, pair.right].first(where: { app in pairs.dropLast().contains { $0.side(of: app) != nil } }) {
                    throw Problem(line: sectionLine, message: "\(app) is already in a pair")
                }
            }
        }

        for (index, raw) in toml.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let number = index + 1
            let line = Self.trim(Self.withoutComment(raw))
            if line.isEmpty { continue }

            if line.hasPrefix("[") {
                try finishSection()
                switch line {
                case "[[rule]]":
                    section = .rule
                    rules.append(Rule(app: ""))
                case "[[key]]":
                    section = .key
                    keys.append(Key(key: "", shift: false, newWindow: ""))
                case "[[workspace]]":
                    section = .workspace
                    (workspace, display) = (nil, nil)
                case "[[pair]]":
                    section = .pair
                    pairs.append(Pair(left: "", right: ""))
                default: throw Problem(line: number, message: "expected [[rule]], [[workspace]], [[key]] or [[pair]], found \(line)")
                }
                sectionLine = number
                continue
            }

            guard let equals = line.firstIndex(of: "=") else {
                throw Problem(line: number, message: "expected name = value")
            }
            let key = Self.trim(line[..<equals])
            let value = try Self.value(Self.trim(line[line.index(after: equals)...]), line: number)

            switch (section, key, value) {
            case (.rule, "app", .string(let app)): rules[rules.count - 1].app = app
            case (.rule, "float", .bool(let float)): rules[rules.count - 1].float = float
            case (.rule, "workspace", .int(let workspace)):
                guard WindowModel.workspaceNumbers.contains(workspace) else {
                    throw Problem(line: number, message: "workspace must be 1 to 10")
                }
                rules[rules.count - 1].workspace = workspace
            case (.rule, "width", .int(let percent)) where Self.percents.contains(percent): rules[rules.count - 1].width = percent
            case (.rule, "height", .int(let percent)) where Self.percents.contains(percent): rules[rules.count - 1].height = percent
            case (.rule, "width", _), (.rule, "height", _):
                throw Problem(line: number, message: "\(key) must be a number, 10 to 100: percent of the screen")
            case (.workspace, "number", .int(let value)) where WindowModel.workspaceNumbers.contains(value): workspace = value
            case (.workspace, "display", .int(let value)) where value >= 1: display = value
            case (.workspace, "number", _): throw Problem(line: number, message: "number must be 1 to 10")
            case (.workspace, "display", _): throw Problem(line: number, message: "display must be 1 or more; 1 is the main one")
            case (.top, "divider_keys", .bool(let on)): dividerKeys = on
            case (.top, "at_start", .string(let command)): atStart = command.isEmpty ? nil : command
            case (.key, "press", .string(let press)):
                var parts = press.lowercased().split(separator: "+").map(Self.trim)
                let name = parts.popLast() ?? ""
                let isKey = name == "enter" || (name.count == 1 && ("a"..."z").contains(name))
                guard isKey, parts == ["cmd"] || parts == ["cmd", "shift"] else {
                    throw Problem(line: number, message: "press must look like cmd+f, cmd+shift+f or cmd+enter")
                }
                keys[keys.count - 1].key = name
                keys[keys.count - 1].shift = parts.count == 2
            case (.key, "new_window", .string(let app)): keys[keys.count - 1].newWindow = app
            case (.pair, "left", .string(let app)): pairs[pairs.count - 1].left = app
            case (.pair, "right", .string(let app)): pairs[pairs.count - 1].right = app
            case (.pair, "left", _), (.pair, "right", _), (.top, "at_start", _), (.rule, "app", _), (.key, "press", _), (.key, "new_window", _):
                throw Problem(line: number, message: "\(key) must be text in quotes")
            case (.rule, "float", _), (.top, "divider_keys", _):
                throw Problem(line: number, message: "\(key) must be true or false")
            case (.rule, "workspace", _): throw Problem(line: number, message: "workspace must be a number, 1 to 10")
            default: throw Problem(line: number, message: "unknown setting \(key)")
            }
        }
        try finishSection()
    }

    private static let percents = 10...100

    private enum Value { case string(String), int(Int), bool(Bool) }

    private static func value(_ text: String, line: Int) throws -> Value {
        if text == "true" { return .bool(true) }
        if text == "false" { return .bool(false) }
        if let int = Int(text) { return .int(int) }
        if let quote = text.first, quote == "\"" || quote == "'", text.count >= 2, text.last == quote {
            let inner = text.dropFirst().dropLast()
            if !inner.contains(quote) { return .string(String(inner)) }
        }
        throw Problem(line: line, message: "cannot read the value \(text)")
    }

    private static func withoutComment(_ line: Substring) -> Substring {
        var quote: Character?
        for index in line.indices {
            let c = line[index]
            if let open = quote {
                if c == open { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
            } else if c == "#" {
                return line[..<index]
            }
        }
        return line
    }

    private static func trim(_ text: some StringProtocol) -> String {
        var text = Substring(text)
        while let c = text.first, c.isWhitespace { text.removeFirst() }
        while let c = text.last, c.isWhitespace { text.removeLast() }
        return String(text)
    }
}

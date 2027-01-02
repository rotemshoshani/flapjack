import CoreGraphics
import Testing
@testable import StackCore

@Suite struct ConfigTests {
    @Test func readsRules() throws {
        let config = try Config(toml: """
        divider_keys = true  # optional

        [[rule]]
        app = "com.apple.finder"
        float = true

        [[rule]]
        app = 'C# Editor'   # a hash inside quotes is not a comment
        workspace = 3
        """)
        #expect(config.dividerKeys)
        #expect(config.rule(name: "Finder", bundleID: "com.apple.Finder").float == true)
        #expect(config.rule(name: "c# editor", bundleID: nil).workspace == 3)
        #expect(config.rule(name: "Slack", bundleID: nil).workspace == nil)
    }

    @Test func readsSizes() throws {
        let config = try Config(toml: "[[rule]]\napp = \"Finder\"\nwidth = 70\nheight = 75\n[[rule]]\napp = \"Finder\"\nwidth = 60")
        #expect(config.rule(name: "Finder", bundleID: nil).width == 60)
        #expect(config.rule(name: "Finder", bundleID: nil).height == 75)
        #expect(config.rule(name: "Slack", bundleID: nil).width == nil)
    }

    @Test func centersInPercentOfTheScreen() {
        let area = CGRect(x: 100, y: 40, width: 1000, height: 800), size = CGSize(width: 300, height: 200)
        #expect(Layout.centered(size, width: 70, height: 75, in: area) == CGRect(x: 250, y: 140, width: 700, height: 600))
        #expect(Layout.centered(size, width: 50, height: nil, in: area) == CGRect(x: 350, y: 340, width: 500, height: 200))
        #expect(Layout.centered(size, width: 100, height: 100, in: area) == area)
    }

    @Test func readsTheStartCommand() throws {
        #expect(try Config(toml: "at_start = \"borders width=4.0 # x\" # why").atStart == "borders width=4.0 # x")
        #expect(try Config(toml: "at_start = \"\"").atStart == nil)
        #expect(throws: Config.Problem.self) { try Config(toml: "at_start = 3") }
    }

    @Test func readsKeys() throws {
        let config = try Config(toml: """
        [[key]]
        press = "cmd+enter"
        new_window = "com.cmuxterm.app"
        [[rule]]
        app = "Finder"
        [[key]]
        press = "Cmd + Shift + F"
        new_window = "com.apple.finder"
        """)
        #expect(config.keys == [
            .init(key: "enter", shift: false, newWindow: "com.cmuxterm.app"),
            .init(key: "f", shift: true, newWindow: "com.apple.finder"),
        ])
        #expect(config.rules.count == 1)
    }

    @Test func readsPairs() throws {
        let config = try Config(toml: "[[pair]]\nleft = \"a.Chat\"\nright = \"b.tasks\"\n[[rule]]\napp = \"x\"")
        #expect(config.pairs == [.init(left: "a.Chat", right: "b.tasks")])
        #expect(config.pairs[0].side(of: "A.chat") == .left && config.pairs[0].side(of: "b.tasks") == .right)
        #expect(config.pairs[0].side(of: "c") == nil && config.pairs[0].side(of: nil) == nil)
    }

    @Test func readsWorkspaces() throws {
        #expect(try Config(toml: "[[workspace]]\nnumber = 10\ndisplay = 2").homes == [10: 2])
        #expect(try Config(toml: "").homes.isEmpty)
    }

    @Test func theMainDisplayKeepsAWorkspace() throws {
        let all = (1...10).map { "[[workspace]]\nnumber = \($0)\ndisplay = 2" }
        #expect(throws: Config.Problem.self) { try Config(toml: all.joined(separator: "\n")) }
        #expect(try Config(toml: all.dropLast().joined(separator: "\n")).homes.count == 9)
    }

    @Test(arguments: [
        ("[[workspace]]\nnumber = 10", 1, "needs a number and a display"),
        ("[[workspace]]\ndisplay = 2", 1, "needs a number and a display"),
        ("[[workspace]]\nnumber = 0\ndisplay = 2", 2, "1 to 10"),
        ("[[workspace]]\nnumber = 10\ndisplay = \"left\"", 3, "1 or more"),
        ("[[workspace]]\nnumber = 10\ndisplay = 2\n[[workspace]]\nnumber = 10\ndisplay = 3", 4, "listed twice"),
        ("[[rule]]\nfloat = true", 1, "needs an app"),
        ("[[rule]]\napp = \"Slack\"\nworkspace = 11", 3, "1 to 10"),
        ("[[rule]]\napp = \"Slack\"\nwidth = 5", 3, "10 to 100"),
        ("[[rule]]\napp = \"Slack\"\nheight = \"big\"", 3, "10 to 100"),
        ("[[rule]]\napp = Slack", 2, "cannot read"),
        ("[[rule]]\napp = \"Slack\"\nfloat = 1", 3, "true or false"),
        ("flaot = true", 1, "unknown setting"),
        ("hello", 1, "name = value"),
        ("[rules]", 1, "[[rule]]"),
        ("[[key]]\npress = \"cmd+f\"", 1, "needs a new_window"),
        ("[[key]]\nnew_window = \"x\"", 1, "needs a press"),
        ("[[key]]\npress = \"f\"", 2, "must look like"),
        ("[[key]]\npress = \"cmd+7\"", 2, "must look like"),
        ("[[pair]]\nleft = \"a\"", 1, "needs a left and a right"),
        ("[[pair]]\nleft = \"a\"\nright = \"A\"", 1, "two different apps"),
        ("[[pair]]\nleft = \"a\"\nright = 3", 3, "text in quotes"),
        ("[[pair]]\nleft = \"a\"\nright = \"b\"\n[[pair]]\nleft = \"c\"\nright = \"B\"", 4, "already in a pair"),
        ("[[key]]\napp = \"x\"", 2, "unknown setting"),
    ])
    func explainsMistakes(toml: String, line: Int, words: String) {
        do {
            _ = try Config(toml: toml)
            Issue.record("should have failed")
        } catch let problem as Config.Problem {
            #expect(problem.line == line)
            #expect(problem.message.contains(words))
        } catch { Issue.record("\(error)") }
    }
}

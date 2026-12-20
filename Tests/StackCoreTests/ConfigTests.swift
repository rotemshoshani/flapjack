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

    @Test(arguments: [
        ("[[rule]]\nfloat = true", 1, "needs an app"),
        ("[[rule]]\napp = \"Slack\"\nworkspace = 11", 3, "1 to 10"),
        ("[[rule]]\napp = Slack", 2, "cannot read"),
        ("[[rule]]\napp = \"Slack\"\nfloat = 1", 3, "true or false"),
        ("flaot = true", 1, "unknown setting"),
        ("hello", 1, "name = value"),
        ("[rules]", 1, "[[rule]]"),
        ("[[key]]\npress = \"cmd+f\"", 1, "needs a new_window"),
        ("[[key]]\nnew_window = \"x\"", 1, "needs a press"),
        ("[[key]]\npress = \"f\"", 2, "must look like"),
        ("[[key]]\npress = \"cmd+7\"", 2, "must look like"),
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

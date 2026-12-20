import StackCore
import Testing

struct SettingsWindowTests {
    @Test(arguments: ["Settings", "settings", "Preferences…", "T3 Code Settings", "Settings – T3 Code", "T3 Code: Preferences"])
    func settings(_ title: String) { #expect(isSettingsTitle(title, app: "T3 Code")) }

    @Test(arguments: ["", "T3 Code", "Settings — my-project", "settings.json", "Project Settings", "T3 Settings", "Notes on settings"])
    func notSettings(_ title: String) { #expect(!isSettingsTitle(title, app: "T3 Code")) }
}

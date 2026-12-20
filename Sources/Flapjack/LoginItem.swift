import ServiceManagement

/// Starting at login, through the same list as System Settings > General > Login Items.
enum LoginItem {
    static var isOn: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ on: Bool) throws {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }

    static var state: String {
        switch SMAppService.mainApp.status {
        case .enabled: "on"
        case .requiresApproval: "waiting for approval in System Settings > General > Login Items"
        default: "off"
        }
    }

    /// `Flapjack --start-at-login on|off|status`, for the install script. Returns the exit code.
    static func run(_ argument: String) -> Int32 {
        do {
            if argument != "status" { try set(argument == "on") }
            print("Start at login: \(state)")
            return 0
        } catch {
            print("Start at login: \(error.localizedDescription)")
            return 1
        }
    }
}

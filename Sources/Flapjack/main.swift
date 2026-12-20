import AppKit
import ApplicationServices
import StackCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let manager = WindowManager()
    private let menuBar = MenuBar()
    private var configFile: ConfigFile?
    private var hotkeys: Hotkeys?
    private var config = Config()
    private var signals: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        menuBar.onNumber = { [manager] in manager.go(to: $0) }
        menuBar.onIcon = { [manager] in manager.focus($0) }
        menuBar.onOpenConfig = { NSWorkspace.shared.open(ConfigFile.url) }
        menuBar.onNotice = {
            if !AXIsProcessTrusted() {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
            }
        }
        configFile = ConfigFile { [weak self] result in self?.configLoaded(result) }

        // Quitting by a signal still has to bring the hidden windows back.
        for number in [SIGTERM, SIGINT, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signals.append(source)
        }

        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
        startWhenPossible()
    }

    /// Window managers to wait for. Deck is what Flapjack used to be called.
    private static let others = ["bobko.aerospace": "AeroSpace", "local.deck.windowmanager": "Deck"]

    private func startWhenPossible() {
        if !AXIsProcessTrusted() {
            menuBar.notice = ("Flapjack: allow Accessibility", "Turn Flapjack on in System Settings > Privacy & Security > Accessibility")
        } else if let other = Self.others.first(where: { !NSRunningApplication.runningApplications(withBundleIdentifier: $0.key).isEmpty }) {
            menuBar.notice = ("Flapjack: quit \(other.value)", "Two window managers would fight. Flapjack starts when \(other.value) quits.")
            Log.write("waiting for \(other.value) to quit")
        } else {
            return start()
        }
        after(1) { [weak self] in self?.startWhenPossible() }
    }

    private func start() {
        Log.write("starting")
        menuBar.notice = nil
        let hotkeys = Hotkeys(manager)
        self.hotkeys = hotkeys
        manager.onChange = { [weak self] in
            guard let self else { return }
            hotkeys.update()
            menuBar.hotkeyFailures = hotkeys.failures
            menuBar.show(manager.model, icon: manager.icon, name: manager.name)
        }
        manager.start(config: config)
        config.atStart.map(run)
    }

    private func run(_ command: String) {
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
        shell.arguments = ["-c", command]
        shell.standardOutput = FileHandle.nullDevice
        shell.standardError = FileHandle.nullDevice
        do { try shell.run() } catch { Log.write("at_start failed: \(error)") }
    }

    private func configLoaded(_ result: Result<Config, Config.Problem>) {
        switch result {
        case .success(let new):
            config = new
            menuBar.configProblem = nil
            if hotkeys != nil { manager.reload(new) }
        case .failure(let problem):
            menuBar.configProblem = problem.description // keep using the last good one
        }
        Log.write("config: \(result)")
    }

    func applicationWillTerminate(_ notification: Notification) {
        if hotkeys != nil { manager.restoreAllWindows() }
    }
}

if let flag = CommandLine.arguments.firstIndex(of: "--start-at-login"), CommandLine.arguments.count > flag + 1 {
    exit(LoginItem.run(CommandLine.arguments[flag + 1]))
}

if let flag = CommandLine.arguments.firstIndex(of: "--log"), CommandLine.arguments.count > flag + 1 {
    let path = CommandLine.arguments[flag + 1]
    FileManager.default.createFile(atPath: path, contents: nil)
    Log.file = FileHandle(forWritingAtPath: path)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()

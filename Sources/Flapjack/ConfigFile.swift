import AppKit
import StackCore

/// Loads ~/.config/flapjack/config.toml and reloads it as soon as it is saved.
final class ConfigFile {
    static let url = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".config/flapjack/config.toml")

    static let starter = """
    # Flapjack settings. Saving this file applies it right away.
    #
    # Each [[rule]] names an app, by name or bundle identifier, and can set:
    #   float = true       always open floating
    #   float = false      always open in the stack
    #   workspace = 3      always open in that workspace
    #   width = 70         size when it opens floating, in percent of the screen
    #   height = 75        (the window is centered)

    # While split, let Cmd+Shift+Left/Right move the divider.
    divider_keys = false

    # A command to run each time Flapjack starts.
    # at_start = "/opt/homebrew/bin/borders width=4.0"

    [[rule]]
    app = "com.apple.finder"
    float = true

    # [[rule]]
    # app = "Slack"
    # workspace = 3

    # A [[pair]] names two apps, by bundle identifier, that count as one window while both are
    # open: side by side, and one stop on the way through the workspace. Cmd+\\ on either of them
    # separates or rejoins the two.
    # [[pair]]
    # left = "com.apple.mail"
    # right = "com.apple.iCal"

    # Each [[key]] opens a new window of an app in the workspace you are in.
    [[key]]
    press = "cmd+f"
    new_window = "com.apple.finder"

    """

    private let onLoad: (Result<Config, Config.Problem>) -> Void
    private var watchers: [DispatchSourceFileSystemObject] = []
    private var lastText: String?

    init(onLoad: @escaping (Result<Config, Config.Problem>) -> Void) {
        self.onLoad = onLoad
        if !FileManager.default.fileExists(atPath: Self.url.path) {
            try? FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Self.starter.write(to: Self.url, atomically: true, encoding: .utf8)
        }
        watch()
        load()
    }

    private func load() {
        guard let text = try? String(contentsOf: Self.url, encoding: .utf8), text != lastText else { return }
        lastText = text
        do { onLoad(.success(try Config(toml: text))) }
        catch let problem as Config.Problem { onLoad(.failure(problem)) }
        catch {}
    }

    /// Editors either write into the file or swap a new one in, so watch the file and its folder.
    /// The real location is used, in case the config is a link into a dotfiles folder.
    private func watch() {
        watchers.forEach { $0.cancel() }
        let file = Self.url.resolvingSymlinksInPath()
        let paths = Set([file.path, file.deletingLastPathComponent().path, Self.url.deletingLastPathComponent().path])
        watchers = paths.compactMap { path in
            let descriptor = open(path, O_EVTONLY)
            guard descriptor >= 0 else { return nil }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: descriptor, eventMask: [.write, .extend, .rename, .delete], queue: .main)
            source.setEventHandler { [weak self] in
                after(0.05) {
                    self?.watch()
                    self?.load()
                }
            }
            source.setCancelHandler { close(descriptor) }
            source.resume()
            return source
        }
    }
}

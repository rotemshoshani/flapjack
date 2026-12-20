/// Whether a title is one that only a settings window has: "Settings", "Mail Settings",
/// "Settings – Mail". A longer title that merely contains the word does not count.
public func isSettingsTitle(_ title: String, app: String) -> Bool {
    func words(_ text: String) -> [String] {
        text.lowercased()
            .split { $0.isWhitespace || "-–—:|….".contains($0) }
            .map(String.init)
    }
    var rest = words(title)
    guard let at = rest.firstIndex(where: { $0 == "settings" || $0 == "preferences" }) else { return false }
    rest.remove(at: at)
    return rest.isEmpty || rest == words(app)
}

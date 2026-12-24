import AppKit
import Carbon.HIToolbox
import StackCore

/// Global hotkeys. These only claim the exact combinations registered, so no other typing
/// passes through this app and no Input Monitoring permission is needed.
final class Hotkeys {
    /// How long to hold the number before it starts stepping, and how fast it steps.
    private static let holdDelay = 0.4, holdInterval = 0.3

    private let manager: WindowManager
    private var registered: [UInt32: EventHotKeyRef] = [:]
    private var actions: [UInt32: () -> Void] = [:]
    private var nextID: UInt32 = 1
    private var splitKeys: [UInt32] = []
    private var configKeys: [UInt32] = []
    private var tradeKey: UInt32?
    private var appliedKeys: [Config.Key] = []
    private var hold: Timer?
    private var cmdWatch: Timer?
    private var failed: [UInt32: String] = [:]
    /// Combinations another app already holds.
    var failures: [String] { failed.sorted { $0.key < $1.key }.map(\.value) }

    /// In workspace order: the 0 key is workspace 10.
    private static let digits = [
        kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9,
        kVK_ANSI_0,
    ]

    init(_ manager: WindowManager) {
        self.manager = manager
        var events = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            var key = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
            let hotkeys = Unmanaged<Hotkeys>.fromOpaque(context!).takeUnretainedValue()
            if GetEventKind(event) == UInt32(kEventHotKeyPressed) {
                hotkeys.actions[key.id]?()
            } else {
                hotkeys.stopHold()
            }
            return noErr
        }, 2, &events, Unmanaged.passUnretained(self).toOpaque(), nil)

        for (index, key) in Self.digits.enumerated() {
            let number = index + 1
            register(key, cmdKey, "Cmd+\(number % 10)") { [weak self] in self?.pressed(number) }
            register(key, cmdKey | shiftKey, "Cmd+Shift+\(number % 10)") { manager.moveFocused(to: number) }
        }
        register(kVK_ANSI_Q, cmdKey, "Cmd+Q") { manager.closeFocused() }
        register(kVK_ANSI_Backslash, cmdKey, "Cmd+\\") { manager.toggleSplit() }
        register(kVK_ANSI_Backslash, cmdKey | shiftKey, "Cmd+Shift+\\") { manager.toggleFloat() }
    }

    func update() {
        updateSplitKeys()
        updateTradeKey()
        updateConfigKeys()
    }

    /// With one display there is nothing to trade places with, so apps keep the key.
    private func updateTradeKey() {
        let isWanted = manager.model.displays.count > 1
        guard isWanted != (tradeKey != nil) else { return }
        tradeKey.map(unregister)
        let manager = manager
        tradeKey = isWanted ? register(kVK_ANSI_Backslash, cmdKey | controlKey, "Cmd+Ctrl+\\") { manager.trade() } : nil
    }

    private static let letters = [
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F,
        "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L,
        "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R,
        "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
        "y": kVK_ANSI_Y, "z": kVK_ANSI_Z, "enter": kVK_Return,
    ]

    private func updateConfigKeys() {
        let wanted = manager.config.keys
        guard wanted != appliedKeys else { return }
        configKeys.forEach(unregister)
        appliedKeys = wanted
        let manager = manager
        configKeys = wanted.compactMap { key in
            guard let code = Self.letters[key.key] else { return nil }
            return register(code, key.shift ? cmdKey | shiftKey : cmdKey,
                            "Cmd+\(key.shift ? "Shift+" : "")\(key.key.capitalized)") { manager.newWindow(of: key.newWindow) }
        }
    }

    /// Arrow keys belong to apps except while the current workspace is split.
    private func updateSplitKeys() {
        let isSplit = manager.model.currentWorkspace.split != nil
        let wanted = isSplit ? (manager.config.dividerKeys ? 4 : 2) : 0
        guard wanted != splitKeys.count else { return }
        splitKeys.forEach(unregister)
        splitKeys = []
        guard isSplit else { return }
        let manager = manager
        for (key, side) in [(kVK_LeftArrow, Side.left), (kVK_RightArrow, .right)] {
            splitKeys.append(register(key, cmdKey, "Cmd+\(side)") { manager.focusSide(side) })
            if manager.config.dividerKeys {
                splitKeys.append(register(key, cmdKey | shiftKey, "Cmd+Shift+\(side)") { manager.nudgeDivider(side) })
            }
        }
    }

    @discardableResult
    private func register(_ key: Int, _ modifiers: Int, _ name: String, _ action: @escaping () -> Void) -> UInt32 {
        let id = nextID
        nextID += 1
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(key), UInt32(modifiers), EventHotKeyID(signature: 0x464C_4150, id: id),
                                         GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref {
            registered[id] = ref
            actions[id] = action
        } else {
            failed[id] = name
            Log.write("could not register \(name): \(status)")
        }
        return id
    }

    private func unregister(_ id: UInt32) {
        registered.removeValue(forKey: id).map { _ = UnregisterEventHotKey($0) }
        actions[id] = nil
        failed[id] = nil
    }

    // MARK: Stepping through the stack

    private func pressed(_ number: Int) {
        stopHold()
        guard manager.press(number) else { return }
        watchCmd()
        hold = Timer.scheduledTimer(withTimeInterval: Self.holdDelay, repeats: false) { [weak self] _ in
            self?.manager.press(number)
            self?.hold = Timer.scheduledTimer(withTimeInterval: Self.holdInterval, repeats: true) { _ in
                self?.manager.press(number)
            }
        }
    }

    private func stopHold() {
        hold?.invalidate()
        hold = nil
    }

    /// Only watched from a step until Cmd is let go.
    private func watchCmd() {
        guard cmdWatch == nil else { return }
        cmdWatch = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { [weak self] timer in
            guard let self, !CGEventSource.flagsState(.combinedSessionState).contains(.maskCommand) else { return }
            timer.invalidate()
            cmdWatch = nil
            stopHold()
            manager.endStepping()
        }
    }
}

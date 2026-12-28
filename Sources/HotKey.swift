import AppKit
import Carbon

enum HotKeyStatus: Equatable {
    case active(shortcut: String)
    case fallback(shortcut: String, preferred: String)
    case failed
}

extension Notification.Name {
    static let captureHotKeyStatusDidChange = Notification.Name("CaptureHotKeyStatusDidChange")
}

struct KeyCombo: Equatable {
    let keyCode: UInt32
    let modifiers: UInt32
    let display: String
}

/// Registers one global shortcut, preferring Command-Shift-S. Each candidate is registered
/// with kEventHotKeyExclusive, which returns eventHotKeyExistsErr (-9878) when another
/// process already owns the combination, letting Capture fall back instead of silently
/// sharing the shortcut.
final class HotKeyManager {
    static let preferred = KeyCombo(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(cmdKey | shiftKey), display: "⌘⇧S")

    /// Ordered, all verified against CopySymbolicHotKeys at runtime. Avoids macOS screenshot
    /// shortcuts (⌘⇧3, ⌘⇧4, ⌘⇧5) and every other enabled symbolic hotkey.
    static let candidates: [KeyCombo] = [
        preferred,
        KeyCombo(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(cmdKey | optionKey), display: "⌥⌘S"),
        KeyCombo(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(controlKey | shiftKey), display: "⌃⇧S"),
        KeyCombo(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(controlKey | optionKey), display: "⌃⌥S"),
    ]

    private static let signature = OSType(0x43415054) // "CAPT"
    private static let hotKeyID: UInt32 = 1

    private(set) var status: HotKeyStatus = .failed
    private(set) var activeCombo: KeyCombo?
    var onTrigger: (() -> Void)?

    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?

    var statusMessage: String {
        switch status {
        case .active(let shortcut):
            return "\(shortcut) is registered and ready."
        case .fallback(let shortcut, let preferred):
            return "\(preferred) is in use by another app, so Capture is using \(shortcut)."
        case .failed:
            return "No shortcut could be registered. Use the Capture icon in the menu bar."
        }
    }

    func register() {
        installHandlerIfNeeded()
        guard handlerRef != nil else {
            setStatus(.failed)
            return
        }

        let preferredDisplay = Self.preferred.display
        for combo in Self.candidates {
            if Self.isReservedBySystem(combo) {
                DebugLog.log("Skipping \(combo.display): reserved by a system symbolic hotkey")
                continue
            }

            var ref: EventHotKeyRef?
            let hotKeyID = EventHotKeyID(signature: Self.signature, id: Self.hotKeyID)
            let result = RegisterEventHotKey(
                combo.keyCode,
                combo.modifiers,
                hotKeyID,
                GetApplicationEventTarget(),
                OptionBits(kEventHotKeyExclusive),
                &ref
            )

            if result == noErr, let ref {
                hotKeyRef = ref
                activeCombo = combo
                if combo == Self.preferred {
                    setStatus(.active(shortcut: combo.display))
                } else {
                    setStatus(.fallback(shortcut: combo.display, preferred: preferredDisplay))
                }
                DebugLog.log("Registered global shortcut \(combo.display) (status \(result))")
                return
            }

            DebugLog.log("Shortcut \(combo.display) unavailable (status \(result))")
        }

        setStatus(.failed)
    }

    func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let handlerRef {
            RemoveEventHandler(handlerRef)
            self.handlerRef = nil
        }
        activeCombo = nil
    }

    deinit {
        unregister()
    }

    private func setStatus(_ newStatus: HotKeyStatus) {
        status = newStatus
        if Thread.isMainThread {
            NotificationCenter.default.post(name: .captureHotKeyStatusDidChange, object: self)
        } else {
            DispatchQueue.main.async { [weak self] in
                NotificationCenter.default.post(name: .captureHotKeyStatusDidChange, object: self)
            }
        }
    }

    private func installHandlerIfNeeded() {
        guard handlerRef == nil else { return }
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let userData = Unmanaged.passUnretained(self).toOpaque()
        let result = InstallEventHandler(
            GetApplicationEventTarget(),
            captureHotKeyHandler,
            1,
            &eventType,
            userData,
            &handlerRef
        )
        if result != noErr {
            handlerRef = nil
            DebugLog.log("Could not install hot key event handler (status \(result))")
        }
    }

    fileprivate func fire() {
        onTrigger?()
    }

    /// Symbolic hotkeys (screenshots, Spotlight, Mission Control, ...) are handled outside the
    /// Carbon hot key registry, so RegisterEventHotKey alone would not reveal a clash with them.
    private static func isReservedBySystem(_ combo: KeyCombo) -> Bool {
        var unmanagedArray: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&unmanagedArray) == noErr,
              let rawArray = unmanagedArray?.takeRetainedValue(),
              let entries = rawArray as? [[String: Any]] else {
            return false
        }

        return entries.contains { entry in
            guard let enabled = entry[kHISymbolicHotKeyEnabled as String] as? Bool, enabled,
                  let code = entry[kHISymbolicHotKeyCode as String] as? Int,
                  let modifiers = entry[kHISymbolicHotKeyModifiers as String] as? Int else {
                return false
            }
            // The low 16 bits of the symbolic modifiers use the Carbon modifier mask.
            return code == Int(combo.keyCode) && (modifiers & 0xFFFF) == Int(combo.modifiers)
        }
    }
}

/// C callback for Carbon hot key events. Must be a capture-free closure.
private let captureHotKeyHandler: EventHandlerUPP = { _, event, userData in
    guard let event, let userData else { return noErr }

    var hotKeyID = EventHotKeyID()
    let result = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )

    if result == noErr, hotKeyID.signature == OSType(0x43415054) {
        let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
        DispatchQueue.main.async {
            manager.fire()
        }
    }
    return noErr
}

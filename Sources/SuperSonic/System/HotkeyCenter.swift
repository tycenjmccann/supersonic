// Global shortcuts through Carbon's RegisterEventHotKey: the one way to
// get a system-wide shortcut on macOS that needs no permission and never
// sees any other keystroke. (An event tap would need Accessibility and
// would see every key typed.)
import AppKit
import Carbon.HIToolbox

@MainActor
final class HotkeyCenter {
    private var handlers: [UInt32: () -> Void] = [:]
    private var references: [EventHotKeyRef] = []
    private var eventHandler: EventHandlerRef?
    private var nextID: UInt32 = 1
    /// "SSnc": tells our shortcuts apart from any other in the process.
    private static let signature: OSType = 0x5353_6E63

    /// Registers a shortcut. Returns nil on success, or why it failed in plain words.
    @discardableResult
    func register(_ hotkey: Hotkey, action: @escaping () -> Void) -> String? {
        guard let keyCode = hotkey.keyCode else { return "\(hotkey.display) has no key SuperSonic can register." }
        installHandlerIfNeeded()
        let id = nextID
        nextID += 1
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(
            keyCode, Self.carbonModifiers(hotkey.modifiers), EventHotKeyID(signature: Self.signature, id: id),
            GetApplicationEventTarget(), 0, &reference)
        guard status == noErr, let reference else {
            if status == OSStatus(eventHotKeyExistsErr) {
                return "\(hotkey.display) is already used by another app, so it will not work here."
            }
            return "macOS would not register \(hotkey.display) (error \(status))."
        }
        references.append(reference)
        handlers[id] = action
        return nil
    }

    func unregisterAll() {
        references.forEach { UnregisterEventHotKey($0) }
        references.removeAll()
        handlers.removeAll()
    }

    fileprivate func fire(_ id: UInt32) { handlers[id]?() }

    private func installHandlerIfNeeded() {
        guard eventHandler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        // Carbon calls back on the main thread, with `self` passed through as a plain pointer.
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let event, let userData else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                    MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
                guard status == noErr else { return status }
                let center = Unmanaged<HotkeyCenter>.fromOpaque(userData).takeUnretainedValue()
                MainActor.assumeIsolated { center.fire(hotKeyID.id) }
                return noErr
            }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
    }

    static func carbonModifiers(_ modifiers: Hotkey.Modifiers) -> UInt32 {
        var carbon: UInt32 = 0
        if modifiers.contains(.command) { carbon |= UInt32(cmdKey) }
        if modifiers.contains(.shift) { carbon |= UInt32(shiftKey) }
        if modifiers.contains(.option) { carbon |= UInt32(optionKey) }
        if modifiers.contains(.control) { carbon |= UInt32(controlKey) }
        return carbon
    }
}

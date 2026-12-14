//
//  GlobalHotKeyManager.swift
//  DropSqueeze
//
//  Created by lijianzhong on 2026/12/12.
//

import AppKit
import Carbon
import Foundation

struct HotKeyShortcut: Codable, Equatable, Sendable {
    let keyCode: UInt32
    let carbonModifiers: UInt32

    static let defaultToggleDropZone = HotKeyShortcut(
        keyCode: UInt32(kVK_ANSI_D),
        carbonModifiers: UInt32(optionKey | shiftKey)
    )

    static let defaultCompressClipboard = HotKeyShortcut(
        keyCode: UInt32(kVK_ANSI_C),
        carbonModifiers: UInt32(cmdKey | shiftKey)
    )

    init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers & UInt32(cmdKey | optionKey | controlKey | shiftKey)
    }

    init?(event: NSEvent) {
        let relevant = event.modifierFlags.intersection([.command, .option, .control, .shift])
        // Ignore pure modifier keys and bare keys without at least one primary modifier.
        let primaryModifiers: NSEvent.ModifierFlags = [.command, .option, .control]
        guard !relevant.isDisjoint(with: primaryModifiers) else { return nil }

        let code = UInt32(event.keyCode)
        guard !Self.modifierOnlyKeyCodes.contains(code) else { return nil }

        var carbonMods: UInt32 = 0
        if relevant.contains(.command) { carbonMods |= UInt32(cmdKey) }
        if relevant.contains(.option) { carbonMods |= UInt32(optionKey) }
        if relevant.contains(.control) { carbonMods |= UInt32(controlKey) }
        if relevant.contains(.shift) { carbonMods |= UInt32(shiftKey) }

        self.init(keyCode: code, carbonModifiers: carbonMods)
    }

    var displayString: String {
        var result = ""
        if carbonModifiers & UInt32(controlKey) != 0 { result += "⌃" }
        if carbonModifiers & UInt32(optionKey) != 0 { result += "⌥" }
        if carbonModifiers & UInt32(shiftKey) != 0 { result += "⇧" }
        if carbonModifiers & UInt32(cmdKey) != 0 { result += "⌘" }
        result += Self.keyName(for: keyCode)
        return result
    }

    private static let modifierOnlyKeyCodes: Set<UInt32> = [
        UInt32(kVK_Command), UInt32(kVK_RightCommand),
        UInt32(kVK_Shift), UInt32(kVK_RightShift),
        UInt32(kVK_Option), UInt32(kVK_RightOption),
        UInt32(kVK_Control), UInt32(kVK_RightControl),
        UInt32(kVK_CapsLock), UInt32(kVK_Function)
    ]

    private static func keyName(for keyCode: UInt32) -> String {
        switch Int(keyCode) {
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_Escape: return "⎋"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Slash: return "/"
        case kVK_ANSI_Grave: return "`"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        default: return String(format: "#%d", keyCode)
        }
    }
}

@MainActor
final class GlobalHotKeyManager {
    private final class WeakHotKeyBox: @unchecked Sendable {
        weak var manager: GlobalHotKeyManager?
        init(_ manager: GlobalHotKeyManager) {
            self.manager = manager
        }
    }

    private final class HotKeyResourceBox: @unchecked Sendable {
        var hotKeyRefs: [EventHotKeyRef] = []
        var eventHandlerRef: EventHandlerRef?
        var callbackBox: Unmanaged<WeakHotKeyBox>?

        deinit {
            let refs = hotKeyRefs
            let handler = eventHandlerRef
            let box = callbackBox
            if Thread.isMainThread {
                for ref in refs { UnregisterEventHotKey(ref) }
                if let handler { RemoveEventHandler(handler) }
                box?.release()
            } else {
                DispatchQueue.main.async {
                    for ref in refs { UnregisterEventHotKey(ref) }
                    if let handler { RemoveEventHandler(handler) }
                    box?.release()
                }
            }
        }
    }

    private let resources = HotKeyResourceBox()
    private let onStandardClipboardCompress: () -> Void
    private let onToggleDropZone: () -> Void

    private var isEnabled = false
    private var isSuspended = false
    private var toggleDropZoneShortcut: HotKeyShortcut? = .defaultToggleDropZone
    private var compressClipboardShortcut: HotKeyShortcut? = .defaultCompressClipboard

    private static let signature: OSType = 0x4453515A // "DSQZ"

    init(
        onStandardClipboardCompress: @escaping () -> Void,
        onToggleDropZone: @escaping () -> Void = {}
    ) {
        self.onStandardClipboardCompress = onStandardClipboardCompress
        self.onToggleDropZone = onToggleDropZone
    }

    @discardableResult
    func apply(
        enabled: Bool,
        toggleDropZone: HotKeyShortcut?,
        compressClipboard: HotKeyShortcut?
    ) -> (toggleDropZoneRegistered: Bool, compressClipboardRegistered: Bool) {
        self.isEnabled = enabled
        self.toggleDropZoneShortcut = toggleDropZone
        self.compressClipboardShortcut = compressClipboard
        return reloadRegistration()
    }

    func setSuspended(_ suspended: Bool) {
        guard isSuspended != suspended else { return }
        isSuspended = suspended
        _ = reloadRegistration()
    }

    func stop() {
        unregisterAll()
        if let eventHandlerRef = resources.eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            resources.eventHandlerRef = nil
        }
        resources.callbackBox?.release()
        resources.callbackBox = nil
    }

    private func reloadRegistration() -> (toggleDropZoneRegistered: Bool, compressClipboardRegistered: Bool) {
        unregisterAll()
        guard isEnabled, !isSuspended else {
            return (true, true)
        }
        guard installHandlerIfNeeded() else {
            return (toggleDropZoneShortcut == nil, compressClipboardShortcut == nil)
        }

        var toggleRegistered = true
        if let toggleDropZoneShortcut {
            toggleRegistered = registerHotKey(
                id: 3,
                keyCode: toggleDropZoneShortcut.keyCode,
                modifiers: toggleDropZoneShortcut.carbonModifiers
            )
        }

        var clipboardRegistered = true
        if let compressClipboardShortcut {
            if compressClipboardShortcut == toggleDropZoneShortcut {
                clipboardRegistered = false
            } else {
                clipboardRegistered = registerHotKey(
                    id: 1,
                    keyCode: compressClipboardShortcut.keyCode,
                    modifiers: compressClipboardShortcut.carbonModifiers
                )
            }
        }
        return (toggleRegistered, clipboardRegistered)
    }

    @discardableResult
    private func installHandlerIfNeeded() -> Bool {
        guard resources.eventHandlerRef == nil else { return true }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let retainedBox = Unmanaged.passRetained(WeakHotKeyBox(self))
        var ref: EventHandlerRef?
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let event, let userData else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let err = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard err == noErr else { return err }
                guard hotKeyID.signature == GlobalHotKeyManager.signature,
                      hotKeyID.id == 1 || hotKeyID.id == 3 else {
                    return OSStatus(eventNotHandledErr)
                }
                let box = Unmanaged<WeakHotKeyBox>.fromOpaque(userData).takeUnretainedValue()
                let id = hotKeyID.id
                Task { @MainActor in
                    guard let manager = box.manager else { return }
                    if id == 1 {
                        manager.onStandardClipboardCompress()
                    } else if id == 3 {
                        manager.onToggleDropZone()
                    }
                }
                return noErr
            },
            1,
            &eventType,
            retainedBox.toOpaque(),
            &ref
        )
        if status == noErr, let ref {
            resources.eventHandlerRef = ref
            resources.callbackBox = retainedBox
            return true
        } else {
            retainedBox.release()
            return false
        }
    }

    @discardableResult
    private func registerHotKey(id: UInt32, keyCode: UInt32, modifiers: UInt32) -> Bool {
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr, let ref {
            resources.hotKeyRefs.append(ref)
            return true
        }
        return false
    }

    private func unregisterAll() {
        for ref in resources.hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        resources.hotKeyRefs.removeAll()
    }
}

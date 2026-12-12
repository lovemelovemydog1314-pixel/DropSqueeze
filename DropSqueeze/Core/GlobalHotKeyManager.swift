//
//  GlobalHotKeyManager.swift
//  DropSqueeze
//
//  Created by lijianzhong on 2026/12/12.
//

import Carbon
import Foundation

@MainActor
final class GlobalHotKeyManager {
    private var hotKeyRefs: [EventHotKeyRef] = []
    private var eventHandlerRef: EventHandlerRef?
    private let onStandardClipboardCompress: () -> Void
    private let onAggressiveClipboardCompress: () -> Void
    private let onToggleDropZone: () -> Void

    private static let signature: OSType = 0x4453515A // "DSQZ"

    init(
        onStandardClipboardCompress: @escaping () -> Void,
        onAggressiveClipboardCompress: @escaping () -> Void,
        onToggleDropZone: @escaping () -> Void = {}
    ) {
        self.onStandardClipboardCompress = onStandardClipboardCompress
        self.onAggressiveClipboardCompress = onAggressiveClipboardCompress
        self.onToggleDropZone = onToggleDropZone
    }

    func setEnabled(_ enabled: Bool) {
        unregisterAll()
        guard enabled else { return }
        installHandlerIfNeeded()
        registerHotKey(id: 1, keyCode: UInt32(kVK_ANSI_C), modifiers: UInt32(cmdKey | shiftKey))
        registerHotKey(id: 2, keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(cmdKey | shiftKey))
        registerHotKey(id: 3, keyCode: UInt32(kVK_ANSI_D), modifiers: UInt32(optionKey | shiftKey))
    }

    func stop() {
        unregisterAll()
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
    }

    private func installHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(self).toOpaque()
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
                let manager = Unmanaged<GlobalHotKeyManager>.fromOpaque(userData).takeUnretainedValue()
                let id = hotKeyID.id
                Task { @MainActor in
                    if id == 1 {
                        manager.onStandardClipboardCompress()
                    } else if id == 2 {
                        manager.onAggressiveClipboardCompress()
                    } else if id == 3 {
                        manager.onToggleDropZone()
                    }
                }
                return noErr
            },
            1,
            &eventType,
            userData,
            &ref
        )
        if status == noErr {
            eventHandlerRef = ref
        }
    }

    private func registerHotKey(id: UInt32, keyCode: UInt32, modifiers: UInt32) {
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
            hotKeyRefs.append(ref)
        }
    }

    private func unregisterAll() {
        for ref in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
    }
}

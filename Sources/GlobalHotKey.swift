import Carbon
import Cocoa

/// System-wide Carbon hotkey (Option+Shift+A), zero Accessibility prompts.
final class GlobalHotKeyManager {
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var onTrigger: (() -> Void)?
    private static let signature: OSType = 0x4147594D // 'AGYM'
    private static let hotKeyID: UInt32 = 1

    deinit { unregister() }

    @discardableResult
    func register(onTrigger: @escaping () -> Void) -> Bool {
        self.onTrigger = onTrigger
        guard hotKeyRef == nil else { return true }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let target = GetApplicationEventTarget()
        guard InstallEventHandler(target, Self.callback, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &eventHandlerRef) == noErr else {
            self.onTrigger = nil
            return false
        }
        let keyID = EventHotKeyID(signature: Self.signature, id: Self.hotKeyID)
        guard RegisterEventHotKey(UInt32(kVK_ANSI_A), UInt32(optionKey | shiftKey), keyID, target, 0, &hotKeyRef) == noErr else {
            unregister()
            return false
        }
        return true
    }

    func unregister() {
        onTrigger = nil
        if let hk = hotKeyRef { UnregisterEventHotKey(hk) }
        if let h = eventHandlerRef { RemoveEventHandler(h) }
        hotKeyRef = nil
        eventHandlerRef = nil
    }

    private func handleHotKey(_ event: EventRef?) -> OSStatus {
        guard let event = event else { return OSStatus(eventNotHandledErr) }
        var keyID = EventHotKeyID()
        let err = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &keyID)
        guard err == noErr, keyID.signature == Self.signature, keyID.id == Self.hotKeyID else { return OSStatus(eventNotHandledErr) }
        DispatchQueue.main.async { [weak self] in
            if let self = self, self.hotKeyRef != nil { self.onTrigger?() }
        }
        return noErr
    }

    private static let callback: EventHandlerUPP = { _, event, userData in
        guard let p = userData else { return OSStatus(eventNotHandledErr) }
        return Unmanaged<GlobalHotKeyManager>.fromOpaque(p).takeUnretainedValue().handleHotKey(event)
    }
}

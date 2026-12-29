import Carbon.HIToolbox
import Foundation

/// A shortcut that works in every app.
final class Hotkey {
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void
    let name: String

    /// Tries Control-Space first. Another app may already have it.
    init?(_ action: @escaping () -> Void) {
        self.action = action
        let wishes: [(Int, String)] = [(controlKey, "⌃Space"), (controlKey | optionKey, "⌃⌥Space")]
        var got: (EventHotKeyRef, String)?
        for (modifiers, name) in wishes {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: 0x484F_5652, id: 1)
            // Exclusive, or two apps would both answer to it.
            if RegisterEventHotKey(UInt32(kVK_Space), UInt32(modifiers), id, GetEventDispatcherTarget(), OptionBits(kEventHotKeyExclusive), &ref) == noErr, let ref {
                got = (ref, name)
                break
            }
        }
        guard let got else { return nil }
        (key, name) = got
        var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, me in
            // Avela has another shortcut while it asks something.
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard id.id == 1, let me else { return OSStatus(eventNotHandledErr) }
            Unmanaged<Hotkey>.fromOpaque(me).takeUnretainedValue().action()
            return noErr
        }, 1, &kind, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }
    deinit {
        if let key { UnregisterEventHotKey(key) }
        if let handler { RemoveEventHandler(handler) }
    }
}

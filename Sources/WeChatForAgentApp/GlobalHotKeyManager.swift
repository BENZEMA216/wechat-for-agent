import Carbon
import Foundation

/// Registers global macOS shortcuts using Carbon's EventHotKey API, which works reliably
/// without requiring Accessibility or Input Monitoring permissions.
///
/// - `⌥⇧W` (id 1) → quick picker
/// - `⌥⇧C` (id 2) → instant grab of the current WeChat chat (copy-only, never steals focus)
///
/// Both hotkeys share ONE application event handler that dispatches on `EventHotKeyID.id`.
final class GlobalHotKeyManager {
    enum HotKeyAction: UInt32 {
        case quickPicker = 1
        case instantGrab = 2
    }

    /// 'RCWA' signature shared by every hotkey this manager registers.
    private static let signature = OSType(0x52435741)

    private var hotKeyRefs: [HotKeyAction: EventHotKeyRef] = [:]
    private var eventHandlerRef: EventHandlerRef?
    private let onQuickPicker: @MainActor @Sendable () -> Void
    private let onInstantGrab: (@MainActor @Sendable () -> Void)?
    /// Human-readable shortcuts (e.g. `"⌥⇧W"`, `"⌥⇧C"`) that failed Carbon registration (e.g. conflict).
    private(set) var failedShortcuts: [String] = []

    /// Legacy single-action initializer (`⌥⇧W` only).
    init(onTrigger: @escaping @MainActor @Sendable () -> Void) {
        self.onQuickPicker = onTrigger
        self.onInstantGrab = nil
    }

    init(
        onQuickPicker: @escaping @MainActor @Sendable () -> Void,
        onInstantGrab: @escaping @MainActor @Sendable () -> Void
    ) {
        self.onQuickPicker = onQuickPicker
        self.onInstantGrab = onInstantGrab
    }

    deinit {
        unregister()
    }

    /// Legacy entry point: registers `⌥⇧W` only.
    func registerOptionShiftW() {
        unregister()
        failedShortcuts = []
        guard installHandlerIfNeeded() else {
            failedShortcuts = ["⌥⇧W"]
            return
        }
        register(.quickPicker, keyCode: UInt32(kVK_ANSI_W), label: "⌥⇧W")
    }

    /// Registers `⌥⇧W` → quick picker and `⌥⇧C` → instant grab (the latter only when an
    /// `onInstantGrab` callback was supplied).
    func registerDefaults() {
        unregister()
        failedShortcuts = []
        guard installHandlerIfNeeded() else {
            failedShortcuts = onInstantGrab != nil ? ["⌥⇧W", "⌥⇧C"] : ["⌥⇧W"]
            return
        }
        register(.quickPicker, keyCode: UInt32(kVK_ANSI_W), label: "⌥⇧W")
        if onInstantGrab != nil {
            register(.instantGrab, keyCode: UInt32(kVK_ANSI_C), label: "⌥⇧C")
        }
    }

    func unregister() {
        for (_, ref) in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    // MARK: - Private

    private func installHandlerIfNeeded() -> Bool {
        if eventHandlerRef != nil { return true }

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let userData, let event else { return OSStatus(eventNotHandledErr) }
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
                guard err == noErr,
                      hotKeyID.signature == GlobalHotKeyManager.signature,
                      let action = HotKeyAction(rawValue: hotKeyID.id) else {
                    return OSStatus(eventNotHandledErr)
                }
                let manager = Unmanaged<GlobalHotKeyManager>.fromOpaque(userData).takeUnretainedValue()
                manager.dispatch(action)
                return noErr
            },
            1,
            &eventSpec,
            selfPtr,
            &eventHandlerRef
        )
        return status == noErr
    }

    private func dispatch(_ action: HotKeyAction) {
        switch action {
        case .quickPicker:
            let handler = onQuickPicker
            Task { @MainActor in handler() }
        case .instantGrab:
            guard let handler = onInstantGrab else { return }
            Task { @MainActor in handler() }
        }
    }

    private func register(_ action: HotKeyAction, keyCode: UInt32, label: String) {
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: action.rawValue)
        let status = RegisterEventHotKey(
            keyCode,
            UInt32(optionKey | shiftKey),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr, let ref {
            hotKeyRefs[action] = ref
        } else {
            failedShortcuts.append(label)
        }
    }
}

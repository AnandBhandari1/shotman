import AppKit
import Carbon

enum HotKeyAction: UInt32, CaseIterable {
    case shotFull = 1, shotWindow, shotArea, shotLastArea = 7
    case recordFull = 4, recordWindow, recordArea, recordLastArea = 8, showToolbar = 9
    case stopRecording = 0

    var title: String {
        switch self {
        case .shotFull: "Screenshot Full Screen"
        case .shotWindow: "Screenshot Window"
        case .shotArea: "Screenshot Area"
        case .shotLastArea: "Capture Last Area"
        case .recordFull: "Record Full Screen"
        case .recordWindow: "Record Window"
        case .recordArea: "Record Area"
        case .recordLastArea: "Record Last Area"
        case .showToolbar: "Show Capture Bar"
        case .stopRecording: "Stop Recording"
        }
    }

    var preferenceKey: String { "hotkey.\(rawValue)" }

    var defaultShortcut: Shortcut? {
        // Print Screen: PC keyboards send F13 on a Mac. Plain = full screen, ⌥ = window.
        let pc: [HotKeyAction: Int] = [.shotFull: 0, .shotWindow: optionKey]
        if let mods = pc[self] {
            return Shortcut(code: UInt32(kVK_F13), modifiers: UInt32(mods), key: "\u{f710}")
        }
        // One press, no modifiers: F10 area, F9 last area. Shift adds recording.
        let fn: [HotKeyAction: (Int, Int, UInt32)] = [
            .shotArea: (kVK_F10, 0, 0xf70d), .shotLastArea: (kVK_F9, 0, 0xf70c),
            .recordArea: (kVK_F10, shiftKey, 0xf70d), .recordLastArea: (kVK_F9, shiftKey, 0xf70c)]
        if let (code, mods, scalar) = fn[self] {
            return Shortcut(code: UInt32(code), modifiers: UInt32(mods), key: String(UnicodeScalar(scalar)!))
        }
        if self == .showToolbar {
            return Shortcut(code: UInt32(kVK_ANSI_B), modifiers: UInt32(controlKey | optionKey | cmdKey), key: "b")
        }
        let codes = [kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6]
        let idx = Int(rawValue)
        guard codes.indices.contains(idx) else { return nil }
        return Shortcut(code: UInt32(codes[idx]), modifiers: UInt32(controlKey | optionKey | cmdKey),
                        key: String(rawValue))
    }
}

struct Shortcut: Equatable {
    let code: UInt32
    let modifiers: UInt32
    let key: String

    private static let flags: [(NSEvent.ModifierFlags, Int, String)] = [
        (.control, controlKey, "⌃"), (.option, optionKey, "⌥"), (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘")
    ]

    init(code: UInt32, modifiers: UInt32, key: String) {
        self.code = code
        self.modifiers = modifiers
        self.key = key
    }

    init?(event: NSEvent) {
        guard let key = event.characters(byApplyingModifiers: []), key.count == 1 else { return nil }
        let modifiers = Self.flags.filter { event.modifierFlags.contains($0.0) }.reduce(0) { $0 | $1.1 }
        self.init(code: UInt32(event.keyCode), modifiers: UInt32(modifiers), key: key.lowercased())
    }

    var menuModifiers: NSEvent.ModifierFlags {
        Self.flags.reduce(into: NSEvent.ModifierFlags()) {
            if modifiers & UInt32($1.1) != 0 { $0.insert($1.0) }
        }
    }

    var label: String {
        let symbols = Self.flags.filter { modifiers & UInt32($0.1) != 0 }.map { $0.2 }.joined()
        let names = [" ": "Space", "\t": "Tab", "\r": "↩", "\u{3}": "Enter", "\u{1b}": "Esc",
                     "\u{7f}": "⌫", "\u{8}": "⌫", "\u{f728}": "⌦", "\u{f700}": "↑", "\u{f701}": "↓",
                     "\u{f702}": "←", "\u{f703}": "→", "\u{f729}": "Home", "\u{f72b}": "End",
                     "\u{f72c}": "Page Up", "\u{f72d}": "Page Down"]
        if let value = key.unicodeScalars.first?.value, (0xf704...0xf726).contains(value) {
            return symbols + "F\(value - 0xf704 + 1)"
        }
        return symbols + (names[key] ?? key.uppercased())
    }

    func matches(_ other: Shortcut) -> Bool { code == other.code && modifiers == other.modifiers }

    var reserved: Bool {
        switch Int(modifiers) {
        case cmdKey where [kVK_Tab, kVK_Space].contains(Int(code)),
             cmdKey | shiftKey where [kVK_Tab, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5].contains(Int(code)):
            return true
        default:
            break
        }
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let entries = list?.takeRetainedValue() as? [[String: Any]]
        else { return false }
        return entries.contains {
            $0[kHISymbolicHotKeyEnabled] as? Bool == true && $0[kHISymbolicHotKeyCode] as? UInt32 == code &&
                $0[kHISymbolicHotKeyModifiers] as? UInt32 == modifiers
        }
    }
}

@MainActor
final class HotKeys {
    private let defaults: UserDefaults
    private var handler: EventHandlerRef?
    private var registrations: [HotKeyAction: EventHotKeyRef] = [:]
    var onPress: ((HotKeyAction) -> Void)?
    var onChange: (() -> Void)?

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    deinit {
        for ref in registrations.values { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
    }

    func shortcut(for action: HotKeyAction) -> Shortcut? {
        guard let saved = defaults.dictionary(forKey: action.preferenceKey) else { return action.defaultShortcut }
        guard let code = saved["code"] as? UInt32, let mods = saved["modifiers"] as? UInt32,
              let key = saved["key"] as? String, !key.isEmpty else { return nil }
        return Shortcut(code: code, modifiers: mods, key: key)
    }

    func isUnavailable(_ action: HotKeyAction) -> Bool {
        shortcut(for: action) != nil && registrations[action] == nil
    }

    func start() {
        for action in HotKeyAction.allCases { register(action) }
        onChange?()
    }

    @discardableResult
    func set(_ shortcut: Shortcut?, for action: HotKeyAction) -> String? {
        if let shortcut {
            if shortcut.reserved { return "macOS reserves this shortcut." }
            if shortcut.key == "q", shortcut.modifiers == UInt32(cmdKey) { return "Already used by Quit." }
            if let other = HotKeyAction.allCases.first(where: {
                $0 != action && self.shortcut(for: $0).map(shortcut.matches) == true
            }) {
                return "Already used by \(other.title)."
            }
            defaults.set(["code": shortcut.code, "modifiers": shortcut.modifiers, "key": shortcut.key],
                         forKey: action.preferenceKey)
        } else {
            defaults.set([String: Any](), forKey: action.preferenceKey)
        }
        register(action)
        onChange?()
        return isUnavailable(action) ? "Shortcut unavailable. Choose another." : nil
    }

    func resetAll() {
        for action in HotKeyAction.allCases {
            unregister(action)
            defaults.removeObject(forKey: action.preferenceKey)
        }
        start()
    }

    func update(_ item: NSMenuItem, for action: HotKeyAction) {
        let binding = shortcut(for: action)
        if let binding, isUnavailable(action) {
            item.title = "\(action.title) (\(binding.label) · Unavailable)"
            item.keyEquivalent = ""
            item.keyEquivalentModifierMask = []
        } else {
            item.title = action.title
            item.keyEquivalent = binding?.key ?? ""
            item.keyEquivalentModifierMask = binding?.menuModifiers ?? []
        }
    }

    private func unregister(_ action: HotKeyAction) {
        if let ref = registrations.removeValue(forKey: action) { UnregisterEventHotKey(ref) }
    }

    private func register(_ action: HotKeyAction) {
        unregister(action)
        guard let binding = shortcut(for: action), !binding.reserved, installHandler() else { return }
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: 0x53484f54, id: action.rawValue)
        let status = RegisterEventHotKey(binding.code, binding.modifiers, id, GetApplicationEventTarget(),
                                         OptionBits(kEventHotKeyExclusive), &ref)
        if status == noErr, let ref { registrations[action] = ref }
    }

    private func installHandler() -> Bool {
        if handler != nil { return true }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        var ref: EventHandlerRef?
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            var id = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard result == noErr, id.signature == 0x53484f54, let action = HotKeyAction(rawValue: id.id),
                  let context else { return OSStatus(eventNotHandledErr) }
            let keys = Unmanaged<HotKeys>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated {
                if keys.registrations[action] != nil { keys.onPress?(action) }
            }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &ref)
        guard status == noErr, let ref else { return false }
        handler = ref
        return true
    }
}

@MainActor
final class HotKeySettings: NSWindowController, NSWindowDelegate {
    private let keys: HotKeys
    private var fields: [HotKeyAction: NSButton] = [:]
    private let message = NSTextField(labelWithString: "")
    private var recording: HotKeyAction?
    private var monitor: Any?
    private var hotKeyMode: UnsafeMutableRawPointer?

    init(keys: HotKeys) {
        self.keys = keys
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "Hotkeys"
        window.isReleasedWhenClosed = false
        window.delegate = self
        let rows: [[NSView]] = HotKeyAction.allCases.map { action in
            let field = ActionButton.make("") { [weak self] in self?.beginRecording(action) }
            field.setAccessibilityLabel("Shortcut for \(action.title)")
            field.widthAnchor.constraint(equalToConstant: 190).isActive = true
            fields[action] = field
            let clear = ActionButton.make("Clear") { [weak self] in self?.assign(nil, to: action) }
            clear.setAccessibilityLabel("Clear \(action.title) shortcut")
            let reset = ActionButton.make("Reset") { [weak self] in self?.assign(action.defaultShortcut, to: action) }
            reset.setAccessibilityLabel("Reset \(action.title) shortcut")
            return [NSTextField(labelWithString: action.title), field, clear, reset]
        }
        let grid = NSGridView(views: rows)
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 6
        let reset = ActionButton.make("Reset to Defaults") { [weak self] in
            self?.endRecording()
            self?.message.stringValue = ""
            self?.keys.resetAll()
        }
        message.textColor = .secondaryLabelColor
        let footer = NSStackView(views: [message, reset])
        footer.distribution = .fill
        message.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let content = NSStackView(views: [grid, footer])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 16
        content.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 16, right: 20)
        footer.widthAnchor.constraint(equalTo: grid.widthAnchor).isActive = true
        window.contentView = content
        refresh()
        window.setContentSize(content.fittingSize)
        window.center()
    }

    required init?(coder: NSCoder) { nil }

    func refresh() {
        for (action, field) in fields {
            if action == recording {
                field.title = "Press shortcut…"
            } else if let binding = keys.shortcut(for: action) {
                field.title = binding.label + (keys.isUnavailable(action) ? " · Unavailable" : "")
            } else {
                field.title = "Record Shortcut"
            }
        }
    }

    func receiveRegisteredShortcut(_ action: HotKeyAction) -> Bool {
        guard let recording, let binding = keys.shortcut(for: action) else { return false }
        assign(binding, to: recording)
        return true
    }

    private func beginRecording(_ action: HotKeyAction) {
        endRecording()
        recording = action
        message.stringValue = "Esc cancels. macOS shortcuts are reserved."
        refresh()
        hotKeyMode = PushSymbolicHotKeyMode(OptionBits(kHIHotKeyModeAllDisabledExceptUniversalAccess))
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let recording = self.recording, event.window === self.window else { return event }
            if event.isARepeat { return nil }
            if Int(event.keyCode) == kVK_Escape, event.modifierFlags.intersection([.control, .option, .shift, .command]).isEmpty {
                self.endRecording()
            } else if let binding = Shortcut(event: event) {
                self.assign(binding, to: recording)
            } else {
                self.message.stringValue = "Choose another key, or press Esc."
            }
            return nil
        }
    }

    private func assign(_ binding: Shortcut?, to action: HotKeyAction) {
        endRecording()
        message.stringValue = keys.set(binding, for: action) ?? ""
    }

    private func endRecording() {
        guard recording != nil else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let hotKeyMode { PopSymbolicHotKeyMode(hotKeyMode) }
        monitor = nil
        hotKeyMode = nil
        recording = nil
        message.stringValue = ""
        refresh()
    }

    func windowDidResignKey(_ notification: Notification) { endRecording() }
    func windowWillClose(_ notification: Notification) { endRecording() }
}

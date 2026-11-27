import Cocoa
import Carbon.HIToolbox
import SwiftUI

final class HotkeyManager {
    static let shared = HotkeyManager()

    private var hotKeyRefs: [UInt32: EventHotKeyRef] = [:]
    private var idToAction: [UInt32: HotkeyAction] = [:]
    private var fallbackBindings: [(action: HotkeyAction, binding: HotkeyBinding)] = []
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var eventHandlerRef: EventHandlerRef?
    private var nextID: UInt32 = 1
    private var isSuspended = false
    private var lastTriggerTime: TimeInterval = 0
    var onTrigger: ((HotkeyAction) -> Void)?

    private init() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(reloadHotkeys),
            name: .zappHotkeysChanged,
            object: nil
        )
    }

    func start() {
        installHandlerIfNeeded()
        reloadHotkeys()
    }

    func setSuspended(_ suspended: Bool) {
        isSuspended = suspended
        if suspended {
            unregisterAll()
        } else {
            reloadHotkeys()
        }
    }

    @objc func reloadHotkeys() {
        guard !isSuspended else { return }
        unregisterAll()
        let settings = AppSettings.shared
        for action in HotkeyAction.allCases {
            let binding = settings.binding(for: action)
            guard binding.isEnabled, binding.keyCode != UInt32.max else { continue }
            if !registerCarbon(binding: binding, for: action) {
                fallbackBindings.append((action, binding))
            }
        }
        installFallbackMonitorsIfNeeded()
    }

    func unregisterAll() {
        for (_, ref) in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        idToAction.removeAll()
        fallbackBindings.removeAll()
        removeFallbackMonitors()
    }

    private func trigger(_ action: HotkeyAction) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastTriggerTime > 0.15 else { return }
        lastTriggerTime = now
        DispatchQueue.main.async { [weak self] in
            self?.onTrigger?(action)
        }
    }

    private func installHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData in
                guard let userData, let event else { return OSStatus(eventNotHandledErr) }
                let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                if status == noErr, let action = manager.idToAction[hotKeyID.id] {
                    manager.trigger(action)
                }
                return noErr
            },
            1,
            &eventSpec,
            selfPtr,
            &eventHandlerRef
        )
    }

    private func registerCarbon(binding: HotkeyBinding, for action: HotkeyAction) -> Bool {
        let id = nextID
        nextID += 1
        let hotKeyID = EventHotKeyID(signature: 0x5A415050, id: id) // 'ZAPP'
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            binding.keyCode,
            binding.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr, let ref {
            hotKeyRefs[id] = ref
            idToAction[id] = action
            return true
        }
        return false
    }

    private func installFallbackMonitorsIfNeeded() {
        guard !fallbackBindings.isEmpty else { return }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleFallbackKeyEvent(event)
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if self?.handleFallbackKeyEvent(event) == true {
                return nil
            }
            return event
        }
    }

    private func removeFallbackMonitors() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
    }

    @discardableResult
    private func handleFallbackKeyEvent(_ event: NSEvent) -> Bool {
        guard !isSuspended else { return false }
        let mods = KeyCodeMapper.carbonModifiers(from: event.modifierFlags)
        let code = UInt32(event.keyCode)
        for entry in fallbackBindings {
            if entry.binding.keyCode == code && entry.binding.modifiers == mods {
                trigger(entry.action)
                return true
            }
        }
        return false
    }
}

// MARK: - Interactive Shortcut Recorder Control

struct HotkeyRecorderField: NSViewRepresentable {
    @Binding var binding: HotkeyBinding

    func makeNSView(context: Context) -> HotkeyRecorderNSView {
        let view = HotkeyRecorderNSView()
        view.binding = binding
        view.onChange = { newBinding in
            binding = newBinding
        }
        return view
    }

    func updateNSView(_ nsView: HotkeyRecorderNSView, context: Context) {
        if nsView.binding != binding {
            nsView.binding = binding
            nsView.needsDisplay = true
        }
    }
}

final class HotkeyRecorderNSView: NSView {
    var binding: HotkeyBinding = .empty {
        didSet { updateLabel() }
    }
    var onChange: ((HotkeyBinding) -> Void)?

    private var isRecording = false {
        didSet { updateLabel() }
    }
    private var localMonitor: Any?
    private let label = NSTextField(labelWithString: "")
    private let clearButton = NSButton(title: "✕", target: nil, action: nil)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    deinit {
        stopMonitoring()
    }

    private func setup() {
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 1

        label.alignment = .center
        label.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        label.translatesAutoresizingMaskIntoConstraints = false

        clearButton.bezelStyle = .inline
        clearButton.isBordered = false
        clearButton.font = .systemFont(ofSize: 11, weight: .bold)
        clearButton.target = self
        clearButton.action = #selector(clearClicked)
        clearButton.translatesAutoresizingMaskIntoConstraints = false

        addSubview(label)
        addSubview(clearButton)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 26),
            widthAnchor.constraint(greaterThanOrEqualToConstant: 130),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: clearButton.leadingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            clearButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            clearButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            clearButton.widthAnchor.constraint(equalToConstant: 16)
        ])

        updateLabel()
    }

    private func updateLabel() {
        if isRecording {
            label.stringValue = "Press shortcut…"
            label.textColor = .controlAccentColor
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.12).cgColor
            layer?.borderColor = NSColor.controlAccentColor.cgColor
            clearButton.isHidden = true
        } else {
            label.stringValue = binding.displayString
            label.textColor = binding.isEnabled ? .labelColor : .tertiaryLabelColor
            layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
            clearButton.isHidden = !binding.isEnabled
        }
    }

    override var acceptsFirstResponder: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isRecording && handleRecorderKeyEvent(event) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        if isRecording {
            stopMonitoring()
            isRecording = false
        } else {
            startRecording()
        }
    }

    @objc private func clearClicked() {
        stopMonitoring()
        isRecording = false
        binding = .empty
        onChange?(.empty)
    }

    private func startRecording() {
        isRecording = true
        HotkeyManager.shared.setSuspended(true)
        window?.makeFirstResponder(self)
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isRecording else { return event }
            if self.handleRecorderKeyEvent(event) {
                return nil
            }
            return event
        }
    }

    private func handleRecorderKeyEvent(_ event: NSEvent) -> Bool {
        if event.keyCode == UInt16(kVK_Escape) {
            stopMonitoring()
            isRecording = false
            return true
        }
        if event.keyCode == UInt16(kVK_Delete) || event.keyCode == UInt16(kVK_ForwardDelete) {
            stopMonitoring()
            isRecording = false
            binding = .empty
            onChange?(.empty)
            return true
        }
        let mods = KeyCodeMapper.carbonModifiers(from: event.modifierFlags)
        guard mods != 0 else {
            NSSound.beep()
            return true
        }
        let newBinding = HotkeyBinding(keyCode: UInt32(event.keyCode), modifiers: mods, isEnabled: true)
        stopMonitoring()
        isRecording = false
        binding = newBinding
        onChange?(newBinding)
        return true
    }

    private func stopMonitoring() {
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        HotkeyManager.shared.setSuspended(false)
    }
}

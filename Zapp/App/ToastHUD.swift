import Cocoa
import UserNotifications

final class ToastHUD {
    static let shared = ToastHUD()

    private var panel: ToastPanel?
    private var dismissWorkItem: DispatchWorkItem?

    private init() {}

    func show(message: String, symbol: String = "checkmark.circle.fill", subtitle: String? = nil) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.dismissWorkItem?.cancel()
            self.panel?.orderOut(nil)

            let duration = AppSettings.shared.toastDuration
            if AppSettings.shared.useNativeNotificationFallback {
                self.postNativeNotification(title: message, body: subtitle ?? "")
                return
            }

            let toast = ToastPanel(message: message, subtitle: subtitle, symbol: symbol) { [weak self] in
                self?.dismiss()
            }
            self.panel = toast
            toast.showAnimated()

            let work = DispatchWorkItem { [weak self] in
                self?.dismiss()
            }
            self.dismissWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0.8, duration), execute: work)
        }
    }

    func dismiss() {
        dismissWorkItem?.cancel()
        dismissWorkItem = nil
        guard let current = panel else { return }
        panel = nil
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.2
            current.animator().alphaValue = 0
            var frame = current.frame
            frame.origin.y += 18
            current.animator().setFrame(frame, display: true)
        }, completionHandler: {
            current.orderOut(nil)
        })
    }

    private func postNativeNotification(title: String, body: String) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            center.add(req)
        }
    }
}

private final class ToastPanel: NSPanel {
    private var dragStartY: CGFloat = 0
    private let onDismiss: () -> Void

    init(message: String, subtitle: String?, symbol: String, onDismiss: @escaping () -> Void) {
        self.onDismiss = onDismiss
        let width: CGFloat = 340
        let height: CGFloat = subtitle == nil ? 48 : 66
        let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }) ?? NSScreen.main ?? NSScreen.screens.first
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let origin = NSPoint(
            x: vf.midX - width / 2,
            y: vf.maxY - height - 18
        )
        super.init(
            contentRect: NSRect(origin: origin, size: NSSize(width: width, height: height)),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isReleasedWhenClosed = false
        level = .statusBar
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        ignoresMouseEvents = false

        let container = NSVisualEffectView(frame: NSRect(origin: .zero, size: NSSize(width: width, height: height)))
        container.material = .hudWindow
        container.state = .active
        container.wantsLayer = true
        container.layer?.cornerRadius = 14
        container.layer?.borderWidth = 0.5
        container.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 10
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false

        let imgView = NSImageView()
        imgView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        imgView.contentTintColor = .systemGreen
        imgView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
        imgView.setContentHuggingPriority(.required, for: .horizontal)

        let textStack = NSStackView()
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2

        let titleLabel = NSTextField(labelWithString: message)
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        textStack.addArrangedSubview(titleLabel)

        if let subtitle, !subtitle.isEmpty {
            let subLabel = NSTextField(labelWithString: subtitle)
            subLabel.font = .systemFont(ofSize: 11, weight: .regular)
            subLabel.textColor = .secondaryLabelColor
            subLabel.lineBreakMode = .byTruncatingMiddle
            textStack.addArrangedSubview(subLabel)
        }

        stack.addArrangedSubview(imgView)
        stack.addArrangedSubview(textStack)
        container.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            stack.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])

        contentView = container
    }

    func showAnimated() {
        alphaValue = 0
        let finalFrame = frame
        var startFrame = frame
        startFrame.origin.y += 14
        setFrame(startFrame, display: false)
        orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            animator().alphaValue = 1
            animator().setFrame(finalFrame, display: true)
        }
        _ = finalFrame
    }

    override func mouseDown(with event: NSEvent) {
        dragStartY = event.locationInWindow.y
    }

    override func mouseDragged(with event: NSEvent) {
        let dy = event.locationInWindow.y - dragStartY
        if dy > 14 {
            onDismiss()
        }
    }

    override func mouseUp(with event: NSEvent) {
        if abs(event.locationInWindow.y - dragStartY) < 4 {
            onDismiss()
        }
    }
}

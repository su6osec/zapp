import Cocoa

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation {
    private var statusItem: NSStatusItem?
    private let statusMenu = NSMenu()
    private var checkmarkRevertWorkItem: DispatchWorkItem?
    private var isAllowingQuit = false

    private func showOnboardingWizard() {
        let initialStep = AppSettings.shared.hasCompletedOnboarding ? 1 : nil
        OnboardingWindowController.shared.show(initialStep: initialStep)
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        enforceSingleInstance()
        let shouldResume = UserDefaults.standard.bool(forKey: "resumeOnboardingAfterPermissions")
        if !AppSettings.shared.isSetupComplete || shouldResume {
            NSApp.setActivationPolicy(.regular)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMainMenu()
        setupStatusBar()
        updateActivationPolicy()
        ClipboardHistoryStore.shared.startMonitoring()

        HotkeyManager.shared.onTrigger = { [weak self] action in
            self?.handleHotkeyAction(action)
        }
        HotkeyManager.shared.start()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(settingsChanged),
            name: .zappSettingsChanged,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleExecuteActionNotification(_:)),
            name: .zappExecuteAction,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(recordingStateChanged),
            name: .zappRecordingStateChanged,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(updateStateChanged),
            name: .zappUpdateStateChanged,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(prepareForUpdateRelaunch),
            name: .zappPrepareForUpdateRelaunch,
            object: nil
        )
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleExternalShowOnboarding),
            name: Notification.Name("com.opensource.zapp.reopen"),
            object: nil
        )

        let shouldResumeOnboarding = UserDefaults.standard.bool(forKey: "resumeOnboardingAfterPermissions")
        if !AppSettings.shared.isSetupComplete || shouldResumeOnboarding {
            showOnboardingWizard()
        } else {
            GitHubUpdateManager.shared.startMonitoring()
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if url.scheme?.lowercased() == "zapp" {
                URLSchemeRouter.handle(url)
            } else if url.isFileURL {
                guard AppSettings.shared.isSetupComplete else {
                    showOnboardingWizard()
                    return
                }
                CaptureEngine.shared.openFile(url: url)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !AppSettings.shared.isSetupComplete {
            showOnboardingWizard()
            return true
        }
        CaptureEngine.shared.bringEditorToFrontOrOpenLatest()
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if isAllowingQuit || !AppSettings.shared.isSetupComplete || UserDefaults.standard.bool(forKey: "resumeOnboardingAfterPermissions") {
            return .terminateNow
        }

        let targetWindow = [NSApp.keyWindow, NSApp.mainWindow]
            .compactMap { $0 }
            .first(where: { $0.isVisible && $0.styleMask.contains(.closable) })
            ?? NSApp.windows.first(where: { $0.isVisible && $0.styleMask.contains(.closable) })

        switch AppSettings.shared.quitChoice {
        case .quitApp:
            return .terminateNow

        case .closeWindow:
            if let win = targetWindow {
                win.close()
                return .terminateCancel
            }
            return .terminateCancel

        case .ask:
            let alert = NSAlert()
            if let win = targetWindow {
                alert.messageText = "Quit Zapp or Close Window?"
                alert.informativeText = "Closing the active window keeps Zapp running in the menu bar for instant captures."
                alert.addButton(withTitle: "Close Window")
                alert.addButton(withTitle: "Quit Zapp")
                alert.addButton(withTitle: "Cancel")
                alert.showsSuppressionButton = true
                alert.suppressionButton?.title = "Remember my choice"

                let response = alert.runModal()
                let remember = (alert.suppressionButton?.state == .on)

                if response == .alertFirstButtonReturn {
                    if remember { AppSettings.shared.quitChoice = .closeWindow }
                    win.close()
                    return .terminateCancel
                } else if response == .alertSecondButtonReturn {
                    if remember { AppSettings.shared.quitChoice = .quitApp }
                    return .terminateNow
                } else {
                    return .terminateCancel
                }
            } else {
                alert.messageText = "Quit Zapp?"
                alert.informativeText = "Quitting stops global capture shortcuts and clipboard monitoring."
                alert.addButton(withTitle: "Keep Running in Menu Bar")
                alert.addButton(withTitle: "Quit Zapp")
                alert.showsSuppressionButton = true
                alert.suppressionButton?.title = "Remember my choice"

                let response = alert.runModal()
                let remember = (alert.suppressionButton?.state == .on)

                if response == .alertSecondButtonReturn {
                    if remember { AppSettings.shared.quitChoice = .quitApp }
                    return .terminateNow
                } else {
                    if remember { AppSettings.shared.quitChoice = .closeWindow }
                    return .terminateCancel
                }
            }
        }
    }

    // MARK: - Single Instance

    private func enforceSingleInstance() {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        let currentPID = ProcessInfo.processInfo.processIdentifier
        var others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != currentPID && !$0.isTerminated }
        if !others.isEmpty {
            // Brief grace period in case macOS "Quit & Reopen" is still tearing down the previous process
            Thread.sleep(forTimeInterval: 0.35)
            others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .filter { $0.processIdentifier != currentPID && !$0.isTerminated }
        }
        if let existing = others.first {
            // If Zapp.app on disk was replaced/reinstalled while an older instance stayed alive,
            // terminate the older background process so the newly opened bundle launches cleanly.
            let sameBundle = existing.bundleURL?.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL
            var binaryUpdatedAfterLaunch = false
            if let execURL = Bundle.main.executableURL,
               let attrs = try? FileManager.default.attributesOfItem(atPath: execURL.path),
               let modDate = attrs[.modificationDate] as? Date,
               let launchDate = existing.launchDate,
               modDate > launchDate {
                binaryUpdatedAfterLaunch = true
            }
            if !sameBundle || binaryUpdatedAfterLaunch {
                for stale in others {
                    stale.terminate()
                }
                Thread.sleep(forTimeInterval: 0.25)
                for stale in others where !stale.isTerminated {
                    stale.forceTerminate()
                }
                return
            }

            isAllowingQuit = true
            DistributedNotificationCenter.default().post(
                name: Notification.Name("com.opensource.zapp.reopen"),
                object: nil
            )
            existing.activate(options: [.activateAllWindows])
            NSApp.terminate(nil)
        }
    }

    @objc private func handleExternalShowOnboarding() {
        if !AppSettings.shared.isSetupComplete {
            showOnboardingWizard()
        } else {
            // A normal (setup-complete) user who re-opens Zapp from Finder has no windows and no
            // Dock icon in accessory mode — surface the editor instead of showing nothing.
            CaptureEngine.shared.bringEditorToFrontOrOpenLatest()
        }
    }

    // MARK: - Status Bar & Menu

    private func setupStatusBar() {
        updateStatusBarVisibility()
    }

    @objc private func settingsChanged() {
        setupMainMenu()
        updateStatusBarVisibility()
        updateStatusBarAppearance()
        updateActivationPolicy()
        if AppSettings.shared.isSetupComplete {
            GitHubUpdateManager.shared.startMonitoring()
        }
    }

    @objc private func recordingStateChanged() {
        // A user with "Show Menu Bar Icon" off still needs the item to appear while recording
        // (timer, pause/stop) and to surface an available update — so re-evaluate visibility.
        updateStatusBarVisibility()
    }

    @objc private func updateStateChanged() {
        updateStatusBarVisibility()
    }

    @objc private func prepareForUpdateRelaunch() {
        isAllowingQuit = true
    }

    private func updateStatusBarVisibility() {
        if AppSettings.shared.showMenuBarIcon || CaptureEngine.shared.activeRecorder?.isRecording == true || GitHubUpdateManager.shared.availableRelease != nil {
            if statusItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
                if let button = item.button {
                    button.image = menuBarTemplateImage()
                    button.target = self
                    button.action = #selector(statusBarClicked(_:))
                    button.sendAction(on: [.leftMouseUp, .rightMouseUp])
                }
                statusMenu.autoenablesItems = false
                statusMenu.delegate = self
                statusItem = item
            }
            updateStatusBarAppearance()
        } else {
            if let statusItem {
                NSStatusBar.system.removeStatusItem(statusItem)
                self.statusItem = nil
            }
        }
    }

    private func updateStatusBarAppearance() {
        guard let item = statusItem, let button = item.button else { return }
        button.isEnabled = true
        button.appearsDisabled = false

        if let recorder = CaptureEngine.shared.activeRecorder, recorder.isRecording {
            item.length = NSStatusItem.variableLength
            let secs = recorder.elapsedSeconds
            let timeStr = String(format: "%02d:%02d", secs / 60, secs % 60)
            let symbolName = recorder.isPaused ? "pause.circle.fill" : "record.circle.fill"
            let icon = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Recording")
            icon?.isTemplate = false
            let config = NSImage.SymbolConfiguration(paletteColors: [recorder.isPaused ? .systemOrange : .systemRed])
            button.imagePosition = .imageLeft
            button.image = icon?.withSymbolConfiguration(config)
            button.title = recorder.isPaused ? " ❚❚ \(timeStr)" : " \(timeStr)"
            button.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
            button.toolTip = "Zapp Recording"
        } else if AppSettings.shared.isSetupComplete,
                  let release = GitHubUpdateManager.shared.availableRelease {
            item.length = NSStatusItem.variableLength
            button.imagePosition = .imageRight
            button.image = menuBarTemplateImage()
            button.font = .systemFont(ofSize: 12, weight: .semibold)
            button.title = "Update available "
            button.toolTip = "Zapp v\(release.version) available — Click \"Update available\" to install"
        } else {
            item.length = NSStatusItem.squareLength
            button.imagePosition = .imageOnly
            button.title = ""
            button.image = menuBarTemplateImage()
            button.toolTip = "Zapp"
        }
    }

    private func menuBarTemplateImage() -> NSImage {
        if let img = NSImage(named: "MenuBarIcon") {
            img.isTemplate = true
            img.size = NSSize(width: 18, height: 18)
            return img
        }
        let fallback = NSImage(systemSymbolName: "bolt.viewfinder", accessibilityDescription: "Zapp") ?? NSImage()
        fallback.isTemplate = true
        return fallback
    }

    private func templateSymbol(_ name: String) -> NSImage? {
        guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
        let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
        let configured = img.withSymbolConfiguration(config) ?? img
        configured.isTemplate = true
        return configured
    }

    @objc private func statusBarClicked(_ sender: NSStatusBarButton) {
        if !AppSettings.shared.isSetupComplete {
            popStatusMenu()
            return
        }
        if CaptureEngine.shared.activeRecorder?.isRecording == true {
            popStatusMenu()
            return
        }
        let event = NSApp.currentEvent
        let isRightClick = (event?.type == .rightMouseUp) || (event?.modifierFlags.contains(.control) == true)

        if !isRightClick,
           GitHubUpdateManager.shared.availableRelease != nil,
           let event {
            let loc = sender.convert(event.locationInWindow, from: nil)
            // Clicking the left "Update available " text triggers download & restart immediately;
            // clicking the Zapp icon on the right keeps normal menu/capture access.
            if loc.x < sender.bounds.width - 28 {
                GitHubUpdateManager.shared.downloadAndInstallUpdate()
                return
            }
        }

        switch AppSettings.shared.menuBarClickMode {
        case .openMenu:
            popStatusMenu()
        case .leftClickAreaRightClickMenu:
            if isRightClick { popStatusMenu() }
            else { CaptureEngine.shared.captureArea() }
        case .rightClickAreaLeftClickMenu:
            if isRightClick { CaptureEngine.shared.captureArea() }
            else { popStatusMenu() }
        }
    }

    private func popStatusMenu() {
        rebuildStatusMenu()
        guard let item = statusItem, let button = item.button else { return }
        item.menu = statusMenu
        button.performClick(nil)
        item.menu = nil
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === statusMenu {
            rebuildStatusMenu()
        }
    }

    private func addSectionHeader(_ title: String) {
        if #available(macOS 14.0, *) {
            statusMenu.addItem(NSMenuItem.sectionHeader(title: title))
        } else {
            let header = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            header.isEnabled = false
            statusMenu.addItem(header)
        }
    }

    private func rebuildStatusMenu() {
        statusMenu.removeAllItems()

        if let recorder = CaptureEngine.shared.activeRecorder, recorder.isRecording {
            let secs = recorder.elapsedSeconds
            let timeStr = String(format: "%02d:%02d", secs / 60, secs % 60)
            addSectionHeader(recorder.isPaused ? "Paused • \(timeStr)" : "Recording • \(timeStr)")

            let pauseTitle = recorder.isPaused ? "Resume Recording" : "Pause Recording"
            let pauseItem = NSMenuItem(title: pauseTitle, action: #selector(menuTogglePauseRecording), keyEquivalent: "")
            pauseItem.image = templateSymbol(recorder.isPaused ? "play.circle.fill" : "pause.circle.fill")
            statusMenu.addItem(pauseItem)

            let stopItem = NSMenuItem(title: "Stop & Save Recording", action: #selector(menuStopRecording), keyEquivalent: "")
            stopItem.image = templateSymbol("stop.circle.fill")
            statusMenu.addItem(stopItem)

            statusMenu.addItem(.separator())
            addSectionHeader("Screen Drawing Tools")

            for (idx, tool) in RecordingDrawTool.allCases.enumerated() {
                let item = NSMenuItem(title: tool.rawValue, action: #selector(menuSelectRecordDrawTool(_:)), keyEquivalent: "")
                item.tag = idx
                item.state = (recorder.activeDrawTool == tool) ? .on : .off
                item.image = templateSymbol(tool.symbolName)
                statusMenu.addItem(item)
            }

            let clearItem = NSMenuItem(title: "Clear Drawings", action: #selector(menuClearRecordDrawings), keyEquivalent: "")
            clearItem.image = templateSymbol("trash")
            statusMenu.addItem(clearItem)

            statusMenu.addItem(.separator())
            addSectionHeader("Face Cam")

            let camVisible = WebcamBubbleController.shared.isVisible
            let camToggle = NSMenuItem(title: camVisible ? "Hide Face Cam" : "Show Face Cam", action: #selector(menuToggleWebcamBubble), keyEquivalent: "")
            camToggle.image = templateSymbol(camVisible ? "video.slash" : "video.fill")
            statusMenu.addItem(camToggle)

            let shapeMenuItem = NSMenuItem(title: "Face Cam Shape", action: nil, keyEquivalent: "")
            shapeMenuItem.image = templateSymbol(AppSettings.shared.webcamShape.symbolName)
            let shapeSub = NSMenu()
            for (idx, s) in WebcamShape.allCases.enumerated() {
                let mi = NSMenuItem(title: s.title, action: #selector(menuSelectWebcamShape(_:)), keyEquivalent: "")
                mi.tag = idx
                mi.state = (AppSettings.shared.webcamShape == s) ? .on : .off
                mi.image = templateSymbol(s.symbolName)
                shapeSub.addItem(mi)
            }
            shapeMenuItem.submenu = shapeSub
            statusMenu.addItem(shapeMenuItem)

            statusMenu.addItem(.separator())
            let quitRec = NSMenuItem(title: "Quit Zapp", action: #selector(menuForceQuit), keyEquivalent: "q")
            quitRec.image = templateSymbol("power")
            statusMenu.addItem(quitRec)
            return
        }

        let unlocked = AppSettings.shared.isSetupComplete
        if !unlocked {
            let noticeTitle = AppSettings.shared.hasCompletedOnboarding
                ? "Grant Required Permissions in Setup Guide…"
                : "Finish Setup Guide to Unlock Features"
            let notice = NSMenuItem(title: noticeTitle, action: #selector(menuOpenOnboarding), keyEquivalent: "")
            notice.image = templateSymbol("lock.fill")
            notice.isEnabled = true
            statusMenu.addItem(notice)
            statusMenu.addItem(.separator())
        } else if let release = GitHubUpdateManager.shared.availableRelease {
            let updateItem = NSMenuItem(
                title: "Update Available (v\(release.version)) — Click to Update",
                action: #selector(menuInstallUpdate),
                keyEquivalent: ""
            )
            updateItem.image = templateSymbol("arrow.down.circle.fill")
            updateItem.isEnabled = true
            statusMenu.addItem(updateItem)
            statusMenu.addItem(.separator())
        }

        // Section 1: Capture
        addSectionHeader("Capture")
        addMenuItem("Capture Area", action: #selector(menuCaptureArea), hotkey: .areaCapture, symbol: "crop")
        addMenuItem("Capture Fullscreen", action: #selector(menuCaptureFullscreen), hotkey: .fullscreenCapture, symbol: "rectangle.dashed")
        addMenuItem("Capture Window", action: #selector(menuCaptureWindow), hotkey: .windowCapture, symbol: "macwindow")
        addMenuItem("Scrolling Capture", action: #selector(menuCaptureScroll), hotkey: .scrollingCapture, symbol: "scroll")
        addMenuItem("OCR Text & QR", action: #selector(menuCaptureOCR), hotkey: .instantOCR, symbol: "text.viewfinder")
        addMenuItem("Color Eyedropper", action: #selector(menuColorEyedropper), hotkey: .colorEyedropper, symbol: "eyedropper.halffull")
        addMenuItem("Repeat Last Area", action: #selector(menuRepeatArea), hotkey: .repeatArea, symbol: "arrow.counterclockwise")

        statusMenu.addItem(.separator())

        // Section 2: Screen Recording
        addSectionHeader("Recording")
        addMenuItem("Record Screen…", action: #selector(menuCaptureRecord), hotkey: .quickRecord, symbol: "record.circle")
        addMenuItem("Record Window…", action: #selector(menuRecordWindow), hotkey: nil, symbol: "macwindow.badge.plus")
        addMenuItem("Record Fullscreen", action: #selector(menuRecordFullscreen), hotkey: nil, symbol: "display")

        let camSubItem = NSMenuItem(title: "Face Cam Bubble", action: nil, keyEquivalent: "")
        camSubItem.image = templateSymbol("person.crop.circle")
        camSubItem.isEnabled = unlocked
        if unlocked {
            let camSub = NSMenu()
            let camVis = WebcamBubbleController.shared.isVisible
            let previewCam = NSMenuItem(title: camVis ? "Hide Face Cam" : "Preview Face Cam", action: #selector(menuToggleWebcamBubble), keyEquivalent: "")
            previewCam.image = templateSymbol(camVis ? "video.slash" : "video")
            camSub.addItem(previewCam)
            camSub.addItem(.separator())
            for (idx, s) in WebcamShape.allCases.enumerated() {
                let mi = NSMenuItem(title: s.title, action: #selector(menuSelectWebcamShape(_:)), keyEquivalent: "")
                mi.tag = idx
                mi.state = (AppSettings.shared.webcamShape == s) ? .on : .off
                mi.image = templateSymbol(s.symbolName)
                camSub.addItem(mi)
            }
            camSubItem.submenu = camSub
        }
        statusMenu.addItem(camSubItem)

        statusMenu.addItem(.separator())

        // Section 3: Clipboard & Library
        addSectionHeader("Clipboard & Library")
        addMenuItem("Clipboard Clips…", action: #selector(menuClipboardHistory), hotkey: .clipboardHistory, symbol: "list.clipboard")
        addMenuItem("Load from Clipboard", action: #selector(menuLoadClipboard), hotkey: .loadClipboard, symbol: "doc.on.clipboard")
        addMenuItem("Capture Library & OCR…", action: #selector(menuCaptureLibrary), hotkey: .captureLibrary, symbol: "photo.stack")

        let openItem = NSMenuItem(title: "Open Image File…", action: #selector(menuOpenFile), keyEquivalent: "o")
        openItem.keyEquivalentModifierMask = [.command, .shift]
        openItem.image = templateSymbol("folder")
        openItem.isEnabled = unlocked
        statusMenu.addItem(openItem)

        if unlocked && CaptureEngine.shared.hasOpenEditors {
            addMenuItem("Add Capture onto Editor", action: #selector(menuAddCapture), hotkey: nil, symbol: "plus.rectangle.on.rectangle")
        }

        statusMenu.addItem(.separator())

        // Section 4: Preferences & App
        addSectionHeader("Preferences")
        if unlocked && PinnedWindowController.activeCount > 0 {
            addMenuItem("Unpin All Floating Windows (\(PinnedWindowController.activeCount))", action: #selector(menuUnpinAllFloating), hotkey: nil, symbol: "pin.slash")
        }

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(menuOpenSettings), keyEquivalent: ",")
        settingsItem.image = templateSymbol("gearshape")
        settingsItem.isEnabled = unlocked
        statusMenu.addItem(settingsItem)

        statusMenu.addItem(.separator())

        if unlocked {
            let ver = GitHubUpdateManager.shared.currentVersion
            let aboutTitle = GitHubUpdateManager.shared.availableRelease != nil
                ? "About Zapp (v\(ver)) • Update Ready"
                : "About Zapp (v\(ver))"
            let aboutItem = NSMenuItem(title: aboutTitle, action: #selector(menuOpenAbout), keyEquivalent: "")
            aboutItem.image = templateSymbol("info.circle")
            aboutItem.isEnabled = true
            statusMenu.addItem(aboutItem)
        } else {
            let guideItem = NSMenuItem(title: "Setup Guide…", action: #selector(menuOpenOnboarding), keyEquivalent: "")
            guideItem.image = templateSymbol("sparkles")
            guideItem.isEnabled = true
            statusMenu.addItem(guideItem)
        }

        let quitItem = NSMenuItem(title: "Quit Zapp", action: #selector(menuForceQuit), keyEquivalent: "q")
        quitItem.image = templateSymbol("power")
        quitItem.isEnabled = true
        statusMenu.addItem(quitItem)
    }

    private func addMenuItem(_ title: String, action: Selector, hotkey: HotkeyAction?, symbol: String) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        if let hotkey {
            let b = AppSettings.shared.binding(for: hotkey)
            if let eq = b.menuKeyEquivalent {
                item.keyEquivalent = eq.key
                item.keyEquivalentModifierMask = eq.modifiers
            }
        }
        item.image = templateSymbol(symbol)
        item.isEnabled = AppSettings.shared.isSetupComplete
        statusMenu.addItem(item)
    }

    @objc private func handleExecuteActionNotification(_ note: Notification) {
        if let tag = note.object as? String, tag == "flashCheckmark" {
            flashStatusBarCheckmark()
        }
    }

    func flashStatusBarCheckmark() {
        guard let button = statusItem?.button else { return }
        checkmarkRevertWorkItem?.cancel()
        let check = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Done")
        check?.isTemplate = true
        button.image = check

        let work = DispatchWorkItem { [weak self] in
            self?.updateStatusBarAppearance()
        }
        checkmarkRevertWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
    }

    private func updateActivationPolicy() {
        let onboardingVisible = OnboardingWindowController.isWindowVisible
        let editorRegular = AppSettings.shared.showDockIconWhenActive && CaptureEngine.shared.hasOpenEditors
        let shouldBeRegular = onboardingVisible || editorRegular
        let target: NSApplication.ActivationPolicy = shouldBeRegular ? .regular : .accessory
        if NSApp.activationPolicy() != target {
            NSApp.setActivationPolicy(target)
        }
    }

    // MARK: - App Main Menu (Edit / File / Window commands)

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        if AppSettings.shared.isSetupComplete {
            appMenu.addItem(NSMenuItem(title: "About Zapp", action: #selector(menuOpenAbout), keyEquivalent: ""))
            appMenu.addItem(.separator())
            appMenu.addItem(NSMenuItem(title: "Settings…", action: #selector(menuOpenSettings), keyEquivalent: ","))
        } else {
            appMenu.addItem(NSMenuItem(title: "Setup Guide…", action: #selector(menuOpenOnboarding), keyEquivalent: ""))
        }
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "Quit Zapp", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(NSMenuItem(title: "Open…", action: #selector(menuOpenFile), keyEquivalent: "o"))
        let openShiftItem = NSMenuItem(title: "Open Image…", action: #selector(menuOpenFile), keyEquivalent: "O")
        openShiftItem.keyEquivalentModifierMask = [.command, .shift]
        fileMenu.addItem(openShiftItem)
        fileMenu.addItem(NSMenuItem(title: "Save", action: #selector(EditorWindowController.saveAction), keyEquivalent: "s"))
        let saveAs = NSMenuItem(title: "Save As…", action: #selector(EditorWindowController.saveAsAction), keyEquivalent: "S")
        saveAs.keyEquivalentModifierMask = [.command, .shift]
        fileMenu.addItem(saveAs)
        let printItem = NSMenuItem(title: "Print…", action: #selector(EditorWindowController.printAction), keyEquivalent: "P")
        printItem.keyEquivalentModifierMask = [.command, .shift]
        fileMenu.addItem(printItem)
        fileMenu.addItem(NSMenuItem(title: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        fileItem.submenu = fileMenu
        mainMenu.addItem(fileItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redo)
        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(title: "Reset Crop", action: #selector(EditorWindowController.resetCropAction), keyEquivalent: ""))
        let rast = NSMenuItem(title: "Rasterize Annotations", action: #selector(EditorWindowController.rasterizeAction), keyEquivalent: "R")
        rast.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(rast)
        let lift = NSMenuItem(title: "Lift Subject", action: #selector(EditorWindowController.liftSubject), keyEquivalent: "B")
        lift.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(lift)
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        NSApp.mainMenu = mainMenu
    }

    // MARK: - Action Handlers

    private func handleHotkeyAction(_ action: HotkeyAction) {
        guard AppSettings.shared.isSetupComplete else {
            showOnboardingWizard()
            return
        }
        switch action {
        case .areaCapture: CaptureEngine.shared.captureArea()
        case .fullscreenCapture: CaptureEngine.shared.captureFullscreen()
        case .windowCapture: CaptureEngine.shared.captureWindow()
        case .scrollingCapture: CaptureEngine.shared.captureScrolling()
        case .instantOCR: CaptureEngine.shared.captureOCRArea()
        case .loadClipboard: CaptureEngine.shared.loadFromClipboard()
        case .quickRecord: CaptureEngine.shared.captureQuickRecord()
        case .repeatArea: CaptureEngine.shared.repeatLastArea()
        case .colorEyedropper: CaptureEngine.shared.captureColorEyedropper()
        case .captureLibrary: HistoryLibraryWindowController.shared.show()
        case .clipboardHistory: ClipboardManagerWindowController.shared.show()
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if !AppSettings.shared.isSetupComplete {
            let allowed: [Selector?] = [
                #selector(NSApplication.terminate(_:)),
                #selector(menuForceQuit),
                #selector(menuOpenOnboarding)
            ]
            return allowed.contains(menuItem.action)
        }
        return menuItem.isEnabled
    }

    @objc private func menuCaptureArea() { guard AppSettings.shared.isSetupComplete else { return }; CaptureEngine.shared.captureArea() }
    @objc private func menuCaptureFullscreen() { guard AppSettings.shared.isSetupComplete else { return }; CaptureEngine.shared.captureFullscreen() }
    @objc private func menuCaptureWindow() { guard AppSettings.shared.isSetupComplete else { return }; CaptureEngine.shared.captureWindow() }
    @objc private func menuCaptureScroll() { guard AppSettings.shared.isSetupComplete else { return }; CaptureEngine.shared.captureScrolling() }
    @objc private func menuCaptureRecord() { guard AppSettings.shared.isSetupComplete else { return }; CaptureEngine.shared.captureQuickRecord() }
    @objc private func menuRecordWindow() { guard AppSettings.shared.isSetupComplete else { return }; CaptureEngine.shared.captureRecordWindow() }
    @objc private func menuRecordFullscreen() { guard AppSettings.shared.isSetupComplete else { return }; CaptureEngine.shared.captureRecordFullscreen() }
    @objc private func menuTogglePauseRecording() { CaptureEngine.shared.activeRecorder?.togglePause() }
    @objc private func menuStopRecording() { CaptureEngine.shared.activeRecorder?.stopRecording() }
    @objc private func menuSelectRecordDrawTool(_ sender: NSMenuItem) {
        let all = RecordingDrawTool.allCases
        guard sender.tag >= 0, sender.tag < all.count else { return }
        CaptureEngine.shared.activeRecorder?.setDrawTool(all[sender.tag])
    }
    @objc private func menuClearRecordDrawings() { CaptureEngine.shared.activeRecorder?.clearDrawings() }
    @objc private func menuCaptureOCR() { guard AppSettings.shared.isSetupComplete else { return }; CaptureEngine.shared.captureOCRArea() }
    @objc private func menuColorEyedropper() { guard AppSettings.shared.isSetupComplete else { return }; CaptureEngine.shared.captureColorEyedropper() }
    @objc private func menuCaptureLibrary() { guard AppSettings.shared.isSetupComplete else { return }; HistoryLibraryWindowController.shared.show() }
    @objc private func menuClipboardHistory() { guard AppSettings.shared.isSetupComplete else { return }; ClipboardManagerWindowController.shared.show() }
    @objc private func menuUnpinAllFloating() { PinnedWindowController.closeAllPins() }
    @objc private func menuToggleWebcamBubble() {
        guard AppSettings.shared.isSetupComplete else { return }
        if WebcamBubbleController.shared.isVisible {
            WebcamBubbleController.shared.hide()
        } else {
            WebcamBubbleController.shared.show()
        }
    }
    @objc private func menuSelectWebcamShape(_ sender: NSMenuItem) {
        let all = WebcamShape.allCases
        guard sender.tag >= 0, sender.tag < all.count else { return }
        AppSettings.shared.webcamShape = all[sender.tag]
        if !WebcamBubbleController.shared.isVisible {
            WebcamBubbleController.shared.show()
        }
    }
    @objc private func menuRepeatArea() { guard AppSettings.shared.isSetupComplete else { return }; CaptureEngine.shared.repeatLastArea() }
    @objc private func menuAddCapture() { guard AppSettings.shared.isSetupComplete else { return }; CaptureEngine.shared.addCaptureOntoActiveEditor() }
    @objc private func menuLoadClipboard() { guard AppSettings.shared.isSetupComplete else { return }; CaptureEngine.shared.loadFromClipboard() }
    @objc private func menuOpenFile() { guard AppSettings.shared.isSetupComplete else { return }; CaptureEngine.shared.openFilePanel() }
    @objc private func menuOpenSettings() { guard AppSettings.shared.isSetupComplete else { return }; SettingsWindowController.shared.show() }
    @objc private func menuOpenAbout() { guard AppSettings.shared.isSetupComplete else { return }; AboutUpdateWindowController.shared.show() }
    @objc private func menuInstallUpdate() { guard AppSettings.shared.isSetupComplete else { return }; GitHubUpdateManager.shared.downloadAndInstallUpdate() }
    @objc private func menuOpenOnboarding() { showOnboardingWizard() }
    @objc private func menuForceQuit() {
        isAllowingQuit = true
        NSApp.terminate(nil)
    }
}

import AppKit
import ShotmanCore

@MainActor
final class AppController: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var lastShot: URL?
    private let defaults: UserDefaults
    private let hotKeys: HotKeys
    private var hotKeySettings: HotKeySettings?
    private var captureItems: [HotKeyAction: NSMenuItem] = [:]
    private var autoCopyItem: NSMenuItem!
    private var editorItem: NSMenuItem!
    private var micItem: NSMenuItem!
    private var sysItem: NSMenuItem!
    private var fpsItem: NSMenuItem!
    private var previewItem: NSMenuItem!
    private var cursorItem: NSMenuItem!
    private var delayItem: NSMenuItem!
    private let recentMenu = NSMenu()

    private enum SessionState { case idle, starting, recording, stopping }
    private var sessionState: SessionState = .idle
    private var activeRecorder: Recorder?
    private var stopRequested = false
    private var terminatePending = false
    private var pendingStartError: Error?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.hotKeys = HotKeys(defaults: defaults)
        super.init()
    }

    func start() {
        setIcon(recording: false)
        let menu = NSMenu()
        menu.autoenablesItems = true
        for action in HotKeyAction.allCases {
            if action == .recordFull { menu.addItem(.separator()) }
            let selector: Selector = switch action {
            case .shotFull: #selector(shotFull)
            case .shotWindow: #selector(shotWindow)
            case .shotArea: #selector(shotArea)
            case .shotLastArea: #selector(shotLastArea)
            case .recordFull: #selector(recordFull)
            case .recordWindow: #selector(recordWindow)
            case .recordArea: #selector(recordArea)
            case .recordLastArea: #selector(recordLastArea)
            case .showToolbar: #selector(toggleToolbar)
            case .stopRecording: #selector(stopRecording)
            }
            let entry = item(action.title, selector)
            captureItems[action] = entry
            menu.addItem(entry)
        }
        menu.addItem(.separator())
        micItem = item("Record Microphone", #selector(toggleMic))
        sysItem = item("Record System Sound", #selector(toggleSys))
        fpsItem = item("60 fps", #selector(toggleFps))
        previewItem = item("Open Window After Capture", #selector(togglePreview))
        editorItem = item("Open Editor After Screenshot", #selector(toggleEditor))
        autoCopyItem = item("Auto Copy Image", #selector(toggleAutoCopy))
        cursorItem = item("Show Cursor in Video", #selector(toggleCursor))
        delayItem = item("Delay 3 Seconds", #selector(toggleDelay))
        [micItem, sysItem, fpsItem, autoCopyItem, editorItem, previewItem, cursorItem, delayItem].forEach { menu.addItem($0!) }
        menu.addItem(.separator())
        menu.addItem(item("Hotkeys…", #selector(openHotkeys)))
        menu.addItem(item("Edit Last Shot", #selector(editLast)))
        menu.addItem(item("Edit from Clipboard", #selector(editClipboard)))
        menu.addItem(item("Pin Last Shot", #selector(pinLast)))
        menu.addItem(item("Pin from Clipboard", #selector(pinClipboard)))
        let recent = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        recent.submenu = recentMenu
        recentMenu.delegate = self
        menu.addItem(recent)
        menu.addItem(item("Open Captures Folder", #selector(openFolder)))
        menu.addItem(item("Quit", #selector(quit), key: "q"))
        statusItem.menu = menu
        updateToggles()

        hotKeys.onPress = { [weak self] action in
            guard let self, self.hotKeySettings?.receiveRegisteredShortcut(action) != true,
                  let entry = self.captureItems[action], let selector = entry.action,
                  self.validateMenuItem(entry) else { return }
            NSApp.sendAction(selector, to: self, from: entry)
        }
        hotKeys.onChange = { [weak self] in
            guard let self else { return }
            for (action, entry) in self.captureItems { self.hotKeys.update(entry, for: action) }
            self.hotKeySettings?.refresh()
            self.toolbar.refresh()
        }
        hotKeys.start()
        if defaults.object(forKey: "showCaptureBar") as? Bool ?? true {
            toolbar.show()
            updateToggles()
        }
    }

    @objc private func openHotkeys() {
        let settings = hotKeySettings ?? HotKeySettings(keys: hotKeys)
        hotKeySettings = settings
        NSApp.activate(ignoringOtherApps: true)
        settings.showWindow(nil)
        settings.window?.makeKeyAndOrderFront(nil)
    }

    private func item(_ title: String, _ sel: Selector, key: String = "") -> NSMenuItem {
        let it = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        it.target = self
        return it
    }

    private func setIcon(recording: Bool) {
        let name = recording ? "record.circle" : "camera.viewfinder"
        let img = NSImage(systemSymbolName: name, accessibilityDescription: "Shotman")
        if recording {
            statusItem.button?.image = img?.withSymbolConfiguration(.init(paletteColors: [.systemRed]))
            statusItem.button?.image?.isTemplate = false
        } else {
            img?.isTemplate = true
            statusItem.button?.image = img
        }
    }

    private func updateToggles() {
        micItem.state = defaults.bool(forKey: "recordMic") ? .on : .off
        sysItem.state = defaults.bool(forKey: "recordSystemAudio") ? .on : .off
        fpsItem.state = defaults.bool(forKey: "fps60") ? .on : .off
        autoCopyItem.state = autoCopyImage ? .on : .off
        editorItem.state = defaults.bool(forKey: "openEditorAfterScreenshot") ? .on : .off
        previewItem.state = openWindowAfterCapture ? .on : .off
        cursorItem.state = showCursor ? .on : .off
        delayItem.state = defaults.bool(forKey: "delay3") ? .on : .off
        captureItems[.showToolbar]?.state = toolbar.isVisible ? .on : .off
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(shotLastArea) || menuItem.action == #selector(recordLastArea) {
            if menuItem.action == #selector(recordLastArea), sessionState != .idle { return false }
            return lastArea != nil
        }
        if menuItem.action == #selector(stopRecording) {
            return sessionState == .starting || sessionState == .recording
        }
        if [#selector(recordFull), #selector(recordWindow), #selector(recordArea), #selector(recordLastArea)].contains(menuItem.action) {
            return sessionState == .idle
        }
        return true
    }

    private func toggle(_ key: String) {
        defaults.set(!defaults.bool(forKey: key), forKey: key)
        updateToggles()
    }

    @objc private func toggleMic() { toggle("recordMic") }
    @objc private func toggleSys() { toggle("recordSystemAudio") }
    @objc private func toggleFps() { toggle("fps60") }
    @objc private func toggleCursor() {
        defaults.set(!showCursor, forKey: "showCursor")
        updateToggles()
    }
    @objc private func toggleDelay() { toggle("delay3") }
    @objc private func toggleEditor() { toggle("openEditorAfterScreenshot") }
    @objc private func toggleAutoCopy() {
        defaults.set(!autoCopyImage, forKey: "autoCopyImage")
        updateToggles()
    }

    private var autoCopyImage: Bool { defaults.object(forKey: "autoCopyImage") as? Bool ?? true }

    @objc private func togglePreview() {
        defaults.set(!openWindowAfterCapture, forKey: "openWindowAfterCapture")
        updateToggles()
    }

    private var openWindowAfterCapture: Bool {
        defaults.object(forKey: "openWindowAfterCapture") as? Bool ?? true
    }

    private var showCursor: Bool {
        defaults.object(forKey: "showCursor") as? Bool ?? true
    }

    private func pointerDisplay() -> CGDirectDisplayID? {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) }
        return (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private func countdown() async {
        guard defaults.bool(forKey: "delay3") else { return }
        for n in [3, 2, 1] {
            statusItem.button?.title = " \(n)"
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        statusItem.button?.title = ""
    }

    private func finished(_ url: URL) {
        let isImage = url.pathExtension.lowercased() == "png"
        if !isImage || autoCopyImage { Output.copyToClipboard(fileURL: url, localOnly: true) }
        if isImage && defaults.bool(forKey: "openEditorAfterScreenshot") {
            Editor.open(url: url)
        } else if openWindowAfterCapture {
            PreviewWindow.show(url: url)
        }
        toolbar.refresh()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let files = recentFiles()
        if files.isEmpty {
            menu.addItem(NSMenuItem(title: "No captures yet", action: nil, keyEquivalent: ""))
        }
        for url in files {
            let it = NSMenuItem(title: url.lastPathComponent, action: #selector(openRecent(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = url
            menu.addItem(it)
        }
    }

    @objc private func openRecent(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { NSWorkspace.shared.open(url) }
    }

    private func recentFiles() -> [URL] {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: Output.defaultDirectory, includingPropertiesForKeys: keys)) ?? []
        let date = { (u: URL) in (try? u.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast }
        return files.filter { ["png", "mp4"].contains($0.pathExtension.lowercased()) }
            .sorted { date($0) > date($1) }
            .prefix(5).map { $0 }
    }

    @objc private func shotFull() { shoot { .fullScreen(displayID: self.pointerDisplay()) } }
    @objc private func shotWindow() { shoot { await Picker.pickWindow().map { .window(id: $0) } } }
    @objc private func shotArea() {
        let useDelay = defaults.bool(forKey: "delay3")
        Task { @MainActor in
            guard await ensureScreenAccess() else { return }
            guard let pick = await Picker.pickArea(singleDisplay: false, freezeScreen: !useDelay) else { return }
            await countdown()
            do {
                let url: URL
                if !useDelay, !pick.frozenDisplays.isEmpty {
                    let img = try await Capture.crop(pick.rect, from: pick.frozenDisplays)
                    url = try Output.writePNG(img, to: nil)
                } else {
                    url = try await Capture.screenshot(.area(pick.rect), to: nil)
                }
                rememberArea(.area(pick.rect))
                lastShot = url
                finished(url)
            } catch { showError(error) }
        }
    }
    @objc private func shotLastArea() {
        guard let rect = lastArea else { return }
        shoot { .area(rect) }
    }

    private var lastArea: CGRect? {
        guard let saved = defaults.dictionary(forKey: "lastCaptureArea"),
              let display = saved["display"] as? UInt32,
              let value = saved["rect"] as? String, CGDisplayIsActive(display) != 0 else { return nil }
        let bounds = CGDisplayBounds(display)
        let rect = NSRectFromString(value).offsetBy(dx: bounds.minX, dy: bounds.minY)
        guard rect.size.width >= 1, rect.size.height >= 1 else { return nil }
        if let layout = saved["layout"] as? [String: String] {
            let frames = displayFrames(for: rect)
            guard frames.count == layout.count, Capture.isArea(rect, coveredBy: Array(frames.values)) else { return nil }
            let matches = frames.allSatisfy { id, frame in
                guard let value = layout[id] else { return false }
                let savedFrame = NSRectFromString(value)
                let relative = frame.offsetBy(dx: -rect.minX, dy: -rect.minY)
                let epsilon: CGFloat = 0.001
                return abs(relative.origin.x - savedFrame.origin.x) <= epsilon &&
                    abs(relative.origin.y - savedFrame.origin.y) <= epsilon &&
                    abs(relative.width - savedFrame.width) <= epsilon && abs(relative.height - savedFrame.height) <= epsilon
            }
            return matches ? rect : nil
        }
        return bounds.contains(rect) ? rect : nil
    }

    private func rememberArea(_ target: CaptureTarget) {
        guard case .area(let rect) = target else { return }
        let frames = displayFrames(for: rect)
        guard let display = frames.keys.compactMap({ UInt32($0) }).min() else { return }
        let bounds = CGDisplayBounds(display)
        let local = rect.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
        var saved: [String: Any] = ["display": display, "rect": NSStringFromRect(local)]
        if !bounds.contains(rect) {
            saved["layout"] = frames.mapValues { NSStringFromRect($0.offsetBy(dx: -rect.minX, dy: -rect.minY)) }
        }
        defaults.set(saved, forKey: "lastCaptureArea")
        toolbar.refresh()
    }

    private func displayFrames(for rect: CGRect) -> [String: CGRect] {
        var frames: [String: CGRect] = [:]
        for screen in NSScreen.screens {
            guard let display = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            else { continue }
            let bounds = CGDisplayBounds(display)
            if !bounds.intersection(rect).isEmpty {
                frames[String(display)] = bounds
            }
        }
        return frames
    }

    @objc private func recordFull() { record { .fullScreen(displayID: self.pointerDisplay()) } }
    @objc private func recordWindow() { record { await Picker.pickWindow().map { .window(id: $0) } } }
    private lazy var toolbar: CaptureToolbar = CaptureToolbar(
        perform: { [weak self] action in
            guard let self, let entry = self.captureItems[action], let selector = entry.action else { return }
            NSApp.sendAction(selector, to: self, from: entry)
            self.toolbar.refresh()
        },
        isEnabled: { [weak self] action in
            guard let self, let entry = self.captureItems[action] else { return false }
            return self.validateMenuItem(entry)
        },
        shortcutLabel: { [weak self] action in
            self?.hotKeys.shortcut(for: action)?.label
        },
        openLastShot: { [weak self] in
            self?.editLast()
        },
        hasLastShot: { [weak self] in
            guard let self else { return false }
            return (self.lastShot ?? Output.latestShot()) != nil
        },
        openFolder: { [weak self] in
            self?.openFolder()
        })

    @objc private func toggleToolbar() {
        toolbar.toggle()
        defaults.set(toolbar.isVisible, forKey: "showCaptureBar")
        updateToggles()
    }

    @objc private func recordLastArea() {
        guard let rect = lastArea else { return }
        record { .area(rect) }
    }
    @objc private func recordArea() { record { await Picker.pickArea(singleDisplay: true, freezeScreen: false).map { .area($0.rect) } } }

    private func ensureScreenAccess() async -> Bool {
        if Permission.hasScreenAccess { return true }
        if await Permission.checkScreenCaptureKit() { return true }
        Permission.requestScreenAccess()
        showPermissionAlert()
        return false
    }

    private func showPermissionAlert() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Shotman needs screen permission"
        alert.informativeText = "Allow Shotman in System Settings > Privacy & Security > Screen & System Audio Recording, then reopen Shotman."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    private func shoot(_ target: @escaping @MainActor () async -> CaptureTarget?) {
        Task { @MainActor in
            guard await ensureScreenAccess() else { return }
            guard let t = await target() else { return }
            await countdown()
            do {
                let url = try await Capture.screenshot(t, to: nil)
                rememberArea(t)
                lastShot = url
                finished(url)
            } catch { showError(error) }
        }
    }

    private func record(_ target: @escaping @MainActor () async -> CaptureTarget?) {
        guard sessionState == .idle else { return }
        Task { @MainActor in
            guard sessionState == .idle, await ensureScreenAccess() else { return }
            guard sessionState == .idle, let t = await target() else { return }
            sessionState = .starting
            stopRequested = false
            setIcon(recording: true)
            toolbar.setRecording(active: true, elapsed: "00:00")
            await countdown()
            guard sessionState == .starting, activeRecorder == nil else { return }
            if stopRequested {
                stopRequested = false
                sessionState = .idle
                setIcon(recording: false)
                toolbar.setRecording(active: false)
                maybeReplyTerminate()
                return
            }
            let opts = RecordOptions(target: t, fps: defaults.bool(forKey: "fps60") ? 60 : 30,
                                     mic: defaults.bool(forKey: "recordMic"),
                                     systemAudio: defaults.bool(forKey: "recordSystemAudio"),
                                     showsCursor: showCursor)
            let rec = Recorder(options: opts)
            activeRecorder = rec
            rec.onFailure = { [weak self] error in
                Task { @MainActor [weak self] in
                    self?.handleFailure(recorder: rec, error: error)
                }
            }
            do {
                try await rec.start()
                rememberArea(t)
                guard activeRecorder === rec, sessionState == .starting else { return }
                if stopRequested {
                    await finish(rec)
                    if let e = pendingStartError {
                        pendingStartError = nil
                        showError(e)
                    }
                } else {
                    sessionState = .recording
                    RecordingOverlay.show(target: t, onStop: { [weak self] in self?.stopRecording() },
                                          onTick: { [weak self] elapsed in
                                              self?.statusItem.button?.title = " " + elapsed
                                              self?.toolbar.setRecording(active: true, elapsed: elapsed)
                                          })
                }
            } catch {
                guard activeRecorder === rec, sessionState == .starting else { return }
                activeRecorder = nil
                sessionState = .idle
                pendingStartError = nil
                setIcon(recording: false)
                toolbar.setRecording(active: false)
                showError(error)
            }
        }
    }

    private func handleFailure(recorder rec: Recorder, error: Error) {
        guard activeRecorder === rec else { return }
        switch sessionState {
        case .recording:
            sessionState = .stopping
            RecordingOverlay.hide()
            statusItem.button?.title = ""
            setIcon(recording: false)
            toolbar.setRecording(active: false)
            Task { @MainActor in
                if let url = try? await rec.stop() { finished(url) }
                activeRecorder = nil
                sessionState = .idle
                toolbar.refresh()
                showError(error)
                maybeReplyTerminate()
            }
        case .starting:
            stopRequested = true
            pendingStartError = error
        default:
            break
        }
    }

    private func finish(_ rec: Recorder) async {
        sessionState = .stopping
        RecordingOverlay.hide()
        statusItem.button?.title = ""
        setIcon(recording: false)
        toolbar.setRecording(active: false)
        do {
            let url = try await rec.stop()
            activeRecorder = nil
            sessionState = .idle
            toolbar.refresh()
            if let e = pendingStartError {
                pendingStartError = nil
                showError(e)
            } else {
                finished(url)
            }
        } catch {
            activeRecorder = nil
            sessionState = .idle
            pendingStartError = nil
            toolbar.refresh()
            showError(error)
        }
        maybeReplyTerminate()
    }

    @objc private func stopRecording() {
        switch sessionState {
        case .starting:
            stopRequested = true
        case .recording:
            guard let rec = activeRecorder else { return }
            Task { @MainActor in
                await finish(rec)
            }
        default:
            break
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        switch sessionState {
        case .idle:
            return .terminateNow
        case .starting:
            stopRequested = true
            terminatePending = true
            return .terminateLater
        case .recording:
            guard let rec = activeRecorder else { return .terminateNow }
            terminatePending = true
            Task { @MainActor in
                await finish(rec)
            }
            return .terminateLater
        case .stopping:
            terminatePending = true
            return .terminateLater
        }
    }

    private func maybeReplyTerminate() {
        guard terminatePending else { return }
        terminatePending = false
        NSApp.reply(toApplicationShouldTerminate: true)
    }

    @objc private func editLast() {
        guard let url = lastShot ?? Output.latestShot() else {
            showError(ShotmanError.badArgument("no shot yet"))
            return
        }
        Editor.open(url: url)
    }

    @objc private func editClipboard() {
        guard let image = Output.readClipboardImage() else {
            showError(ShotmanError.badArgument("no image on clipboard"))
            return
        }
        Editor.open(image: image, title: "Clipboard")
    }

    @objc private func pinLast() {
        guard let url = lastShot ?? Output.latestShot() else {
            showError(ShotmanError.badArgument("no shot yet"))
            return
        }
        PinnedWindow.pin(url: url)
    }

    @objc private func pinClipboard() {
        guard let image = Output.readClipboardImage() else {
            showError(ShotmanError.badArgument("no image on clipboard"))
            return
        }
        PinnedWindow.pin(image: image)
    }

    @objc private func openFolder() {
        let dir = Output.defaultDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    @objc private func quit() { NSApp.terminate(nil) }

    private func showError(_ error: Error) {
        if Permission.isScreenDenied(error) { return showPermissionAlert() }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Shotman"
        alert.informativeText = String(describing: error)
        alert.runModal()
    }
}

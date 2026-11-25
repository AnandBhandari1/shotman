import AppKit
import Carbon
import ShotmanCore

@MainActor
final class AppController: NSObject, NSMenuItemValidation, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var recorder: Recorder?
    private var lastShot: URL?
    private let defaults = UserDefaults.standard
    private var micItem: NSMenuItem!
    private var sysItem: NSMenuItem!
    private var fpsItem: NSMenuItem!
    private var previewItem: NSMenuItem!
    private let recentMenu = NSMenu()

    func start() {
        setIcon(recording: false)
        let menu = NSMenu()
        menu.autoenablesItems = true
        let keys = ["1", "2", "3", "4", "5", "6"]
        let titles = ["Screenshot Full Screen", "Screenshot Window", "Screenshot Area",
                      "Record Full Screen", "Record Window", "Record Area"]
        let selectors: [Selector] = [#selector(shotFull), #selector(shotWindow), #selector(shotArea),
                                     #selector(recordFull), #selector(recordWindow), #selector(recordArea)]
        for i in 0..<6 {
            if i == 3 { menu.addItem(.separator()) }
            menu.addItem(item(titles[i], selectors[i], key: keys[i]))
        }
        menu.addItem(item("Stop Recording", #selector(stopRecording), key: "0"))
        menu.addItem(.separator())
        micItem = item("Record Microphone", #selector(toggleMic), key: "")
        sysItem = item("Record System Sound", #selector(toggleSys), key: "")
        fpsItem = item("60 fps", #selector(toggleFps), key: "")
        previewItem = item("Open Window After Capture", #selector(togglePreview), key: "")
        [micItem, sysItem, fpsItem, previewItem].forEach { menu.addItem($0!) }
        menu.addItem(.separator())
        menu.addItem(item("Edit Last Shot", #selector(editLast), key: ""))
        let recent = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        recent.submenu = recentMenu
        recentMenu.delegate = self
        menu.addItem(recent)
        menu.addItem(item("Open Captures Folder", #selector(openFolder), key: ""))
        menu.addItem(item("Quit", #selector(quit), key: "q", plain: true))
        statusItem.menu = menu
        updateToggles()

        let mods = controlKey | optionKey | cmdKey
        let codes = [kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6]
        let actions: [() -> Void] = [
            { [weak self] in self?.stopRecording() }, { [weak self] in self?.shotFull() },
            { [weak self] in self?.shotWindow() }, { [weak self] in self?.shotArea() },
            { [weak self] in self?.recordFull() }, { [weak self] in self?.recordWindow() },
            { [weak self] in self?.recordArea() },
        ]
        for (i, code) in codes.enumerated() {
            HotKeys.register(id: UInt32(i + 1), keyCode: code, modifiers: mods, action: actions[i])
        }
    }

    private func item(_ title: String, _ sel: Selector, key: String, plain: Bool = false) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        it.target = self
        if !key.isEmpty && !plain { it.keyEquivalentModifierMask = [.control, .option, .command] }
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
        previewItem.state = openWindowAfterCapture ? .on : .off
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(stopRecording) { return recorder != nil }
        if [#selector(recordFull), #selector(recordWindow), #selector(recordArea)].contains(menuItem.action) {
            return recorder == nil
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
    @objc private func togglePreview() {
        defaults.set(!openWindowAfterCapture, forKey: "openWindowAfterCapture")
        updateToggles()
    }

    private var openWindowAfterCapture: Bool {
        defaults.object(forKey: "openWindowAfterCapture") as? Bool ?? true
    }

    private func finished(_ url: URL) {
        Output.copyToClipboard(fileURL: url)
        if openWindowAfterCapture { PreviewWindow.show(url: url) }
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

    @objc private func shotFull() { shoot { .fullScreen() } }
    @objc private func shotWindow() { shoot { await Picker.pickWindow().map { .window(id: $0) } } }
    @objc private func shotArea() { shoot { await Picker.pickArea().map { .area($0) } } }
    @objc private func recordFull() { record { .fullScreen() } }
    @objc private func recordWindow() { record { await Picker.pickWindow().map { .window(id: $0) } } }
    @objc private func recordArea() { record { await Picker.pickArea().map { .area($0) } } }

    private func ensureScreenAccess() -> Bool {
        if Permission.hasScreenAccess { return true }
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
        guard ensureScreenAccess() else { return }
        Task { @MainActor in
            guard let t = await target() else { return }
            do {
                let url = try await Capture.screenshot(t, to: nil)
                lastShot = url
                finished(url)
            } catch { showError(error) }
        }
    }

    private func record(_ target: @escaping @MainActor () async -> CaptureTarget?) {
        guard recorder == nil, ensureScreenAccess() else { return }
        Task { @MainActor in
            guard let t = await target() else { return }
            let opts = RecordOptions(target: t, fps: defaults.bool(forKey: "fps60") ? 60 : 30,
                                     mic: defaults.bool(forKey: "recordMic"),
                                     systemAudio: defaults.bool(forKey: "recordSystemAudio"))
            let rec = Recorder(options: opts)
            recorder = rec
            setIcon(recording: true)
            do {
                try await rec.start()
                RecordingOverlay.show(target: t, onStop: { [weak self] in self?.stopRecording() },
                                      onTick: { [weak self] in self?.statusItem.button?.title = " " + $0 })
            } catch {
                recorder = nil
                setIcon(recording: false)
                showError(error)
            }
        }
    }

    @objc private func stopRecording() {
        guard let rec = recorder else { return }
        recorder = nil
        setIcon(recording: false)
        RecordingOverlay.hide()
        statusItem.button?.title = ""
        Task { @MainActor in
            do {
                let url = try await rec.stop()
                finished(url)
            } catch { showError(error) }
        }
    }

    @objc private func editLast() {
        guard let url = lastShot ?? Output.latestShot() else {
            showError(ShotmanError.badArgument("no shot yet"))
            return
        }
        Editor.open(url: url)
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

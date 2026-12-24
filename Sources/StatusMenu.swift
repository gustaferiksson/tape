import AppKit
import SwiftUI
import TapeCore

@MainActor @Observable
final class MenuHighlight {
    var item: NSUserInterfaceItemIdentifier?
}

@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    static let width: CGFloat = 300
    static let badgeSize: CGFloat = 26
    static let recordItem = NSUserInterfaceItemIdentifier("record")
    static let reduceEchoItem = NSUserInterfaceItemIdentifier("reduceEcho")

    private static let dateFormatter = {
        let formatter = DateFormatter()
        formatter.doesRelativeDateFormatting = true
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    // Drawn per appearance, so the neutral fill follows light and dark.
    private static let recentBadge = NSImage(size: NSSize(width: badgeSize, height: badgeSize), flipped: false) { @Sendable rect in
        NSColor.labelColor.withAlphaComponent(0.1).setFill()
        NSBezierPath(ovalIn: rect).fill()
        guard let glyph = NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold).applying(.init(paletteColors: [.labelColor])))
        else { return true }
        glyph.draw(in: NSRect(x: rect.midX - glyph.size.width / 2, y: rect.midY - glyph.size.height / 2, width: glyph.size.width, height: glyph.size.height))
        return true
    }

    let menu = NSMenu()
    let highlight = MenuHighlight()
    let microphone = DefaultMicrophone()
    private let recorder: Recorder
    private let settings: AppSettings
    private let updater: AppUpdater
    private let recent: RecentRecordings
    private let transcriber: Transcriber
    private var statusItem: NSStatusItem?

    init(recorder: Recorder, settings: AppSettings, updater: AppUpdater, recent: RecentRecordings, transcriber: Transcriber) {
        self.recorder = recorder
        self.transcriber = transcriber
        self.settings = settings
        self.updater = updater
        self.recent = recent
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        menu.minimumWidth = Self.width
    }

    func install() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.menu = menu
        statusItem = item
        Task { [recorder] in
            for await (phase, elapsed) in Observations({ (recorder.phase, recorder.elapsed) }) {
                item.button?.image = menuBarImage(phase: phase, elapsed: elapsed)
            }
        }
        Task { [settings, recorder] in
            for await isVisible in Observations({ settings.showMenuBarIcon || recorder.isActive }) {
                item.isVisible = isVisible
            }
        }
        Task { [recorder, recent] in
            for await _ in Observations({ recorder.isActive }) {
                recent.refresh()
            }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        recorder.refreshPermissions()
        recent.refresh()
        microphone.refresh()
        rebuild()
    }

    func menuWillOpen(_ menu: NSMenu) {
        microphone.startListening()
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        highlight.item = item?.identifier
    }

    func menuDidClose(_ menu: NSMenu) {
        highlight.item = nil
        microphone.stopListening()
    }

    func rebuild() {
        let isActive = recorder.isActive
        var items = [recordItem()]
        if let notice = microphone.isOffByLid && !isActive ? Notice.lidClosed : recorder.notice {
            let item = viewItem(NSHostingView(rootView: NoticeRow(notice: notice)))
            items.append(item)
            if let pane = notice.privacyPane {
                items.append(actionItem("Open Privacy Settings…", #selector(openPrivacySettings), value: pane.url))
            }
        }
        items += [.separator(), reduceEchoItem(), .separator(), .sectionHeader(title: "Recent")]
        if let recordings = recent.items {
            items += recordings.isEmpty ? [disabledItem("No recordings yet.")] : recordings.flatMap(recentItems)
        }
        items += [actionItem("Show All Recordings…", #selector(openRecordingsFolder)), .separator()]
        if let staged = updater.staged {
            let install = actionItem(isActive ? "Tape \(staged.version) installs after recording" : "Install Tape \(staged.version) and Relaunch", #selector(installUpdate))
            install.isEnabled = !isActive
            items.append(install)
        }
        if NSEvent.modifierFlags.contains(.option) {
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
            if updater.staged != nil { items.append(.separator()) }
            items += [disabledItem("Tape \(version) (\(build))"), .separator()]
        }
        items += [
            actionItem("Tape Settings…", #selector(openSettings), key: ","),
            actionItem(isActive ? "Stop and Quit Tape" : "Quit Tape", #selector(NSApplication.terminate(_:)), key: "q", target: NSApp),
        ]
        menu.items = items
    }

    private func recordItem() -> NSMenuItem {
        let item = viewItem(MenuRowHostingView(rootView: RecordRow(recorder: recorder, microphone: microphone, highlight: highlight)))
        item.identifier = Self.recordItem
        item.title = recorder.startedAt == nil ? "Record Audio" : "Stop Recording"
        item.target = self
        item.action = #selector(toggleRecording)
        item.isEnabled = recorder.startedAt == nil ? recorder.phase == .idle : recorder.isRecording
        return item
    }

    private func reduceEchoItem() -> NSMenuItem {
        let item = viewItem(MenuRowHostingView(rootView: ReduceEchoRow(settings: settings, recorder: recorder, highlight: highlight)))
        item.identifier = Self.reduceEchoItem
        item.title = "Reduce Echo"
        item.target = self
        item.action = #selector(toggleReduceEcho)
        item.isEnabled = recorder.phase == .idle
        return item
    }

    private func recentItems(_ recording: RecentRecordings.Item) -> [NSMenuItem] {
        let title = Self.dateFormatter.string(from: recording.startedAt)
        let transcriptStatus = if transcriber.transcribing == recording.url {
            "Transcribing \(Int(transcriber.fraction * 100))%"
        } else if transcriber.failed.contains(recording.url) {
            "Transcription failed"
        } else {
            nil as String?
        }
        let subtitle = [recording.duration.map(ElapsedTime.clock), transcriptStatus].compactMap { $0 }

        let item = actionItem(title, #selector(openRecording), value: recording.url)
        item.subtitle = subtitle.isEmpty ? nil : subtitle.joined(separator: " · ")
        item.image = Self.recentBadge
        if #available(macOS 27, *) { item.preferredImageVisibility = .visible }

        let transcript = recording.url.deletingPathExtension().appendingPathExtension("txt")
        guard FileManager.default.fileExists(atPath: transcript.path) else { return [item] }
        let alternate = actionItem(title, #selector(openRecording), value: transcript)
        alternate.subtitle = "Transcript"
        alternate.image = Self.recentBadge
        alternate.isAlternate = true
        alternate.keyEquivalentModifierMask = .option
        if #available(macOS 27, *) { alternate.preferredImageVisibility = .visible }
        return [item, alternate]
    }

    private func viewItem(_ view: NSView) -> NSMenuItem {
        view.setFrameSize(view.fittingSize)
        let item = NSMenuItem()
        item.view = view
        item.isEnabled = false
        return item
    }

    private func actionItem(_ title: String, _ action: Selector, key: String = "", target: AnyObject? = nil, value: Any? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = target ?? self
        item.representedObject = value
        // macOS assigns symbols to items like Settings… and Quit, and 27 shows only some of them; Wi-Fi's menu shows none.
        if #available(macOS 27, *) { item.preferredImageVisibility = .hidden }
        return item
    }

    private func disabledItem(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    @objc private func toggleRecording() {
        menu.cancelTracking()
        Task { await recorder.toggle() }
    }

    @objc private func toggleReduceEcho() {
        guard recorder.phase == .idle else { return }
        settings.reducesEcho.toggle()
    }

    @objc private func openRecording(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL, FileManager.default.fileExists(atPath: url.path) else { return recent.refresh() }
        NSWorkspace.shared.open(url)
    }

    @objc private func openPrivacySettings(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func openRecordingsFolder() {
        let folder = FileManager.default.fileExists(atPath: settings.saveFolder.path) ? settings.saveFolder : AppSettings.defaultFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }

    @objc private func installUpdate() {
        updater.installAndRelaunch()
    }

    @objc private func openSettings() {
        showSettingsWindow()
    }
}

// Custom menu item views get mouse events but no action; sending it here matches a standard item's click.
private final class MenuRowHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    override func mouseUp(with event: NSEvent) {
        guard let item = enclosingMenuItem, item.isEnabled, let action = item.action else { return }
        NSApp.sendAction(action, to: item.target, from: item)
    }
}

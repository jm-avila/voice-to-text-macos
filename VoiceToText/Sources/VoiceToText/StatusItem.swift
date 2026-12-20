import AppKit
import VoiceToTextKit

/// The menu bar icon and its menu. The icon follows the dictation:
///   waveform          ready (with a badge: the last try failed and the menu hasn't been
///                     opened since, or the mic or Accessibility is missing)
///   mic, dimmed       the mic is opening: don't talk yet
///   record, 0:07      the mic is live, and the time
///   ellipsis          transcribing
///   checkmark / ✕     for a moment after a paste or copy, or a failure
/// It always shows while the app runs, so Settings is a click away.
final class StatusItem: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private let dictation: Dictation
    private let hotkeys: HotkeyCenter
    private let permissions: Permissions
    private let openSettings: () -> Void
    /// The SF Symbol on screen, for the self-test.
    private(set) var symbolName = ""
    /// The time beside the icon while recording; "" otherwise.
    private(set) var title = ""
    /// The last try failed and the menu hasn't been opened since.
    var hasFailureBadge: Bool { dictation.lastError != nil && dictation.failures > seenFailures }
    /// The mic or Accessibility is missing. The badge stays until it is allowed.
    var needsAccess: Bool { !permissions.missing.isEmpty }
    var isShown: Bool { item.isVisible }
    /// The icon's window, for snapshots.
    var window: NSWindow? { item.button?.window }
    private var seenFailures = 0
    /// Ticks the time while recording.
    private var timer: Timer?

    init(dictation: Dictation, hotkeys: HotkeyCenter, permissions: Permissions, openSettings: @escaping () -> Void) {
        self.dictation = dictation
        self.permissions = permissions
        self.hotkeys = hotkeys
        self.openSettings = openSettings
        super.init()
        menu.delegate = self
        item.menu = menu
        refresh()
    }

    /// After any change of state, notice, or settings.
    func refresh() {
        let recording = dictation.state.name == "recording"
        if recording, timer == nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.redraw() } }
            // .common: it keeps ticking while the menu is open.
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } else if !recording {
            timer?.invalidate()
            timer = nil
        }
        redraw()
    }

    private func redraw() {
        guard let button = item.button else { return }
        let tip: String
        title = ""
        switch (dictation.state, dictation.notice) {
        case (.idle, .pasted?), (.idle, .copied?):
            (symbolName, tip) = ("checkmark", "Done")
        case (.idle, .error?):
            (symbolName, tip) = ("xmark", "Failed")
        case (.idle, _) where needsAccess:
            symbolName = "waveform.badge.exclamationmark"
            tip = "VoiceToText needs \(permissions.missing.map(\.title).joined(separator: " and ")). Open the menu"
        case (.idle, _) where hasFailureBadge:
            (symbolName, tip) = ("waveform.badge.exclamationmark", "VoiceToText: the last try failed. Open the menu")
        case (.idle, _):
            (symbolName, tip) = ("waveform", "VoiceToText: press \(hotkeys.combo.symbols) to dictate")
        case (.starting, _):
            (symbolName, tip) = ("mic", "Opening the mic. Wait to talk")
        case (.recording, _):
            (symbolName, tip) = ("record.circle", "Recording. Press \(hotkeys.combo.symbols) to stop")
            title = Elapsed.text(dictation.elapsed)
        case (.transcribing, _):
            (symbolName, tip) = ("ellipsis", permissions.waiting(for: dictation.settings.model) ?? "Transcribing")
        }
        button.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: tip)
        button.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        button.attributedTitle = NSAttributedString(string: title.isEmpty ? "" : " \(title)", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular),
        ])
        button.appearsDisabled = dictation.state == .starting
        button.toolTip = tip
    }

    // MARK: Menu

    func menuWillOpen(_ menu: NSMenu) {
        seenFailures = dictation.failures
    }

    func menuDidClose(_ menu: NSMenu) {
        refresh()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        dictation.reloadHistory()
        for need in permissions.missing {
            let item = action(need.menuTitle) { [permissions] in permissions.fix(need) }
            item.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
            menu.addItem(item)
        }
        menu.addItem(.sectionHeader(title: headline))
        switch dictation.state {
        case .idle:
            menu.addItem(action("Start Dictation") { [dictation] in
                Task { await dictation.toggle() }
            })
            if dictation.canRetry {
                menu.addItem(action("Retry Last Recording") { [dictation] in
                    Task { _ = try? await dictation.retry(paste: true) }
                })
            }
        case .starting, .recording:
            if case .recording = dictation.state {
                menu.addItem(action("Stop and Paste") { [dictation] in
                    Task { _ = try? await dictation.stop(paste: true) }
                })
            }
            menu.addItem(action("Cancel Recording") { [dictation] in Task { await dictation.cancel() } })
        case .transcribing:
            // A long wait (Parakeet's first download): stop waiting; Retry sends it again later.
            menu.addItem(action("Cancel Transcription") { [dictation] in Task { await dictation.cancel() } })
        }
        // One click between the languages. Unified English ignores it.
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "Language"))
        let current = dictation.settings.language
        for code in DictationSettings.languages {
            let item = action(SettingsView.languageName(code)) { [dictation] in dictation.settings.language = code }
            item.state = code == current ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.separator())
        menu.addItem(action("Settings…", key: ",") { [openSettings] in openSettings() })
        menu.addItem(action("Quit VoiceToText", key: "q") { NSApp.terminate(nil) })
    }

    private var headline: String {
        switch dictation.state {
        case .idle: dictation.lastError.map { "Last try failed: \(Self.short($0))" } ?? "Press \(hotkeys.combo.symbols) to dictate"
        case .starting: "Opening the mic…"
        case .recording: "Recording \(Elapsed.text(dictation.elapsed))"
        case .transcribing: permissions.waiting(for: dictation.settings.model) ?? "Transcribing…"
        }
    }

    static func short(_ text: String, limit: Int = 48) -> String {
        text.count <= limit ? text : String(text.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    private func action(_ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = .command,
                        run: @escaping () -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(MenuAction.fire), keyEquivalent: key)
        let action = MenuAction(run)
        item.target = action
        // The target is weak; the item keeps the action alive.
        item.representedObject = action
        item.keyEquivalentModifierMask = modifiers
        return item
    }
}

/// The target of a menu item that runs a closure.
private final class MenuAction: NSObject {
    private let run: () -> Void

    init(_ run: @escaping () -> Void) { self.run = run }

    @objc func fire() { run() }
}

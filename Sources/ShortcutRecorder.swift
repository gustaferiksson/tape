import Carbon.HIToolbox
import SwiftUI
import TapeCore

struct ShortcutRecorder: View {
    private static let modifiers: [(flag: NSEvent.ModifierFlags, carbon: Int)] = [
        (.control, controlKey), (.option, optionKey), (.shift, shiftKey), (.command, cmdKey),
    ]

    @Binding var combination: KeyCombination?
    @Binding var isCapturing: Bool
    @State private var monitor: Any?
    @State private var hint: String?

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Button {
                if monitor == nil { startCapturing() } else { stopCapturing() }
            } label: {
                Text(monitor != nil ? "Type Shortcut" : combination?.glyphs ?? "None")
                    .foregroundStyle(monitor != nil || combination == nil ? .secondary : .primary)
                    .frame(width: 120, height: 24)
                    .background(.quaternary, in: .rect(cornerRadius: 8))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(monitor != nil ? Color.accentColor : .clear, lineWidth: 2)
                    }
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Shortcut")
            .accessibilityValue(monitor != nil ? "Recording" : combination?.displayName ?? "None")
            .accessibilityHint(monitor != nil ? "Press a key combination with at least one modifier, Delete to clear, or Escape to cancel." : "Press to record a new shortcut.")
            if let hint {
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .onDisappear(perform: stopCapturing)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in stopCapturing() }
    }

    private func startCapturing() {
        isCapturing = true
        hint = "Press a combination, ⌫ to clear, or Esc to cancel."
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { capture(event) }
            return nil
        }
    }

    private func stopCapturing() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        hint = nil
        isCapturing = false
    }

    private func capture(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let carbonModifiers = Self.modifiers.filter { flags.contains($0.flag) }.reduce(0) { $0 | $1.carbon }
        if carbonModifiers == 0, Int(event.keyCode) == kVK_Escape {
            stopCapturing()
            return
        }
        if carbonModifiers == 0, Int(event.keyCode) == kVK_Delete || Int(event.keyCode) == kVK_ForwardDelete {
            combination = nil
            stopCapturing()
            AccessibilityNotification.Announcement("Shortcut cleared").post()
            return
        }
        guard carbonModifiers != 0 else {
            hint = "Include at least one modifier: ⌃, ⌥, ⇧ or ⌘."
            return
        }
        guard let captured = KeyCombination(keyCode: Int(event.keyCode), carbonModifiers: carbonModifiers) else {
            hint = "Use a letter, number, Space, Return, Tab or F1–F12."
            return
        }
        combination = captured
        stopCapturing()
        AccessibilityNotification.Announcement("Shortcut set to \(captured.displayName)").post()
    }
}

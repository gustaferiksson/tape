import Foundation
import Observation
import TapeCore

@MainActor @Observable
final class AppSettings {
    static let shared: AppSettings = {
        #if DEBUG
        if SettingsSnapshot.output != nil || LabelSnapshot.output != nil || MenuSnapshot.output != nil || TranscribeRun.arguments != nil {
            let suite = "dev.gustaf.tape.snapshot"
            UserDefaults.standard.removePersistentDomain(forName: suite)
            return AppSettings(store: UserDefaults(suiteName: suite) ?? .standard)
        }
        #endif
        return AppSettings(store: .standard)
    }()

    static let defaultFolder = URL.moviesDirectory.appending(path: "Tape", directoryHint: .isDirectory)

    @ObservationIgnored let store: UserDefaults

    var customFolder: URL? { didSet { store.set(customFolder?.path, forKey: "saveFolder") } }

    var showMenuBarIcon: Bool { didSet { store.set(showMenuBarIcon, forKey: "showMenuBarIcon") } }

    var reducesEcho: Bool { didSet { store.set(reducesEcho, forKey: "reduceEcho") } }

    var transcribes: Bool { didSet { store.set(transcribes, forKey: "transcribe") } }

    var transcribesDuringRecording: Bool { didSet { store.set(transcribesDuringRecording, forKey: "transcribeDuringRecording") } }

    var transcriptionModel: String? { didSet { store.set(transcriptionModel, forKey: "transcriptionModel") } }

    var transcriptionCompute: String? { didSet { store.set(transcriptionCompute, forKey: "transcriptionCompute") } }

    var recordShortcut: KeyCombination? { didSet { store.set(recordShortcut?.description, forKey: "recordShortcut") } }

    var isCapturingShortcut = false

    var isShortcutTaken = false

    var saveFolder: URL { customFolder ?? Self.defaultFolder }

    init(store: UserDefaults) {
        store.register(defaults: ["showMenuBarIcon": true])
        self.store = store
        showMenuBarIcon = store.bool(forKey: "showMenuBarIcon")
        customFolder = store.string(forKey: "saveFolder").map { URL(filePath: $0, directoryHint: .isDirectory) }
        reducesEcho = store.bool(forKey: "reduceEcho")
        transcribes = store.bool(forKey: "transcribe")
        transcribesDuringRecording = store.bool(forKey: "transcribeDuringRecording")
        transcriptionModel = store.string(forKey: "transcriptionModel")
        transcriptionCompute = store.string(forKey: "transcriptionCompute")
        recordShortcut = store.string(forKey: "recordShortcut").flatMap(KeyCombination.init)
    }
}

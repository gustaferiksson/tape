import AVFoundation
import AppKit
import SwiftUI
import TapeCore
import WidgetKit

@MainActor @Observable
final class Recorder {
    static let shared = Recorder(settings: .shared)

    enum Phase: Equatable {
        case idle
        case starting
        case recording(since: Date)
        case stopping(since: Date)
    }

    private static let minimumFreeBytesToStart: Int64 = 500_000_000
    private static let minimumFreeBytesWhileRecording: Int64 = 200_000_000
    private static let minimumAudioFileBytes = 4096
    private static let minimumSecondsForMicrophoneNotice = 5

    private(set) var phase = Phase.idle
    private(set) var elapsed = 0
    private(set) var notice: Notice?
    private(set) var microphoneName: String?
    private(set) var isMicrophoneSilent = false
    private(set) var isSavingToFallback = false
    private(set) var recordingURL: URL?
    private(set) var lastRecording: URL? {
        didSet { settings.store.set(lastRecording?.path, forKey: "lastRecording") }
    }

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored var onSave: (URL) -> Void = { _ in }
    @ObservationIgnored var levelsFile: (URL) -> URL? = { _ in nil }
    @ObservationIgnored private var session: CaptureSession?
    @ObservationIgnored private var sessionID: UUID?
    @ObservationIgnored private var lastDiskCheck = Date.distantPast
    @ObservationIgnored private var recordingVolume = ""
    @ObservationIgnored private var fallbackFrom: String?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var activity: NSObjectProtocol?

    var isActive: Bool {
        if case .recording = phase { return true }
        if case .stopping = phase { return true }
        return false
    }

    var isRecording: Bool {
        if case .recording = phase { return true }
        return false
    }

    var startedAt: Date? {
        if case .recording(let since) = phase { return since }
        if case .stopping(let since) = phase { return since }
        return nil
    }

    init(settings: AppSettings) {
        self.settings = settings
        lastRecording = settings.store.string(forKey: "lastRecording").map { URL(filePath: $0) }
    }

    func start() async {
        guard phase == .idle else { return }
        let microphoneAccess = AVCaptureDevice.authorizationStatus(for: .audio)
        if microphoneAccess == .denied || microphoneAccess == .restricted {
            notice = .microphoneDenied
            NSWorkspace.shared.open(PrivacyPane.microphone.url)
            return
        }
        phase = .starting
        if microphoneAccess == .notDetermined, !(await AVCaptureDevice.requestAccess(for: .audio)) {
            notice = .microphoneDenied
            phase = .idle
            return
        }

        let folder = writableFolder()
        guard let space = Self.freeSpace(at: folder), space.bytes >= Self.minimumFreeBytesToStart else {
            notice = .notEnoughSpace(volume: Self.freeSpace(at: folder)?.volume ?? folder.lastPathComponent)
            phase = .idle
            return
        }
        let url = RecordingFile.url(in: folder, startedAt: .now, fileExtension: "m4a") { FileManager.default.fileExists(atPath: $0.path) }
        settings.store.set(["path": url.path, "pid": Int(getpid())], forKey: "inProgressRecording")
        let id = UUID()
        sessionID = id
        let session = try? CaptureSession(url: url, levelsURL: levelsFile(url), probesTap: settings.store.bool(forKey: "systemAudioConfirmed"), makeEchoCanceller: settings.reducesEcho ? EchoCanceller.init : nil) { [weak self] event in
            Task { @MainActor in self?.handle(event, from: id) }
        }
        guard let session, (try? await session.start()) != nil else {
            sessionID = nil
            _ = await session?.finish()
            try? FileManager.default.removeItem(at: url)
            if let levels = levelsFile(url) { try? FileManager.default.removeItem(at: levels) }
            settings.store.removeObject(forKey: "inProgressRecording")
            notice = .stopped(.audioFailed)
            phase = .idle
            return
        }

        self.session = session
        recordingURL = url
        recordingVolume = space.volume
        notice = nil
        isMicrophoneSilent = false
        elapsed = 0
        let since = Date.now
        phase = .recording(since: since)
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Recording a call")
        lastDiskCheck = .now
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick(since: since) }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        AccessibilityNotification.Announcement("Recording started").post()
    }

    func toggle() async {
        if startedAt == nil {
            await start()
        } else if elapsed > 0 {
            await stop()
        }
    }

    func updateControl() {
        UserDefaults(suiteName: TapeDefaults.suiteName)?.set(isRecording, forKey: TapeDefaults.isRecordingKey)
        ControlCenter.shared.reloadControls(ofKind: TapeDefaults.controlKind)
    }

    func stop(reason: StopReason? = nil) async {
        guard case .recording(let since) = phase, let session, let url = recordingURL else { return }
        phase = .stopping(since: since)
        timer?.invalidate()
        let heard = await session.finish()
        let systemAudioWasConfirmed = settings.store.bool(forKey: "systemAudioConfirmed")
        if heard.systemAudio { settings.store.set(true, forKey: "systemAudioConfirmed") }
        if ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) < Self.minimumAudioFileBytes {
            try? FileManager.default.removeItem(at: url)
            if let levels = levelsFile(url) { try? FileManager.default.removeItem(at: levels) }
        } else {
            lastRecording = url
            if heard.systemAudio || heard.microphone {
                onSave(url)
            } else if let levels = levelsFile(url) {
                try? FileManager.default.removeItem(at: levels)
            }
        }
        notice = reason.map(Notice.stopped)
            ?? fallbackFrom.map { Notice.fellBack(folder: $0) }
            ?? ((isMicrophoneSilent || !heard.microphone) && elapsed >= Self.minimumSecondsForMicrophoneNotice ? .microphoneSilent : nil)
            ?? (!heard.systemAudio && !systemAudioWasConfirmed && elapsed >= 60 ? .noSystemAudio : nil)
        finishCleanup()
        AccessibilityNotification.Announcement(reason.map { Notice.stopped($0).text } ?? "Recording saved").post()
    }

    func recoverInterruptedRecording() async {
        guard phase == .idle, let marker = settings.store.dictionary(forKey: "inProgressRecording"), let path = marker["path"] as? String else { return }
        if let pid = marker["pid"] as? Int, pid != Int(getpid()),
           NSRunningApplication(processIdentifier: pid_t(pid))?.bundleIdentifier == Bundle.main.bundleIdentifier {
            return
        }
        settings.store.removeObject(forKey: "inProgressRecording")
        let url = URL(filePath: path)
        guard FileManager.default.fileExists(atPath: path) else { return }
        if ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) < Self.minimumAudioFileBytes {
            try? FileManager.default.removeItem(at: url)
            return
        }
        if let duration = try? await AVURLAsset(url: url).load(.duration), duration.seconds < 1 {
            try? FileManager.default.removeItem(at: url)
            return
        }
        guard phase == .idle else { return }
        lastRecording = url
        notice = .recovered(name: RecordingFile.displayName(of: url))
    }

    func refreshPermissions() {
        guard notice == .microphoneDenied, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
        notice = nil
    }

    #if DEBUG
    func simulate(since: Date?, microphone: String?, notice: Notice?, recording: URL? = nil, microphoneSilent: Bool = false) {
        phase = since.map { .recording(since: $0) } ?? .idle
        recordingURL = recording
        elapsed = since.map { Int(Date.now.timeIntervalSince($0)) } ?? 0
        microphoneName = microphone
        isMicrophoneSilent = microphoneSilent
        self.notice = notice
    }
    #endif

    private func handle(_ event: CaptureEvent, from id: UUID) {
        guard id == sessionID else { return }
        if case .microphone(let name) = event {
            microphoneName = name
            return
        }
        if case .microphoneSilent(let silent) = event {
            isMicrophoneSilent = silent
            return
        }
        if event == .systemAudioDenied {
            Task { await stopForDeniedSystemAudio() }
            return
        }
        Task { await stop(reason: event == .deviceFailed ? .audioFailed : failureReason()) }
    }

    private func stopForDeniedSystemAudio() async {
        guard recordingURL != nil else { return }
        await stop()
        notice = .systemAudioDenied
    }

    private func finishCleanup() {
        settings.store.removeObject(forKey: "inProgressRecording")
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        timer = nil
        session = nil
        sessionID = nil
        recordingURL = nil
        fallbackFrom = nil
        isSavingToFallback = false
        microphoneName = nil
        isMicrophoneSilent = false
        phase = .idle
    }

    private func tick(since: Date) {
        guard case .recording = phase else { return }
        elapsed = Int(Date.now.timeIntervalSince(since))
        guard Date.now.timeIntervalSince(lastDiskCheck) >= 30, let folder = recordingURL?.deletingLastPathComponent() else { return }
        lastDiskCheck = .now
        guard FileManager.default.fileExists(atPath: folder.path), let space = Self.freeSpace(at: folder) else {
            Task { await stop(reason: failureReason()) }
            return
        }
        guard space.bytes < Self.minimumFreeBytesWhileRecording else { return }
        Task { await stop(reason: .diskFull(volume: space.volume)) }
    }

    private func failureReason() -> StopReason {
        guard let folder = recordingURL?.deletingLastPathComponent(), FileManager.default.fileExists(atPath: folder.path) else {
            return .volumeDisconnected(volume: recordingVolume)
        }
        if let space = Self.freeSpace(at: folder), space.bytes < Self.minimumFreeBytesWhileRecording { return .diskFull(volume: space.volume) }
        return .writeFailed
    }

    private func writableFolder() -> URL {
        let fileManager = FileManager.default
        fallbackFrom = nil
        isSavingToFallback = false
        if let custom = settings.customFolder {
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: custom.path, isDirectory: &isDirectory), isDirectory.boolValue, fileManager.isWritableFile(atPath: custom.path) {
                return custom
            }
            fallbackFrom = custom.lastPathComponent
            isSavingToFallback = true
        }
        try? fileManager.createDirectory(at: AppSettings.defaultFolder, withIntermediateDirectories: true)
        return AppSettings.defaultFolder
    }

    private static func freeSpace(at folder: URL) -> (bytes: Int64, volume: String)? {
        guard let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeLocalizedNameKey]),
              let bytes = values.volumeAvailableCapacityForImportantUsage
        else { return nil }
        return (bytes, values.volumeLocalizedName ?? folder.lastPathComponent)
    }
}

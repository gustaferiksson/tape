import CryptoKit
import Foundation
import Observation

@MainActor @Observable
final class Transcriber {
    enum Install: Equatable, Sendable {
        case notInstalled
        case downloading(Double)
        case ready
        case failed(String)
    }

    struct Model: Decodable, Identifiable, Sendable {
        let id: String
        let name: String
        let compute: String
        let bytes: Int64
        let files: [File]
        let tokenizer: Tokenizer
    }

    struct File: Decodable, Sendable {
        let path: String
        let url: URL
        let bytes: Int64
        let sha256: String
    }

    struct Tokenizer: Decodable, Sendable {
        let files: [File]
    }

    private struct Catalog: Decodable {
        let models: [Model]
    }

    static let models: [Model] = {
        guard let url = Bundle.main.url(forResource: "TranscriptionModels", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let catalog = try? JSONDecoder().decode(Catalog.self, from: data)
        else { return [] }
        return catalog.models
    }()

    nonisolated static let defaultRoot = URL.applicationSupportDirectory.appending(path: "Tape/Transcription", directoryHint: .isDirectory)
    nonisolated private static let helperRequirement = "=anchor apple generic and certificate leaf[subject.OU] = \"82K3YC8HVF\" and identifier \"dev.gustaf.tape.transcriber\""

    private(set) var install = Install.notInstalled
    private(set) var transcribing: URL?
    private(set) var fraction = 0.0
    private(set) var failed: Set<URL> = []

    private struct CatchUp {
        var resume = 0.0
        var nextPass = 180
    }

    private struct HelperRun {
        let succeeded: Bool
        let resume: Double?
    }

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let recorder: Recorder
    @ObservationIgnored private let root: URL
    @ObservationIgnored private var queue: [URL] = []
    @ObservationIgnored private var installTarget: String?
    @ObservationIgnored private var installTask: Task<Void, Never>?
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var catchUpTask: Task<Void, Never>?
    @ObservationIgnored private var catchUps: [URL: CatchUp] = [:]
    @ObservationIgnored private var process: Process?

    var selectedModel: Model? {
        Self.models.first { $0.id == settings.transcriptionModel } ?? Self.models.first
    }

    init(settings: AppSettings, recorder: Recorder, root: URL = Transcriber.defaultRoot) {
        self.settings = settings
        self.recorder = recorder
        self.root = root
    }

    func start() {
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        for entry in entries where [".levels-", ".catchup-", ".chunk-"].contains(where: entry.hasPrefix) {
            try? FileManager.default.removeItem(at: root.appending(path: entry))
        }

        let settings = settings, recorder = recorder
        Task {
            for await _ in Observations({ (settings.transcribes, settings.transcriptionModel) }) {
                sync()
            }
        }
        Task {
            for await isActive in Observations({ recorder.isActive }) where !isActive {
                runNext()
            }
        }
        Task {
            for await _ in Observations({ (recorder.elapsed, settings.transcribesDuringRecording) }) {
                catchUp()
            }
        }
    }

    func enqueue(_ recording: URL) {
        let recording = recording.standardizedFileURL
        guard recording != transcribing, !queue.contains(recording) else { return }
        failed.remove(recording)
        queue.append(recording)
        runNext()
    }

    func download() {
        guard settings.transcribes, let model = selectedModel else { return }
        installTarget = model.id
        install = .downloading(0)
        let previous = installTask
        previous?.cancel()
        installTask = Task {
            await previous?.value
            await runInstall(model)
        }
    }

    func terminate() {
        process?.terminate()
    }

    #if DEBUG
    func simulate(install: Install, transcribing: URL? = nil, fraction: Double = 0, failed: Set<URL> = []) {
        self.install = install
        self.transcribing = transcribing
        self.fraction = fraction
        self.failed = failed
    }
    #endif

    private func sync() {
        guard settings.transcribes, let model = selectedModel else { return disable() }
        guard installTarget != model.id else { return }
        guard FileManager.default.fileExists(atPath: root.appending(path: "Models/\(model.id)").path) else {
            installTarget = nil
            installTask?.cancel()
            install = .notInstalled
            return
        }
        download()
    }

    private func disable() {
        queue = []
        catchUps = [:]
        failed = []
        transcribing = nil
        installTarget = nil
        install = .notInstalled
        runTask?.cancel()
        catchUpTask?.cancel()
        catchUpTask = nil
        process?.terminate()
        let previous = installTask
        previous?.cancel()
        let root = root
        installTask = Task {
            await previous?.value
            try? FileManager.default.removeItem(at: root)
        }
    }

    private func runInstall(_ model: Model) async {
        do {
            try await Self.installHelper(root: root)
            try await Self.installModel(model, root: root) { [weak self] fraction in
                Task { @MainActor in self?.advance(to: fraction) }
            }
            guard !Task.isCancelled else { return }
            prune(keeping: model.id)
            install = .ready
            runNext()
        } catch {
            guard !Task.isCancelled else { return }
            install = .failed(error.localizedDescription)
        }
    }

    private func advance(to fraction: Double) {
        guard case .downloading(let current) = install, fraction >= current + 0.01 else { return }
        install = .downloading(fraction)
    }

    private func prune(keeping id: String) {
        let models = root.appending(path: "Models", directoryHint: .isDirectory)
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: models.path)) ?? []
        for entry in entries where entry != id {
            try? FileManager.default.removeItem(at: models.appending(path: entry))
        }
    }

    private func runNext() {
        guard transcribing == nil, catchUpTask == nil, install == .ready, !recorder.isActive, let model = selectedModel, !queue.isEmpty else { return }
        let recording = queue.removeFirst()
        transcribing = recording
        fraction = 0
        runTask = Task { await transcribe(recording, with: model) }
    }

    private func catchUp() {
        guard settings.transcribes, settings.transcribesDuringRecording, install == .ready, transcribing == nil, catchUpTask == nil,
              recorder.isRecording, let recording = recorder.recordingURL?.standardizedFileURL, let model = selectedModel
        else { return }

        var state = catchUps[recording] ?? CatchUp()
        guard recorder.elapsed >= state.nextPass else { return }

        state.nextPass = recorder.elapsed + 180
        catchUps[recording] = state
        let end = Double(recorder.elapsed - 10)
        guard end - state.resume >= 60 else { return }

        catchUpTask = Task { await transcribeCatchUp(recording, from: state.resume, to: end, with: model) }
    }

    private func transcribeCatchUp(_ recording: URL, from start: Double, to end: Double, with model: Model) async {
        let chunk = root.appending(path: ".chunk-\(recording.deletingPathExtension().lastPathComponent).txt")
        defer { try? FileManager.default.removeItem(at: chunk) }
        let run = await runHelper(on: recording, output: chunk, window: ["\(start)", "\(end)"], with: model)

        guard !Task.isCancelled else { return }
        catchUpTask = nil
        if run.succeeded, let resume = run.resume, appendToWorkFile(of: recording, from: chunk) {
            catchUps[recording]?.resume = resume
        }
        runNext()
    }

    private func transcribe(_ recording: URL, with model: Model) async {
        let output = recording.deletingPathExtension().appendingPathExtension("txt")
        let state = catchUps[recording]
        let chunk = state == nil ? output : root.appending(path: ".chunk-\(recording.deletingPathExtension().lastPathComponent).txt")
        let run = await runHelper(on: recording, output: chunk, window: state.map { ["\($0.resume)", "final"] } ?? [], with: model)

        guard !Task.isCancelled else { return }
        process = nil
        transcribing = nil
        var succeeded = run.succeeded && FileManager.default.fileExists(atPath: chunk.path)
        if succeeded, state != nil {
            succeeded = appendToWorkFile(of: recording, from: chunk, writingTo: output)
        }
        if state != nil {
            catchUps[recording] = nil
            try? FileManager.default.removeItem(at: chunk)
            try? FileManager.default.removeItem(at: workFile(of: recording))
        }
        if succeeded { try? FileManager.default.removeItem(at: levelsFile(of: recording)) }
        if !succeeded { failed.insert(recording) }
        runNext()
    }

    func levelsFile(of recording: URL) -> URL {
        root.appending(path: ".levels-\(recording.deletingPathExtension().lastPathComponent)")
    }

    private func workFile(of recording: URL) -> URL {
        root.appending(path: ".catchup-\(recording.deletingPathExtension().lastPathComponent).txt")
    }

    private func appendToWorkFile(of recording: URL, from chunk: URL, writingTo destination: URL? = nil) -> Bool {
        let work = workFile(of: recording)
        guard let added = try? String(contentsOf: chunk, encoding: .utf8) else { return false }
        let existing = (try? String(contentsOf: work, encoding: .utf8)) ?? ""
        return (try? (existing + added).write(to: destination ?? work, atomically: true, encoding: .utf8)) != nil
    }

    private func runHelper(on recording: URL, output: URL, window: [String], with model: Model) async -> HelperRun {
        let helper = Process()
        // sandbox-exec execs the helper in place, so the OS denies it any network access for its whole life.
        helper.executableURL = URL(filePath: "/usr/bin/sandbox-exec")
        helper.arguments = [
            "-p", "(version 1)(allow default)(deny network*)",
            root.appending(path: "tape-transcriber").path,
            root.appending(path: "Models/\(model.id)").path,
            root.appending(path: "Tokenizers").path,
            recording.path,
            output.path,
            settings.transcriptionCompute ?? model.compute,
        ] + window + (FileManager.default.fileExists(atPath: levelsFile(of: recording).path) ? ["--levels", levelsFile(of: recording).path] : [])
        helper.qualityOfService = .utility
        let stdout = Pipe()
        helper.standardOutput = stdout

        var resume: Double?
        if (try? helper.run()) != nil {
            try? stdout.fileHandleForWriting.close()
            process = helper
            var lines = stdout.fileHandleForReading.bytes.lines.makeAsyncIterator()
            while let line = try? await lines.next() {
                if line.hasPrefix("resume ") { resume = Double(line.dropFirst(7)) }
                guard line.hasPrefix("progress "), let value = Double(line.dropFirst(9)) else { continue }
                fraction = value
            }
            helper.waitUntilExit()
        }
        return HelperRun(succeeded: helper.terminationStatus == 0, resume: resume)
    }

    nonisolated private static var downloadsHelper: Bool {
        #if DEBUG
        false
        #else
        !AppUpdater.currentVersion.hasSuffix("-local")
        #endif
    }

    @concurrent nonisolated private static func installHelper(root: URL) async throws {
        let fileManager = FileManager.default
        let helper = root.appending(path: "tape-transcriber")
        let versionFile = root.appending(path: "helper-version")
        let isInstalled = fileManager.isExecutableFile(atPath: helper.path)
        guard downloadsHelper else {
            guard isInstalled else { throw UpdateFailure("Run ./transcriber.sh --install to install the helper.") }
            return
        }
        let version = AppUpdater.currentVersion
        if isInstalled, (try? String(contentsOf: versionFile, encoding: .utf8)) == version { return }

        let staging = root.appending(path: ".helper-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: staging) }

        let zipURL = URL(string: "https://github.com/gustaferiksson/tape/releases/download/v\(version)/TapeTranscriber-\(version).zip")!
        let (download, response) = try await URLSession.shared.download(from: zipURL)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateFailure("The transcription helper download failed.") }
        let zip = staging.appending(path: "TapeTranscriber.zip")
        try fileManager.moveItem(at: download, to: zip)
        guard AppUpdater.run("/usr/bin/ditto", ["-x", "-k", zip.path, staging.path]) else { throw UpdateFailure("Couldn’t unpack the transcription helper.") }

        let unpacked = staging.appending(path: "tape-transcriber")
        guard AppUpdater.run("/usr/bin/codesign", ["--verify", "--strict", "-R", helperRequirement, unpacked.path]) else {
            throw UpdateFailure("The transcription helper failed signature checks.")
        }
        try? fileManager.removeItem(at: helper)
        try fileManager.moveItem(at: unpacked, to: helper)
        try version.write(to: versionFile, atomically: true, encoding: .utf8)
    }

    @concurrent nonisolated private static func installModel(_ model: Model, root: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let fileManager = FileManager.default
        let models = root.appending(path: "Models", directoryHint: .isDirectory)
        let destination = models.appending(path: model.id, directoryHint: .isDirectory)
        let partial = models.appending(path: ".\(model.id).partial", directoryHint: .isDirectory)

        for file in model.tokenizer.files {
            let target = root.appending(path: "Tokenizers").appending(path: file.path)
            let size = (try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 }
            if size == Int(file.bytes) { continue }
            try await download(file, to: target) { _ in }
        }
        guard !fileManager.fileExists(atPath: destination.path) else { return }

        try? fileManager.removeItem(at: partial)
        try fileManager.createDirectory(at: partial, withIntermediateDirectories: true)
        do {
            var verified: Int64 = 0
            for file in model.files {
                let base = verified
                try await download(file, to: partial.appending(path: file.path)) { written in
                    progress(Double(base + written) / Double(model.bytes))
                }
                verified += file.bytes
            }
            try fileManager.moveItem(at: partial, to: destination)
        } catch {
            try? fileManager.removeItem(at: partial)
            throw error
        }
    }

    @concurrent nonisolated private static func download(_ file: File, to target: URL, written: @escaping @Sendable (Int64) -> Void) async throws {
        let fileManager = FileManager.default
        let session = URLSession(configuration: .default)
        defer { session.finishTasksAndInvalidate() }
        let poller = Task {
            while !Task.isCancelled {
                written(await session.allTasks.map(\.countOfBytesReceived).reduce(0, +))
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        defer { poller.cancel() }
        let (temporary, response) = try await session.download(from: file.url)
        defer { try? fileManager.removeItem(at: temporary) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateFailure("Downloading \(file.path) failed.") }

        let handle = try FileHandle(forReadingFrom: temporary)
        defer { try? handle.close() }
        var hasher = SHA256()
        var size: Int64 = 0
        while let chunk = try handle.read(upToCount: 1 << 22), !chunk.isEmpty {
            hasher.update(data: chunk)
            size += Int64(chunk.count)
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard size == file.bytes, digest == file.sha256 else { throw UpdateFailure("\(file.path) didn’t match its checksum.") }

        try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fileManager.removeItem(at: target)
        try fileManager.moveItem(at: temporary, to: target)
    }
}

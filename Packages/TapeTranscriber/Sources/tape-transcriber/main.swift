import AVFoundation
import CoreML
import Foundation
import os
import TapeCore
import WhisperKit

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

func timestamp(_ seconds: Float) -> String {
    let total = Int(seconds)
    let (hours, minutes, secs) = (total / 3600, total % 3600 / 60, total % 60)
    return hours > 0
        ? String(format: "%d:%02d:%02d", hours, minutes, secs)
        : String(format: "%d:%02d", minutes, secs)
}

setvbuf(stdout, nil, _IOLBF, 0)

var arguments = Array(CommandLine.arguments.dropFirst())
var levels: [SpeakerLevels.Level] = []
if let flag = arguments.firstIndex(of: "--levels"), flag + 1 < arguments.count {
    guard let data = FileManager.default.contents(atPath: arguments[flag + 1]) else { fail("could not read \(arguments[flag + 1])") }
    levels = SpeakerLevels.decode(data)
    arguments.removeSubrange(flag...flag + 1)
}
guard arguments.count == 5 || arguments.count == 7, ["gpu", "neural-engine"].contains(arguments[4]) else {
    fail("usage: tape-transcriber <model-folder> <tokenizer-folder> <audio-path> <output-path> gpu|neural-engine [<start-seconds> <end-seconds|final>] [--levels <levels-path>]")
}
let (modelFolder, tokenizerFolder, audioPath, outputPath) = (arguments[0], arguments[1], arguments[2], arguments[3])
let computeUnits: MLComputeUnits = arguments[4] == "gpu" ? .cpuAndGPU : .cpuAndNeuralEngine

var window: (start: Float, end: Float?)?
if arguments.count == 7 {
    guard let start = Float(arguments[5]), arguments[6] == "final" || Float(arguments[6]) != nil else { fail("start and end must be seconds, end may be final") }
    window = (start, Float(arguments[6]))
}

do {
    let audioFile = try AVAudioFile(forReading: URL(fileURLWithPath: audioPath))
    let fileDuration = Float(Double(audioFile.length) / audioFile.processingFormat.sampleRate)
    let duration = window.map { ($0.end ?? fileDuration) - $0.start } ?? fileDuration

    let whisperKit = try await WhisperKit(WhisperKitConfig(
        modelFolder: modelFolder,
        tokenizerFolder: URL(fileURLWithPath: tokenizerFolder),
        computeOptions: ModelComputeOptions(audioEncoderCompute: computeUnits, textDecoderCompute: computeUnits),
        verbose: false,
        load: true,
        download: false
    ))

    let lastPercent = OSAllocatedUnfairLock(initialState: -1)
    whisperKit.segmentDiscoveryCallback = { segments in
        guard duration > 0, let end = segments.map(\.end).max() else { return }

        let percent = min(Int(end / duration * 100), 99)
        let isNew = lastPercent.withLock { last in
            guard percent > last else { return false }
            last = percent
            return true
        }
        if isNew { print("progress \(Double(percent) / 100)") }
    }

    let decodeOptions = DecodingOptions(
        task: .transcribe,
        language: nil,
        usePrefillPrompt: true,
        detectLanguage: true,
        skipSpecialTokens: true,
        chunkingStrategy: .vad
    )
    let offset = window?.start ?? 0
    let results: [TranscriptionResult]
    if let window {
        let buffer = try AudioProcessor.loadAudio(fromPath: audioPath, startTime: Double(window.start), endTime: window.end.map(Double.init))
        results = try await whisperKit.transcribe(audioArray: AudioProcessor.convertBufferToArray(buffer: buffer), decodeOptions: decodeOptions)
    } else {
        results = try await whisperKit.transcribe(
            audioPath: audioPath,
            audioInputOptions: AudioInputOptions(audioLoadingMode: .incremental),
            decodeOptions: decodeOptions
        )
    }

    var segments = results
        .flatMap(\.segments)
        .sorted { $0.start < $1.start }
        .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    let dropped = window?.end == nil ? nil : segments.popLast()

    let lines = segments.map { segment in
        let speaker = SpeakerLevels.speaker(in: levels, from: Double(offset + segment.start), to: Double(offset + segment.end))
        return "[\(timestamp(offset + segment.start))] \(speaker.map { "\($0.rawValue): " } ?? "")\(segment.text.trimmingCharacters(in: .whitespacesAndNewlines))"
    }

    let output = URL(fileURLWithPath: outputPath)
    let temporary = output.deletingLastPathComponent().appendingPathComponent(".\(output.lastPathComponent).\(UUID().uuidString).tmp")
    try Data((lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")).utf8)
        .write(to: temporary)
    guard rename(temporary.path, output.path) == 0 else {
        try? FileManager.default.removeItem(at: temporary)
        fail("could not move transcript to \(outputPath): \(String(cString: strerror(errno)))")
    }

    if let end = window?.end { print("resume \(dropped.map { offset + $0.start } ?? end)") }
    print("progress 1.0")
} catch {
    fail("\(error)")
}

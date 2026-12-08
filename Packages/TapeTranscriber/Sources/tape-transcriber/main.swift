import AVFoundation
import CoreML
import Foundation
import os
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

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count == 5, ["gpu", "neural-engine"].contains(arguments[4]) else {
    fail("usage: tape-transcriber <model-folder> <tokenizer-folder> <audio-path> <output-path> gpu|neural-engine")
}
let (modelFolder, tokenizerFolder, audioPath, outputPath) = (arguments[0], arguments[1], arguments[2], arguments[3])
let computeUnits: MLComputeUnits = arguments[4] == "gpu" ? .cpuAndGPU : .cpuAndNeuralEngine

do {
    let audioFile = try AVAudioFile(forReading: URL(fileURLWithPath: audioPath))
    let duration = Float(Double(audioFile.length) / audioFile.processingFormat.sampleRate)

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

    let results = try await whisperKit.transcribe(
        audioPath: audioPath,
        audioInputOptions: AudioInputOptions(audioLoadingMode: .incremental),
        decodeOptions: DecodingOptions(
            task: .transcribe,
            language: nil,
            usePrefillPrompt: true,
            detectLanguage: true,
            skipSpecialTokens: true,
            chunkingStrategy: .vad
        )
    )

    let lines = results
        .flatMap(\.segments)
        .sorted { $0.start < $1.start }
        .compactMap { segment -> String? in
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : "[\(timestamp(segment.start))] \(text)"
        }

    let output = URL(fileURLWithPath: outputPath)
    let temporary = output.deletingLastPathComponent().appendingPathComponent(".\(output.lastPathComponent).\(UUID().uuidString).tmp")
    try Data((lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")).utf8)
        .write(to: temporary)
    guard rename(temporary.path, output.path) == 0 else {
        try? FileManager.default.removeItem(at: temporary)
        fail("could not move transcript to \(outputPath): \(String(cString: strerror(errno)))")
    }

    print("progress 1.0")
} catch {
    fail("\(error)")
}

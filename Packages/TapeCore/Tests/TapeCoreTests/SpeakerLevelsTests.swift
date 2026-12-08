import Foundation
import Testing
@testable import TapeCore

struct SpeakerLevelsTests {
    private let you = SpeakerLevels.Level(microphone: 0.1, system: 0)
    private let them = SpeakerLevels.Level(microphone: 0.002, system: 0.1)
    private let loudspeakerEcho = SpeakerLevels.Level(microphone: 0.08, system: 0.1)
    private let silence = SpeakerLevels.Level(microphone: 0.002, system: 0)

    @Test func emitsOneLevelPerTenthOfASecondAcrossChunks() {
        var meter = SpeakerLevels()
        let first = meter.add(microphone: [Float](repeating: 0.5, count: 150), system: [Float](repeating: 0, count: 150), sampleRate: 1000)
        let second = meter.add(microphone: [Float](repeating: 0, count: 50), system: [Float](repeating: 0.2, count: 50), sampleRate: 1000)
        #expect(first == [SpeakerLevels.Level(microphone: 0.5, system: 0)])
        #expect(second.count == 1)
        #expect(abs(second[0].microphone - Float(0.5) / Float(2).squareRoot()) < 1e-6)
        #expect(abs(second[0].system - Float(0.2) / Float(2).squareRoot()) < 1e-6)
    }

    @Test func roundTripsThroughData() {
        #expect(SpeakerLevels.decode(SpeakerLevels.encode([you, them])) == [you, them])
    }

    @Test func labelsTheLouderSide() {
        let levels = Array(repeating: you, count: 20) + Array(repeating: them, count: 20)
        #expect(SpeakerLevels.speaker(in: levels, from: 0, to: 2) == .you)
        #expect(SpeakerLevels.speaker(in: levels, from: 2, to: 4) == .them)
        #expect(SpeakerLevels.speaker(in: levels, from: 0.5, to: 2.8) == .you)
    }

    @Test func loudspeakerEchoCountsAsThem() {
        #expect(SpeakerLevels.speaker(in: Array(repeating: loudspeakerEcho, count: 10), from: 0, to: 1) == .them)
    }

    @Test func leavesSilenceAndMissingLevelsUnlabelled() {
        #expect(SpeakerLevels.speaker(in: Array(repeating: silence, count: 10), from: 0, to: 1) == nil)
        #expect(SpeakerLevels.speaker(in: [you], from: 5, to: 6) == nil)
        #expect(SpeakerLevels.speaker(in: [], from: 0, to: 1) == nil)
    }
}

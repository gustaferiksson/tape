import Foundation

public enum Speaker: String, Sendable {
    case you = "You"
    case them = "Them"
}

public struct SpeakerLevels: Sendable {
    public struct Level: Equatable, Sendable {
        public let microphone: Float
        public let system: Float

        public init(microphone: Float, system: Float) {
            self.microphone = microphone
            self.system = system
        }
    }

    public static let windowSeconds = 0.1
    static let systemThreshold: Float = 0.003
    static let microphoneThreshold: Float = 0.01

    private var microphoneEnergy: Float = 0
    private var systemEnergy: Float = 0
    private var frames = 0

    public init() {}

    public mutating func add(microphone: some Sequence<Float>, system: some Sequence<Float>, sampleRate: Double) -> [Level] {
        let windowFrames = max(1, Int(sampleRate * Self.windowSeconds))
        var finished: [Level] = []
        for (near, far) in zip(microphone, system) {
            microphoneEnergy += near * near
            systemEnergy += far * far
            frames += 1
            guard frames >= windowFrames else { continue }

            finished.append(Level(microphone: (microphoneEnergy / Float(frames)).squareRoot(), system: (systemEnergy / Float(frames)).squareRoot()))
            microphoneEnergy = 0
            systemEnergy = 0
            frames = 0
        }
        return finished
    }

    public static func encode(_ levels: [Level]) -> Data {
        levels.flatMap { [$0.microphone, $0.system] }.withUnsafeBytes { Data($0) }
    }

    public static func decode(_ data: Data) -> [Level] {
        let values = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        return stride(from: 0, to: values.count - 1, by: 2).map { Level(microphone: values[$0], system: values[$0 + 1]) }
    }

    // The microphone also hears the far side on loudspeakers, so a window counts as You only while the call itself is quiet.
    public static func speaker(in levels: [Level], from start: Double, to end: Double) -> Speaker? {
        let first = max(0, Int(start / windowSeconds))
        let last = min(levels.count, Int((end / windowSeconds).rounded(.up)))
        guard first < last else { return nil }

        let window = levels[first..<last]
        let them = window.count { $0.system > systemThreshold }
        let you = window.count { $0.system <= systemThreshold && $0.microphone > microphoneThreshold }
        guard you + them > 0 else { return nil }

        return you > them ? .you : .them
    }
}

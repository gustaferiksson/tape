import Foundation

public enum PrivacyPane: Sendable {
    case microphone, systemAudio

    public var url: URL {
        let anchor = self == .microphone ? "Privacy_Microphone" : "Privacy_ScreenCapture"
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!
    }
}

public enum StopReason: Sendable, Equatable {
    case sleep
    case diskFull(volume: String)
    case volumeDisconnected(volume: String)
    case writeFailed
    case audioFailed
}

public enum Notice: Sendable, Equatable {
    case microphoneDenied
    case systemAudioDenied
    case recovered(name: String)
    case stopped(StopReason)
    case fellBack(folder: String)
    case microphoneSilent
    case lidClosed
    case noSystemAudio
    case notEnoughSpace(volume: String)

    public var text: String {
        switch self {
        case .microphoneDenied: "Microphone access is off."
        case .systemAudioDenied: "System audio access is off."
        case .recovered(let name): "Recovered “\(name)”."
        case .stopped(.sleep): "Stopped: your Mac went to sleep."
        case .stopped(.diskFull(let volume)): "Stopped: “\(volume)” is full."
        case .stopped(.volumeDisconnected(let volume)): "Stopped: “\(volume)” was disconnected."
        case .stopped(.writeFailed): "Stopped: couldn’t write the file."
        case .stopped(.audioFailed): "Stopped: the audio device failed."
        case .fellBack(let folder): "Saved to Movies › Tape. “\(folder)” wasn’t available."
        case .microphoneSilent: "Your microphone was silent."
        case .lidClosed: "Microphone is off: the lid is closed."
        case .noSystemAudio: "No system audio was recorded."
        case .notEnoughSpace(let volume): "Not enough space on “\(volume)” to record."
        }
    }

    public var privacyPane: PrivacyPane? {
        if self == .microphoneDenied { return .microphone }
        if self == .systemAudioDenied || self == .noSystemAudio { return .systemAudio }
        return nil
    }
}

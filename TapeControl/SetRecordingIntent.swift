import AppIntents

// A foreground mode cannot run in an extension, so the system runs this in the app, launching it if needed.
struct SetRecordingIntent: SetValueIntent {
    static let title: LocalizedStringResource = "Record Audio"
    static let supportedModes: IntentModes = .foreground(.dynamic)

    @Parameter(title: "Recording")
    var value: Bool

    @MainActor
    func perform() async throws -> some IntentResult {
#if TAPE_CONTROL_EXTENSION
        throw CocoaError(.featureUnsupported)
#else
        if value {
            await Recorder.shared.start()
        } else {
            await Recorder.shared.stop()
        }
        Recorder.shared.updateControl()
#endif
        return .result()
    }
}

import AppIntents
import SwiftUI
import WidgetKit

@main
struct TapeControlBundle: WidgetBundle {
    var body: some Widget {
        RecordToggle()
    }
}

struct RecordToggle: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: TapeDefaults.controlKind, provider: Provider()) { isRecording in
            ControlWidgetToggle("Record Audio", isOn: isRecording, action: SetRecordingIntent()) { isRecording in
                Label(isRecording ? "Recording" : "Not Recording", systemImage: "waveform")
            }
        }
        .displayName("Record Audio")
        .description("Record what your Mac plays and your microphone.")
    }

    struct Provider: ControlValueProvider {
        var previewValue: Bool { false }

        func currentValue() async throws -> Bool {
            UserDefaults(suiteName: TapeDefaults.suiteName)?.bool(forKey: TapeDefaults.isRecordingKey) ?? false
        }
    }
}

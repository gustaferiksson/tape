import SwiftUI

struct TranscriptionSettings: View {
    @Bindable var settings: AppSettings
    @Environment(Transcriber.self) private var transcriber

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $settings.transcribes) {
                    Text("Transcribe recordings")
                    Text("Writes a text file next to each recording when it stops.")
                }
            } footer: {
                Text("Transcription runs on this Mac with Whisper. Your recordings and transcripts are never uploaded. It needs a one-time download of a speech model from Hugging Face and a small helper from Tape’s GitHub releases, and nothing is downloaded until you click Download. Turning this off deletes both.")
            }

            if settings.transcribes {
                Section("Model") {
                    Picker("Model", selection: Binding(get: { transcriber.selectedModel?.id ?? "" }, set: { settings.transcriptionModel = $0 })) {
                        ForEach(Transcriber.models) { model in
                            Text("\(model.name) (\(ByteCountFormatter.string(fromByteCount: model.bytes, countStyle: .file)))").tag(model.id)
                        }
                    }
                    Picker(selection: $settings.transcriptionCompute) {
                        Text("Automatic").tag(String?.none)
                        Text("GPU").tag(String?.some("gpu"))
                        Text("Neural Engine").tag(String?.some("neural-engine"))
                    } label: {
                        Text("Run on")
                        Text("Automatic picks the faster one for the model.")
                    }
                    Toggle(isOn: $settings.transcribesDuringRecording) {
                        Text("Transcribe during recordings")
                        Text("Transcribes the finished part every few minutes, so the transcript is ready sooner after a call. Shares the GPU or Neural Engine with your call app.")
                    }
                    status
                }
            }
        }
        .formStyle(.grouped)
        .frame(height: 440)
    }

    @ViewBuilder private var status: some View {
        if case .downloading(let fraction) = transcriber.install {
            HStack(spacing: 8) {
                ProgressView(value: fraction)
                    .controlSize(.small)
                    .frame(width: 96)
                Text("Downloading… \(Int(fraction * 100))%").font(.callout).foregroundStyle(.secondary)
            }
        } else if transcriber.install == .ready {
            Text("Downloaded and ready.").font(.callout).foregroundStyle(.secondary)
        } else if case .failed(let message) = transcriber.install {
            HStack {
                Text(message).font(.callout).foregroundStyle(.red)
                Spacer()
                Button("Try Again", action: transcriber.download)
            }
        } else if let model = transcriber.selectedModel {
            LabeledContent {
                Button("Download", action: transcriber.download)
            } label: {
                Text("Not downloaded")
                Text("\(ByteCountFormatter.string(fromByteCount: model.bytes, countStyle: .file)) from Hugging Face. Recordings wait until it’s ready.")
            }
        }
    }
}

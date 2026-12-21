import CoreAudio
import IOKit
import Observation

// Reads Core Audio device metadata only and never opens the device, so it needs no microphone permission.
@MainActor @Observable
final class DefaultMicrophone {
    private(set) var name: String?
    private(set) var isOffByLid = false
    @ObservationIgnored private var listener: AudioObjectPropertyListenerBlock?

    func refresh() {
        let device = CaptureSession.defaultDevice(kAudioHardwarePropertyDefaultInputDevice)
        name = device.flatMap { CaptureSession.string(of: $0, kAudioObjectPropertyName) }
        isOffByLid = false
        guard let device else { return }
        var transport = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = CaptureSession.address(kAudioDevicePropertyTransportType)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &transport) == noErr, transport == kAudioDeviceTransportTypeBuiltIn else { return }
        let rootDomain = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        defer { IOObjectRelease(rootDomain) }
        isOffByLid = IORegistryEntryCreateCFProperty(rootDomain, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool ?? false
    }

    func startListening() {
        guard listener == nil else { return }
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        var address = CaptureSession.address(kAudioHardwarePropertyDefaultInputDevice)
        guard AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener) == noErr else { return }
        self.listener = listener
    }

    func stopListening() {
        guard let listener else { return }
        var address = CaptureSession.address(kAudioHardwarePropertyDefaultInputDevice)
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener)
        self.listener = nil
    }

    #if DEBUG
    func simulate(_ name: String?, lidClosed: Bool = false) {
        self.name = name
        isOffByLid = lidClosed
    }
    #endif
}

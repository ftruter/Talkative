import CoreAudio

/// The system default audio devices on the Mac. Other platforms use Shared/SwiftUI/Audio/AudioRoute+Session.swift.
enum AudioRoute {
    static func prepare() {}

    static func activate() throws {}

    static var inputAvailable: Bool {
        deviceName(kAudioHardwarePropertyDefaultInputDevice) != nil
    }

    static func current() -> (mic: String?, speaker: String?) {
        (deviceName(kAudioHardwarePropertyDefaultInputDevice),
         deviceName(kAudioHardwarePropertyDefaultOutputDevice))
    }

    /// Polls, since the default devices can change at any time.
    static func changes() -> AsyncStream<Void> {
        AsyncStream { continuation in
            let poll = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2))
                    continuation.yield()
                }
            }
            continuation.onTermination = { _ in poll.cancel() }
        }
    }

    private static func deviceName(_ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { return nil }

        address.mSelector = kAudioObjectPropertyName
        var name: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &name) {
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, $0)
        }
        guard status == noErr, let name else { return nil }
        return name.takeRetainedValue() as String
    }
}

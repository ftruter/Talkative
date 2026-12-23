#if !os(macOS)
import AVFoundation

/// The system audio route on platforms that use AVAudioSession. The Mac version is in Shared/AppKit/AudioRoute+CoreAudio.swift.
enum AudioRoute {
    static func prepare() {
        #if os(iOS)
        let options: AVAudioSession.CategoryOptions = [.defaultToSpeaker]
        #else
        let options: AVAudioSession.CategoryOptions = []
        #endif
        // Setting the category again, even to the same thing, can make the system rebuild the
        // audio route and stop whatever is playing. So only set it when it is something else.
        let session = AVAudioSession.sharedInstance()
        guard session.category != .playAndRecord || !session.categoryOptions.isSuperset(of: options) else { return }
        try? session.setCategory(.playAndRecord, mode: .default, options: options)
    }

    static func activate() throws {
        try AVAudioSession.sharedInstance().setActive(true)
    }

    static var inputAvailable: Bool {
        AVAudioSession.sharedInstance().isInputAvailable
    }

    static func current() -> (mic: String?, speaker: String?) {
        let route = AVAudioSession.sharedInstance().currentRoute
        return (route.inputs.first?.portName, route.outputs.first?.portName)
    }

    static func changes() -> AsyncStream<Void> {
        AsyncStream { continuation in
            _ = NotificationCenter.default.addObserver(
                forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
            ) { _ in
                continuation.yield()
            }
        }
    }
}
#endif

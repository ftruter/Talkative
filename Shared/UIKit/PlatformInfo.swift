import UIKit

/// Device details for the UIKit-based targets (iPhone, iPad, TV, VisionPro).
@MainActor
enum PlatformInfo {
    static var deviceName: String { UIDevice.current.name }

    /// What kind of device this is, as Apple names it. Nil if the system does not say.
    static var deviceType: String? {
        #if os(visionOS)
        return "Apple Vision Pro"
        #elseif os(tvOS)
        return "Apple TV"
        #else
        // "iPhone" or "iPad".
        let model = UIDevice.current.model
        return model.isEmpty ? nil : model
        #endif
    }
}

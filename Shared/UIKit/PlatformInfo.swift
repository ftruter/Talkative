import UIKit

/// Device details for the UIKit-based targets (iPhone, iPad, TV, VisionPro).
@MainActor
enum PlatformInfo {
    static var deviceName: String { UIDevice.current.name }
}

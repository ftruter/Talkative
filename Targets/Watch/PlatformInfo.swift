import WatchKit

/// Device details for the Watch target.
@MainActor
enum PlatformInfo {
    static var deviceName: String { WKInterfaceDevice.current().name }

    /// What kind of device this is, as Apple names it.
    static var deviceType: String? { "Apple Watch" }
}

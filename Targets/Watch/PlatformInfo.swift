import WatchKit

/// Device details for the Watch target.
@MainActor
enum PlatformInfo {
    static var deviceName: String { WKInterfaceDevice.current().name }
}

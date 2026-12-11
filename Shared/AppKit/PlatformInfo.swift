import AppKit

/// Device details for the Mac target.
@MainActor
enum PlatformInfo {
    static var deviceName: String { Host.current().localizedName ?? "Mac" }
}

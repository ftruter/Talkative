import AppKit
import IOKit

/// Device details for the Mac target.
@MainActor
enum PlatformInfo {
    static var deviceName: String { Host.current().localizedName ?? "Mac" }

    /// What kind of Mac this is, as Apple names it: "MacBook Pro", "iMac", "Mac mini" and so on.
    /// "Mac" when the system does not say which.
    static var deviceType: String? {
        macType(productName: productName, modelIdentifier: modelIdentifier)
    }

    /// The kind of Mac from what the system reports. Apple silicon Macs carry their product name
    /// in the device tree, "MacBook Pro (16-inch, M5 Max)" say; older ones have only a model
    /// identifier such as "MacBookPro18,3", which starts with the kind.
    static func macType(productName: String?, modelIdentifier: String?) -> String {
        if let productName {
            let name = productName.split(separator: "(").first?.trimmingCharacters(in: .whitespaces) ?? ""
            if !name.isEmpty { return name }
        }
        let kinds = [
            ("MacBookPro", "MacBook Pro"), ("MacBookAir", "MacBook Air"), ("MacBook", "MacBook"),
            ("Macmini", "Mac mini"), ("MacPro", "Mac Pro"), ("MacStudio", "Mac Studio"), ("iMac", "iMac"),
        ]
        if let identifier = modelIdentifier, let kind = kinds.first(where: { identifier.hasPrefix($0.0) }) {
            return kind.1
        }
        return "Mac"
    }

    /// The product name from the device tree, where the system has put one.
    private static var productName: String? {
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        defer { IOObjectRelease(root) }
        let value = IORegistryEntrySearchCFProperty(
            root, kIODeviceTreePlane, "product-name" as CFString, kCFAllocatorDefault,
            IOOptionBits(kIORegistryIterateRecursively))
        if let data = value as? Data {
            return String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
        }
        return value as? String
    }

    /// The model identifier, such as "MacBookPro18,3" or "Mac17,6".
    private static var modelIdentifier: String? {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }
}

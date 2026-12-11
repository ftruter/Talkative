import SwiftUI

extension Color {
    /// Brand colours, matching the app icon.
    static let talkativeViolet = Color(red: 0.36, green: 0.17, blue: 0.88)
    static let talkativePink = Color(red: 0.94, green: 0.21, blue: 0.55)
}

extension LinearGradient {
    static let talkative = LinearGradient(
        colors: [.talkativeViolet, .talkativePink], startPoint: .leading, endPoint: .trailing)
}

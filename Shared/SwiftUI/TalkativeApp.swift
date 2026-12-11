import SwiftUI

@main
struct TalkativeApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView(model: .live())
        }
    }
}

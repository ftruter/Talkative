import SwiftUI

/// Placeholder root view until the interface described in README.md is built.
struct ContentView: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "waveform")
                .font(.largeTitle)
                .foregroundStyle(.tint)
            Text("Talkative")
                .font(.title2.bold())
            Text(PlatformInfo.deviceName)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding()
    }
}

#Preview {
    ContentView()
}

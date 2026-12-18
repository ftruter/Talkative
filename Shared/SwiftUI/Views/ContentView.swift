import SwiftUI

/// Root view. Wide layouts show the controls beside the conversation; narrow ones put them in a sheet.
struct ContentView: View {
    @State private var model: AppModel
    @State private var showingControls = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase

    init(model: AppModel = AppModel()) {
        _model = State(initialValue: model)
    }

    private var isWide: Bool {
        #if os(watchOS)
        false
        #elseif os(macOS) || os(tvOS)
        true
        #else
        horizontalSizeClass == .regular
        #endif
    }

    var body: some View {
        layout
            .task { await model.loadVoices() }
            // A key entered on another device may have arrived while the app was in the background.
            .onChange(of: scenePhase) {
                guard scenePhase == .active else { return }
                model.refreshKeys()
                Task { await model.loadVoices() }
            }
    }

    @ViewBuilder
    private var layout: some View {
        if isWide {
            HStack(spacing: 0) {
                ControlsPanel(model: model)
                    #if os(visionOS)
                    // Keeps the first heading clear of the window's rounded corner.
                    .padding(.top, 12)
                    #elseif os(iOS)
                    // Beside the conversation the form drops its trailing margin, leaving the
                    // cards touching the divider.
                    .contentMargins(.horizontal, 20, for: .scrollContent)
                    #endif
                    .frame(width: Layout.controlsWidth)
                Divider()
                session
            }
            #if os(macOS)
            .frame(minWidth: 760, minHeight: 520)
            #endif
        } else {
            NavigationStack {
                session
                    .navigationTitle("Talkative")
                    #if !os(macOS) && !os(tvOS)
                    .navigationBarTitleDisplayMode(.inline)
                    #endif
                    .toolbar { compactToolbar }
                    .sheet(isPresented: $showingControls) { controlsSheet }
            }
        }
    }

    private var session: some View {
        VStack(spacing: 0) {
            #if os(watchOS)
            LiveSound(model: model)
                .frame(height: 26)
                .padding(.horizontal, 4)
            // The watch has no status panel, so say here why listening could not start.
            if let problem = model.audio.problem {
                Text(problem)
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 4)
            }
            #else
            StatusPanel(model: model)
                .padding([.horizontal, .top])
                .padding(.bottom, 8)
            #endif
            ConversationView(messages: model.messages, isResponding: model.isAwaitingReply || model.isTranscribing)
            ComposeBar(model: model)
        }
    }

    @ToolbarContentBuilder
    private var compactToolbar: some ToolbarContent {
        #if os(watchOS)
        ToolbarItem(placement: .topBarLeading) {
            Button("Controls", systemImage: "slider.horizontal.3") { showingControls = true }
        }
        ToolbarItem(placement: .topBarTrailing) {
            ListenButton(model: model)
        }
        #else
        ToolbarItem(placement: .primaryAction) {
            Button("Controls", systemImage: "slider.horizontal.3") { showingControls = true }
        }
        #endif
    }

    private var controlsSheet: some View {
        NavigationStack {
            ControlsPanel(model: model)
                .navigationTitle("Controls")
                #if os(iOS) || os(visionOS)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showingControls = false }
                    }
                }
                #endif
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #endif
    }
}

private enum Layout {
    #if os(tvOS)
    static let controlsWidth: CGFloat = 760
    #elseif os(macOS)
    // Wide enough for the longest language name in its menu.
    static let controlsWidth: CGFloat = 380
    #else
    static let controlsWidth: CGFloat = 340
    #endif
}

/// Starts and stops listening to the microphone.
struct ListenButton: View {
    var model: AppModel

    var body: some View {
        let listening = model.audio.isRunning
        Button(listening ? "Stop" : "Listen", systemImage: listening ? "stop.fill" : "mic.fill") {
            model.toggleListening()
        }
        #if os(watchOS)
        .tint(listening ? .red : .talkativeViolet)
        #else
        .buttonStyle(.borderedProminent)
        .tint(listening ? .red : .talkativeViolet)
        .controlSize(.large)
        #endif
    }
}

#if DEBUG
#Preview {
    ContentView(model: .sample)
}
#endif

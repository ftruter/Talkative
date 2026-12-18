import AVFoundation

/// Decodes compressed speech such as MP3 into the samples `SpeechPlayer` plays.
enum MP3 {
    /// The audio as 16-bit little-endian mono samples at `SpeechFormat.sampleRate`.
    static func samples(from mp3: Data) throws -> Data {
        // AVAudioFile reads from disk only.
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try mp3.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let file = try AVAudioFile(forReading: url)
        let source = file.processingFormat
        guard file.length > 0,
              let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(file.length)),
              let target = AVAudioFormat(
                commonFormat: .pcmFormatInt16, sampleRate: SpeechFormat.sampleRate, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: source, to: target) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try file.read(into: input)

        let capacity = AVAudioFrameCount(Double(input.frameLength) * target.sampleRate / source.sampleRate) + 4096
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        // The converter asks for input until told there is no more; hand over the buffer once.
        nonisolated(unsafe) var pending: AVAudioPCMBuffer? = input
        var failure: NSError?
        converter.convert(to: output, error: &failure) { _, status in
            defer { pending = nil }
            status.pointee = pending == nil ? .endOfStream : .haveData
            return pending
        }
        if let failure { throw failure }
        guard let samples = output.int16ChannelData?[0] else { throw CocoaError(.fileReadCorruptFile) }
        return Data(bytes: samples, count: Int(output.frameLength) * MemoryLayout<Int16>.size)
    }
}

import AVFoundation

/// Packs an utterance as a WAV file for the speech-to-text services.
enum WAV {
    /// 16 kHz, 16-bit, one channel: all that speech recognition uses, and quick to upload.
    static let sampleRate = 16_000.0

    static func encode(_ utterance: Utterance) -> Data? {
        guard let samples = resample(utterance) else { return nil }
        var data = Data(capacity: 44 + samples.count * 2)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let byteCount = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8))
        append(36 + byteCount)
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        append(UInt32(16))                    // format chunk length
        append(UInt16(1))                     // PCM
        append(UInt16(1))                     // channels
        append(UInt32(sampleRate))
        append(UInt32(sampleRate) * 2)        // bytes a second
        append(UInt16(2))                     // bytes a frame
        append(UInt16(16))                    // bits a sample
        data.append(contentsOf: Array("data".utf8))
        append(byteCount)
        for sample in samples { append(sample) }
        return data
    }

    /// The utterance as 16-bit samples at `sampleRate`.
    static func resample(_ utterance: Utterance) -> [Int16]? {
        guard !utterance.samples.isEmpty,
              let source = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: utterance.sampleRate, channels: 1, interleaved: false),
              let target = AVAudioFormat(
                commonFormat: .pcmFormatInt16, sampleRate: sampleRate, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: source, to: target),
              let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(utterance.samples.count))
        else { return nil }
        input.frameLength = input.frameCapacity
        utterance.samples.withUnsafeBufferPointer { samples in
            input.floatChannelData?[0].update(from: samples.baseAddress!, count: samples.count)
        }
        let capacity = AVAudioFrameCount(Double(utterance.samples.count) * sampleRate / utterance.sampleRate) + 4096
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }

        // The converter asks for input until told there is no more.
        nonisolated(unsafe) var pending: AVAudioPCMBuffer? = input
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            guard let buffer = pending else {
                inputStatus.pointee = .endOfStream
                return nil
            }
            pending = nil
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, error == nil, let converted = output.int16ChannelData?[0] else { return nil }
        return Array(UnsafeBufferPointer(start: converted, count: Int(output.frameLength)))
    }
}

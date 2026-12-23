import AVFoundation
import Foundation

enum EvalAudioError: LocalizedError {
    case missing(String)
    case wrongFormat(String)
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case .missing(let path): return "\(path) is missing. Run scripts/make-eval-clips.sh first."
        case .wrongFormat(let path): return "\(path) is not 16 kHz mono"
        case .unreadable(let path): return "Could not read \(path)"
        }
    }
}

enum EvalAudio {
    /// Reads a 16 kHz mono file as the samples the recorder would deliver.
    static func samples(from url: URL) throws -> [Float] {
        guard FileManager.default.fileExists(atPath: url.path) else { throw EvalAudioError.missing(url.path) }
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        guard format.sampleRate == AudioRecorder.sampleRate, format.channelCount == 1 else {
            throw EvalAudioError.wrongFormat(url.path)
        }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw EvalAudioError.unreadable(url.path)
        }
        try file.read(into: buffer)
        guard buffer.frameLength == AVAudioFrameCount(file.length), let channel = buffer.floatChannelData?[0] else {
            throw EvalAudioError.unreadable(url.path)
        }
        return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }
}

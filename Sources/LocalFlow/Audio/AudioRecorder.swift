@preconcurrency import AVFoundation
import Foundation
import LocalFlowCore

enum AudioRecorderError: LocalizedError {
    case noInputDevice
    case cannotRecord(String)

    var errorDescription: String? {
        switch self {
        case .noInputDevice: return "No microphone available"
        case .cannotRecord(let name): return "Cannot record from \(name)"
        }
    }
}

/// Captures a microphone as 16 kHz mono Float32 (whisper's native format).
/// No echo cancellation, noise suppression or AGC: whisper does best on raw audio.
///
/// Uses AVCaptureSession because AVAudioEngine only works reliably with the system's default
/// microphone: pointed at another one while a headset is connected, it delivers nothing.
final class AudioRecorder: NSObject, @unchecked Sendable {
    static let sampleRate: Double = 16_000

    private static let format: [String: any Sendable] = [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
    ]

    private let queue = DispatchQueue(label: "com.kikorsilva.localflow.microphone", qos: .userInteractive)
    private let lock = NSLock()
    private var session: AVCaptureSession?
    private var buffer: [Float] = []
    private var onSamples: (@Sendable ([Float]) -> Void)?
    private var lastLevelEmit = Date.distantPast

    /// Called on the main queue with a 0...1 level, ~25 times per second.
    var onLevel: ((Float) -> Void)?

    /// `onSamples` receives the same samples as the recording, in order, on the audio queue.
    func start(from device: AVCaptureDevice?, onSamples: @escaping @Sendable ([Float]) -> Void) throws {
        stopSession()
        guard let device else { throw AudioRecorderError.noInputDevice }
        let session = try makeSession(for: device)
        lock.withLock {
            buffer = []
            self.onSamples = onSamples
        }
        session.startRunning()
        guard session.isRunning else {
            _ = stop()
            throw AudioRecorderError.cannotRecord(device.localizedName)
        }
        self.session = session
        Log.audio.info("Recording from \(device.localizedName, privacy: .public)")
    }

    /// Stops capture and returns everything recorded since `start`; `onSamples` is not called again.
    func stop() -> [Float] {
        stopSession()
        return lock.withLock {
            onSamples = nil
            return buffer
        }
    }

    private func makeSession(for device: AVCaptureDevice) throws -> AVCaptureSession {
        let session = AVCaptureSession()
        let input = try AVCaptureDeviceInput(device: device)
        let output = AVCaptureAudioDataOutput()
        output.audioSettings = Self.format
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddInput(input), session.canAddOutput(output) else {
            throw AudioRecorderError.cannotRecord(device.localizedName)
        }
        session.addInput(input)
        session.addOutput(output)
        return session
    }

    private func stopSession() {
        session?.stopRunning()
        session = nil
        // Audio already delivered belongs to this recording.
        queue.sync {}
    }

    private func emitLevel(_ samples: [Float]) {
        let now = Date()
        guard now.timeIntervalSince(lastLevelEmit) > 0.04, let onLevel else { return }
        lastLevelEmit = now
        let level = min(1, Self.rms(samples) * 12)
        DispatchQueue.main.async { onLevel(level) }
    }

    static func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        let sum = samples.reduce(Float(0)) { $0 + $1 * $1 }
        return (sum / Float(samples.count)).squareRoot()
    }
}

extension AudioRecorder: AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(
        _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection
    ) {
        guard let samples = Self.samples(in: sampleBuffer), !samples.isEmpty else { return }
        // Delivered under the lock so that the listener never has more than `stop()` returns.
        let isKept = lock.withLock {
            // A headset sends pure zeros until its microphone is on; they would pass for a pause.
            guard !buffer.isEmpty || samples.contains(where: { $0 != 0 }) else { return false }
            buffer.append(contentsOf: samples)
            onSamples?(samples)
            return true
        }
        if isKept { emitLevel(samples) }
    }

    private static func samples(in sampleBuffer: CMSampleBuffer) -> [Float]? {
        guard let data = sampleBuffer.dataBuffer else { return nil }
        let count = data.dataLength / MemoryLayout<Float>.stride
        var status = kCMBlockBufferNoErr
        let samples = [Float](unsafeUninitializedCapacity: count) { target, filled in
            guard let base = target.baseAddress else { return }
            status = CMBlockBufferCopyDataBytes(
                data, atOffset: 0, dataLength: count * MemoryLayout<Float>.stride, destination: base)
            filled = status == kCMBlockBufferNoErr ? count : 0
        }
        guard status == kCMBlockBufferNoErr else {
            Log.audio.error("Could not read microphone audio: \(status, privacy: .public)")
            return nil
        }
        return samples
    }
}

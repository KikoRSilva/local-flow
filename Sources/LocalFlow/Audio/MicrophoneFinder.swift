import AVFoundation
import CoreAudio
import IOKit
import LocalFlowCore

/// Finds the microphone to record from.
enum MicrophoneFinder {
    static func device(preferHeadset: Bool) -> AVCaptureDevice? {
        let systemDefault = AVCaptureDevice.default(for: .audio)
        let all = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices
        let picked = Microphone.pick(
            systemDefault: systemDefault.map(describe), from: all.map(describe),
            preferHeadset: preferHeadset, isLidClosed: isLidClosed)
        return all.first { $0.uniqueID == picked?.id } ?? systemDefault
    }

    private static func describe(_ device: AVCaptureDevice) -> Microphone {
        Microphone(id: device.uniqueID, connection: connection(of: device))
    }

    private static func connection(of device: AVCaptureDevice) -> Microphone.Connection {
        switch UInt32(bitPattern: device.transportType) {
        case kAudioDeviceTransportTypeBuiltIn: return .builtIn
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return .bluetooth
        default: return .other
        }
    }

    /// The Mac's microphone is switched off while the lid is closed. False on Macs without a lid.
    private static var isLidClosed: Bool {
        let power = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard power != 0 else { return false }
        defer { IOObjectRelease(power) }
        let state = IORegistryEntryCreateCFProperty(power, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)
        return state?.takeRetainedValue() as? Bool ?? false
    }
}

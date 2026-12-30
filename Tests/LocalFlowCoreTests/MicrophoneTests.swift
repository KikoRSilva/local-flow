import Testing
@testable import LocalFlowCore

@Suite struct MicrophoneTests {
    private let mac = Microphone(id: "mac", connection: .builtIn)
    private let headset = Microphone(id: "headset", connection: .bluetooth)
    private let usb = Microphone(id: "usb", connection: .other)

    private func pick(
        _ systemDefault: Microphone?, from all: [Microphone], preferHeadset: Bool = false, lidClosed: Bool = false
    ) -> Microphone? {
        Microphone.pick(systemDefault: systemDefault, from: all, preferHeadset: preferHeadset, isLidClosed: lidClosed)
    }

    @Test func bluetoothHeadsetGivesWayToTheMac() {
        #expect(pick(headset, from: [headset, usb, mac]) == mac)
    }

    @Test func headsetIsUsedWhenAskedOrWhenTheMacCannotHear() {
        #expect(pick(headset, from: [headset, mac], preferHeadset: true) == headset)
        #expect(pick(headset, from: [headset, mac], lidClosed: true) == headset)
        #expect(pick(headset, from: [headset]) == headset)
    }

    @Test(arguments: [true, false]) func otherChoicesAreRespected(preferHeadset: Bool) {
        #expect(pick(usb, from: [headset, usb, mac], preferHeadset: preferHeadset) == usb)
        #expect(pick(mac, from: [headset, usb, mac], preferHeadset: preferHeadset) == mac)
        #expect(pick(nil, from: [mac], preferHeadset: preferHeadset) == nil)
    }
}

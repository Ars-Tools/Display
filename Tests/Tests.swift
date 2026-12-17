//
//  Tests.swift
//  Display
//
//  Created by Kota on 2/5/26.
//
import Testing
import AVFoundation
@testable import App

@Suite("UVC Audio Port Selection")
struct AudioPortSelectionTests {
    @Test("Rejects all inputs when video device is not external UVC")
    func rejectsNonExternalVideo() {
        let index = Audio.selectPortIndex(
            isExternalVideo: false,
            videoUniqueID: "BuiltInWideAngleCamera",
            videoName: "Back Camera",
            videoManufacturer: "Apple Inc.",
            ports: [
                (uid: "Built-In Microphone", name: "iPad Microphone", type: .builtInMic),
                (uid: "AppleUSBAudioEngine:Elgato:Cam Link 4K:1100000:1", name: "Cam Link 4K", type: .usbAudio)
            ]
        )
        #expect(index == nil)
    }

    @Test("Never selects built-in mic, headset mic, Bluetooth, or line-in")
    func rejectsMicrophonesAndNonUSBInputs() {
        let index = Audio.selectPortIndex(
            isExternalVideo: true,
            videoUniqueID: "0x01100000534d2109",
            videoName: "USB Video",
            videoManufacturer: "MacroSilicon",
            ports: [
                (uid: "Built-In Microphone", name: "USB Video", type: .builtInMic),
                (uid: "Wired Mic", name: "Headset", type: .headsetMic),
                (uid: "BT-HFP", name: "AirPods Pro", type: .bluetoothHFP),
                (uid: "Line-In", name: "Line In", type: .lineIn)
            ]
        )
        #expect(index == nil)
    }

    @Test("Selects matching UVC USB audio port by product name")
    func selectsByMatchingName() {
        let index = Audio.selectPortIndex(
            isExternalVideo: true,
            videoUniqueID: "external-camlink",
            videoName: "Cam Link 4K",
            videoManufacturer: "Elgato",
            ports: [
                (uid: "Built-In Microphone", name: "iPad Microphone", type: .builtInMic),
                (uid: "AppleUSBAudioEngine:Other:USB DAC:2", name: "USB DAC", type: .usbAudio),
                (uid: "AppleUSBAudioEngine:Elgato:Cam Link 4K:1", name: "Cam Link 4K", type: .usbAudio)
            ]
        )
        #expect(index == 2)
    }

    @Test("Selects MacroSilicon UVC+UAC dongle when video and audio interface names differ")
    func selectsByManufacturerAndLocation() {
        let index = Audio.selectPortIndex(
            isExternalVideo: true,
            videoUniqueID: "0x01100000534d2130",
            videoName: "USB Video",
            videoManufacturer: "MacroSilicon",
            ports: [
                (uid: "Built-In Microphone", name: "iPad Microphone", type: .builtInMic),
                (uid: "AppleUSBAudioEngine:MacroSilicon:USB Digital Audio:1100000:2", name: "USB Digital Audio", type: .usbAudio)
            ]
        )
        #expect(index == 1)
    }

    @Test("Disambiguates two identical UVC capture cards by USB location ID")
    func disambiguatesIdenticalCardsByLocationID() {
        let index = Audio.selectPortIndex(
            isExternalVideo: true,
            videoUniqueID: "0x01200000534d2130",
            videoName: "USB Video",
            videoManufacturer: "MacroSilicon",
            ports: [
                (uid: "AppleUSBAudioEngine:MacroSilicon:USB Digital Audio:1100000:2", name: "USB Digital Audio", type: .usbAudio),
                (uid: "AppleUSBAudioEngine:MacroSilicon:USB Digital Audio:1200000:2", name: "USB Digital Audio", type: .usbAudio)
            ]
        )
        #expect(index == 1)
    }

    @Test("Handles generic single UVC+UAC dongle while rejecting unrelated USB microphones and Apple headsets")
    func genericFallbackAndStandaloneMicRejection() {
        let genericDongle = Audio.selectPortIndex(
            isExternalVideo: true,
            videoUniqueID: "external-uvc-1",
            videoName: "USB Video",
            videoManufacturer: "",
            ports: [
                (uid: "Built-In Microphone", name: "iPad Microphone", type: .builtInMic),
                (uid: "AppleUSBAudioEngine:STMicroelectronics:USB Digital Audio:1", name: "USB Digital Audio", type: .usbAudio)
            ]
        )
        #expect(genericDongle == 1)

        let usbMic = Audio.selectPortIndex(
            isExternalVideo: true,
            videoUniqueID: "external-uvc-video-only",
            videoName: "HDMI Video",
            videoManufacturer: "",
            ports: [
                (uid: "AppleUSBAudioEngine:Blue Microphones:Yeti:1", name: "Yeti", type: .usbAudio)
            ]
        )
        #expect(usbMic == nil)

        let appleHeadset = Audio.selectPortIndex(
            isExternalVideo: true,
            videoUniqueID: "external-uvc-video-only",
            videoName: "HDMI Video",
            videoManufacturer: "",
            ports: [
                (uid: "AppleUSBAudioEngine:Apple Inc.:USB-C EarPods:1", name: "USB-C EarPods", type: .usbAudio)
            ]
        )
        #expect(appleHeadset == nil)
    }
}

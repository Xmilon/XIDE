import Foundation
import Testing
import YcodeRemoteViewer
@testable import YcodeIDEShell

struct PhoneMirrorTests {
    @Test func avcCGivesParameterSets() {
        let d: [UInt8] = [1, 0x64, 0, 0x33, 0xFF, 0xE1, 0, 2, 0x67, 9, 1, 0, 1, 0x68]
        #expect(PhoneVideo.parameterSets(avcC: d) == [0, 0, 0, 1, 0x67, 9, 0, 0, 0, 1, 0x68])
        for n in 0..<d.count { #expect(PhoneVideo.parameterSets(avcC: Array(d[..<n])) == nil) }
    }

    @Test func framesGetStartCodesAndDamagedOnesAreDropped() {
        #expect(PhoneVideo.annexB(avcc: [0, 0, 0, 1, 0x65, 0, 0, 0, 2, 0x41, 7]) == [0, 0, 0, 1, 0x65, 0, 0, 0, 1, 0x41, 7] + PhoneVideo.delimiter)
        #expect(PhoneVideo.annexB(avcc: [0, 0, 0, 9, 1]) == nil)
        #expect(PhoneVideo.annexB(avcc: [0, 0]) == nil)
        #expect(PhoneVideo.annexB(avcc: []) == nil)
    }

    @MainActor @Test func touchesStartOnTheScreenAndStayOnIt() {
        let s = ViewerRect(x: 10, y: 20, width: 100, height: 200)
        let p = PhoneMirrorModel.position(x: 60, y: 120, in: s, clamped: false)
        #expect(p?.x == 0.5 && p?.y == 0.5)
        #expect(PhoneMirrorModel.position(x: 5, y: 120, in: s, clamped: false) == nil)
        let out = PhoneMirrorModel.position(x: 500, y: -5, in: s, clamped: true)
        #expect(out?.x == 1 && out?.y == 0)
    }

    @Test func setupGoesInOrder() {
        var f = PhoneSetup.Facts()
        #expect(PhoneSetup(facts: f).current == .system)
        f.hasSystem = true; f.hasSwift = true; f.hasXtool = true; f.hasSDK = true; f.hasXLauncher = true
        #expect(PhoneSetup(facts: f).current == .account)
        f.isSignedIn = true
        #expect(PhoneSetup(facts: f).current == .iphone)
        f.phone = .ready(udid: "U")
        #expect(PhoneSetup(facts: f).current == nil)
    }
}

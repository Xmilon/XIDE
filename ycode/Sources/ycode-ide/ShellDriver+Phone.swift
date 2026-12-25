// XIDE_PHONE=<prefix>: opens the live iPhone, waits for its picture (or the
// setup), measures pictures per second and writes <prefix>-phone.png. With
// XIDE_PHONE_TAP=1 it also taps the iPhone once: ask its owner first. With
// XIDE_PHONE_URL it talks to a test server.
#if os(Linux)
import Foundation
import SwiftUI
import YcodeIDEShell

extension ShellDriver {
    static func phoneWalk(_ app: ShellAppModel, prefix: String) async {
        guard let w = app.workspace else { say("phone: no workspace"); return }
        if let file = w.root.allFiles.compactMap(\.path).first(where: { $0.hasSuffix(".swift") && !$0.hasSuffix("Package.swift") }) { w.open(file) }
        let t0 = Date()
        w.phone.show()
        wait: while Date().timeIntervalSince(t0) < 30 {
            switch w.phone.state {
            case .live, .needsSetup, .failed: break wait
            default: await pause(0.02)
            }
        }
        say("phone: \(w.phone.state) after \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
        await pause(1)
        if w.phone.state == .live {
            MainThreadSampler.startIfAsked()   // YCODE_IDE_SAMPLE
            let n = w.phone.frames, shown = OpenViewsAutomation.presentedFrames(), t = Date()
            await pause(3)
            let s = Date().timeIntervalSince(t)
            say(String(format: "phone: %.1f pictures, %.1f drawn frames per second", Double(w.phone.frames - n) / s, Double(OpenViewsAutomation.presentedFrames() - shown) / s))
            if let f = frame("phone screen") {
                if env["XIDE_PHONE_TAP"] == "1" { await OpenViewsAutomation.click(at: CGPoint(x: f.midX, y: f.midY)) }
                await pause(0.5)
            } else { say("phone: no screen target") }
        }
        say(OpenViewsAutomation.screenshot(to: "\(prefix)-phone.png"))
        w.phone.showGuide()
        await pause(0.5)
        say(OpenViewsAutomation.screenshot(to: "\(prefix)-guide.png"))
        w.phone.guide = .tweak
        await pause(0.3)
        say(OpenViewsAutomation.screenshot(to: "\(prefix)-tweak.png"))
        w.phone.guide = nil
        // The setup as it looks at the steps where the user has something to do.
        if w.phone.state == .needsSetup {
            var f = PhoneSetup.Facts()
            func shot(_ name: String) async {
                w.phone.setup.show(PhoneSetup(facts: f))
                await pause(0.4)
                say(OpenViewsAutomation.screenshot(to: "\(prefix)-setup-\(name).png"))
            }
            await shot("1-start")
            (f.hasSystem, f.hasSwift, f.hasXtool) = (true, true, true)
            await shot("2-xcode")
            f.hasSDK = true
            await shot("3-account")
            await signInWalk(w.phone.setup.signIn, prefix: prefix)
            (f.isSignedIn, f.phone) = (true, .developerOff)
            await shot("4-iphone")
            f.phone = .ready(udid: "")
            await shot("5-xlauncher")
            // A low panel: only the steps scroll.
            f.phone = .none
            OpenViewsAutomation.resize(to: CGSize(width: 1280, height: 750))
            await pause(0.5)
            await shot("6-low")
        }
        w.phone.hide()
        await pause(0.3)
    }

    /// The sign-in card by keyboard, only with a stand-in xtool: XIDE_SIGNIN is
    /// "email,wrong password,password,wrong code,code" that it takes.
    private static func signInWalk(_ card: XtoolSignIn, prefix: String) async {
        guard let answers = env["XIDE_SIGNIN"]?.split(separator: ",").map(String.init), answers.count == 5 else { return }
        func shot(_ name: String) async {
            await pause(0.6)
            say("signin \(name): \(card.page) \(card.problem ?? "")")
            say(OpenViewsAutomation.screenshot(to: "\(prefix)-signin-\(name).png"))
        }
        func type(_ text: String) async {
            OpenViewsAutomation.type(text)
            await pause(0.2)
            OpenViewsAutomation.press(.return)
        }
        await click("phone sign in")
        await shot("1-open")
        await type(answers[0])
        await pause(0.2)
        await type(answers[1])
        await shot("2-wrong")
        await type(answers[2])
        await shot("3-code")
        await type(answers[3])
        await pause(1)
        await shot("4-wrong-code")
        await type(answers[4])
        for _ in 0..<50 where card.isShown { await pause(0.1) }
        card.open()   // while the card still goes away
        await shot("5-again")
        OpenViewsAutomation.press(.escape)
        await pause(0.8)
        say("signin escape: shown \(card.isShown)")
    }
}
#endif
